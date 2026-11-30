import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:vigilancia_durazno/core/utils/canonical_json.dart';
import 'package:vigilancia_durazno/data/api/api_client.dart';
import 'package:vigilancia_durazno/data/api/secure_store.dart';
import 'package:vigilancia_durazno/data/app_services.dart';
import 'package:vigilancia_durazno/data/local/offline_database.dart';
import 'package:vigilancia_durazno/data/local/pending_store.dart';
import 'package:vigilancia_durazno/data/models/reading.dart';
import 'package:vigilancia_durazno/data/models/user_session.dart';

/// E2E REAL: emulador -> `10.0.2.2:8000` -> PostgreSQL.
///
/// Requiere el backend levantado y una base dedicada recién sembrada (las
/// lecturas se solapan por trampa y día, así que no es idempotente entre
/// ejecuciones sobre la misma base). Usuarios: `tecnico.prueba` y
/// `agronomo.prueba`; lote 1 con 8 trampas y una trampa 9 en el lote 3.
/// Definir `E2E_PASSWORD` en un archivo local no versionado con la contraseña
/// compartida de las cuentas de prueba.
///
///   flutter test integration_test/e2e_backend_real_test.dart \
///     -d emulator-5554 --dart-define=E2E_BACKEND=true \
///     --dart-define-from-file=/ruta/local/e2e.env
///
/// Cubre la aceptación que necesita servidor:
/// * login real y `GET /yo/inicio`;
/// * 8 trampas con especie sincronizadas por `POST /sincronizacion/lotes`;
/// * `lect_coincide_lote = false` para una trampa fuera del lote (advierte, no bloquea);
/// * MTD por especie del servidor igual al cálculo manual M / (T × D).
const _e2e = bool.fromEnvironment('E2E_BACKEND');
const _password = String.fromEnvironment('E2E_PASSWORD');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'E2E Sprint 4 contra el backend real',
    (tester) async {
      expect(_password, isNotEmpty,
          reason: 'E2E_PASSWORD es obligatorio para las cuentas de prueba.');
      final carpeta = await Directory.systemTemp.createTemp('sigat-e2e-');
      final db =
          OfflineDatabase(path: () async => '${carpeta.path}/sigat-e2e.db');
      addTearDown(() async {
        await db.close();
        await carpeta.delete(recursive: true);
      });

      AppServices.connect(
        client: ApiClient(store: SecureStore()),
        store: SqlitePendingStore(database: db),
        database: db,
      );
      AppServices.isOnline.value = true;

      final sesion = await AppServices.auth.login(
          username: 'tecnico.prueba', password: _password, remember: false);
      expect(sesion.role, UserRole.tecnico);
      AppServices.session.value = sesion;

      final inicio = await AppServices.api.get('/yo/inicio');
      expect(inicio, isNotNull);
      expect(inicio!['tecnico'], isNotNull);

      final visita = CanonicalJson.generarUuidV4();
      final ahora = DateTime.now();
      await AppServices.readings.saveFieldVisit(
        visiId: visita,
        predioId: '1',
        lotId: '1',
        startedAt: ahora.subtract(const Duration(hours: 2)),
        label: 'Lote 02',
      );

      // 8 trampas del lote 1 con su especie (el conteo es el MTD manual).
      for (var i = 1; i <= 8; i++) {
        await AppServices.readings.saveReading(Reading(
          id: 'lectura-$i',
          trapId: '$i',
          trapLabel: 'ICA-00$i',
          lotId: '1',
          observedAt: ahora,
          specimens: i,
          condition: TrapCondition.buenEstado,
          visitId: visita,
          speciesId: 1,
          speciesName: 'Ceratitis capitata',
        ));
      }

      // Trampa 9: está en el lote 3, no en el lote de la visita (RF-012).
      await AppServices.readings.saveReading(Reading(
        id: 'lectura-fuera',
        trapId: '9',
        trapLabel: 'ICA-009',
        lotId: '3',
        observedAt: ahora.add(const Duration(minutes: 1)),
        specimens: 1,
        condition: TrapCondition.buenEstado,
        visitId: visita,
        speciesId: 1,
        speciesName: 'Ceratitis capitata',
      ));

      final resumen = await AppServices.sync.push();
      expect(resumen.diferidas, 0);
      expect(resumen.rechazadas, 0);
      expect(resumen.confirmadas, 10, reason: 'visita + 9 lecturas');

      // RF-012: la trampa fuera del lote advierte y no bloquea.
      final detalle = await AppServices.api.get('/visitas/$visita');
      final lecturas = (detalle!['lecturas'] as List).cast<Map>();
      expect(lecturas, hasLength(9));
      final fuera = lecturas.singleWhere((l) => l['tram_id'] == 9);
      expect(fuera['anulada'], isFalse);
      expect(fuera['lect_coincide_lote'], isFalse);
      for (final dentro in lecturas.where((l) => l['tram_id'] != 9)) {
        expect(dentro['lect_coincide_lote'], isTrue,
            reason: 'trampa ${dentro['tram_id']} del lote 1');
      }

      // MTD por especie: el servidor debe coincidir con M / (T × D).
      // Se consulta como agrónomo, que ve el predio por asignación.
      AppServices.session.value = await AppServices.auth.login(
          username: 'agronomo.prueba', password: _password, remember: false);
      final serie = await AppServices.api.getList('/lotes/1/mtd/especies');
      final ceratitis = serie
          .cast<Map>()
          .singleWhere((p) => p['espm_id'] == 1 && p['mtd'] != null);
      expect(ceratitis['moscas'], 36, reason: '1+2+…+8');
      expect(ceratitis['trampas'], 8);
      final dias = double.parse(ceratitis['dias_exposicion'].toString());
      final mtd = double.parse(ceratitis['mtd'].toString());
      final manual = 36 / (8 * dias);
      expect(mtd, closeTo(manual, 0.000002));
      expect(ceratitis['especie'], 'Ceratitis capitata');
    },
    // Sin --dart-define=E2E_BACKEND=true no se ejecuta: necesita el backend real.
    skip: !_e2e,
  );
}
