import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:vigilancia_durazno/data/api/api_client.dart';
import 'package:vigilancia_durazno/data/api/secure_store.dart';
import 'package:vigilancia_durazno/data/app_services.dart';
import 'package:vigilancia_durazno/data/local/offline_database.dart';
import 'package:vigilancia_durazno/data/local/pending_store.dart';
import 'package:vigilancia_durazno/data/models/reading.dart';

import '../test/support/backend_de_prueba.dart';

/// Aceptación Sprint 4 en un dispositivo real (o emulador) con SQLite cifrado
/// y la clave del Keystore de Android.
///
/// Cubre los casos que no se pueden verificar en el host:
/// 1. 8 trampas capturadas sin conexión (modo avión simulado con `isOnline`).
/// 2. Cierre forzado: se cierra la base y se reabre sobre el mismo archivo.
/// 3. Reenvío sin duplicar (idempotencia del sobre de sincronización).
/// 4. Registro tardío: conserva su `t_observacion` original.
/// 5. MTD por especie: el desglose `lect_especies` lleva el conteo manual.
/// 6. El archivo de la base no contiene texto en claro.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('aceptación Sprint 4 con base cifrada en el dispositivo',
      (tester) async {
    final carpeta = await Directory.systemTemp.createTemp('sigat-aceptacion-');
    final archivo =
        File('${carpeta.path}${Platform.pathSeparator}sigat-offline.db');
    final backend = BackendDePrueba();
    final clave = backend.crearCuenta(
        usuario: 'tec.aceptacion', nombre: 'Técnico', rol: 'TECNICO', id: 5);

    Future<OfflineDatabase> abrir() async {
      final db = OfflineDatabase(path: () async => archivo.path);
      AppServices.connect(
        client: ApiClient(
          client: backend.client,
          store: SecureStore(),
          baseUrl: 'http://backend.prueba/api/v1',
        ),
        store: SqlitePendingStore(database: db),
        database: db,
      );
      return db;
    }

    var db = await abrir();
    addTearDown(() async {
      await db.close();
      await carpeta.delete(recursive: true);
    });

    AppServices.isOnline.value = true;
    AppServices.session.value = await AppServices.auth
        .login(username: 'tec.aceptacion', password: clave, remember: false);

    const visita = '11111111-1111-4111-8111-111111111111';
    final inicio = DateTime.utc(2026, 11, 20, 8);
    await AppServices.readings.saveFieldVisit(
      visiId: visita,
      predioId: '2',
      lotId: '10',
      startedAt: inicio,
      label: 'Lote 10',
    );

    // 1) Sin conexión: 8 trampas. La primera es un registro tardío.
    AppServices.isOnline.value = false;
    for (var i = 1; i <= 8; i++) {
      await AppServices.readings.saveReading(Reading(
        id: 'lectura-$i',
        trapId: '$i',
        trapLabel: 'ICA-00$i',
        lotId: '10',
        observedAt: i == 1
            ? inicio.subtract(const Duration(days: 3))
            : inicio.add(Duration(minutes: i)),
        specimens: i,
        condition: TrapCondition.buenEstado,
        visitId: visita,
        speciesId: 1,
        speciesName: 'Ceratitis capitata',
      ));
    }
    expect((await AppServices.sync.getPending()).length, 9);
    expect(backend.operacionesRecibidas, isEmpty);

    // 2) Cierre forzado: nueva instancia sobre el mismo archivo cifrado.
    await db.close();
    db = await abrir();
    expect((await AppServices.sync.getPending()).length, 9);

    // 3) Vuelve la conexión: se envía todo una sola vez.
    AppServices.isOnline.value = true;
    final resumen = await AppServices.sync.push();
    expect(resumen.confirmadas, 9);
    expect(resumen.diferidas, 0);
    expect(resumen.rechazadas, 0);
    expect(await AppServices.sync.getPending(), isEmpty);
    final lecturas = backend.operacionesRecibidas
        .where((o) => o['entidad'] == 'lectura_trampa')
        .toList();
    expect(lecturas, hasLength(8));

    // 4) MTD por especie: el desglose coincide con el conteo manual.
    for (final op in lecturas) {
      final datos = op['datos'] as Map;
      final numero = datos['tram_id'] as int;
      expect(datos['lect_especies'], [
        {'espm_id': 1, 'lect_conteo': numero},
      ]);
      expect(datos['lect_especimenes'], numero);
    }

    // 5) Registro tardío: conserva la fecha de observación original.
    final tardia =
        lecturas.singleWhere((o) => (o['datos'] as Map)['tram_id'] == 1);
    expect(
      DateTime.parse(tardia['t_observacion'] as String).toUtc(),
      inicio.subtract(const Duration(days: 3)),
    );

    // 6) Reenvío sin duplicar: la visita no se aplica dos veces.
    await AppServices.readings.saveFieldVisit(
      visiId: visita,
      predioId: '2',
      lotId: '10',
      startedAt: inicio,
      label: 'Lote 10',
    );
    final repetido = await AppServices.sync.push();
    expect(repetido.confirmadas, 1);
    expect(backend.registrosAplicados.where((r) => r == visita), hasLength(1));

    // 7) La base en disco está cifrada: no aparece texto en claro.
    await db.close();
    final bytes = await archivo.readAsBytes();
    final texto = latin1.decode(bytes, allowInvalid: true);
    expect(texto.contains('Ceratitis'), isFalse);
    expect(texto.contains('lectura-1'), isFalse);
  });
}
