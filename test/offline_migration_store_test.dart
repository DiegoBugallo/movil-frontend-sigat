import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vigilancia_durazno/data/app_services.dart';
import 'package:vigilancia_durazno/data/local/lot_summary_cache.dart';
import 'package:vigilancia_durazno/data/local/offline_database.dart';
import 'package:vigilancia_durazno/data/local/pending_store.dart';
import 'package:vigilancia_durazno/data/local/visit_detail_cache.dart';
import 'package:vigilancia_durazno/data/species_catalog_service.dart';

import 'support/backend_de_prueba.dart';
import 'support/offline_database_de_prueba.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('migra una captura sin perder revisión ni dueño', () async {
    const key = 'sigat.pendientes.v1';
    final record = PendingRecord(
      id: 'a',
      ownerId: '5',
      kind: PendingKind.lectura,
      label: 'Lectura',
      observedAt: DateTime.utc(2026, 11, 1),
      payload: {'count': 2},
      revision: 'revision-legada',
    );
    SharedPreferences.setMockInitialValues({
      key: jsonEncode([record.toJson()])
    });
    final (db, _) = await baseOfflineDePrueba();
    final queue = SqlitePendingStore(database: db);
    expect((await queue.forOwner('5')).single.toJson(), record.toJson());
    expect(await queue.forOwner('6'), isEmpty);
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.containsKey(key), isFalse);
  });

  test('migra cachés del lote y de la visita', () async {
    const lotes = 'sigat.resumen_lote.v1';
    const visitas = 'sigat.detalle_visita.v1';
    final cached = jsonEncode({
      '5|1': {
        'guardado_en': '2026-11-01T00:00:00Z',
        'datos': {'mtd': 0.8}
      },
    });
    SharedPreferences.setMockInitialValues({lotes: cached, visitas: cached});
    final (db, _) = await baseOfflineDePrueba();
    expect((await LotSummaryCache(database: db).read('5', '1'))?.datos,
        {'mtd': 0.8});
    expect((await VisitDetailCache(database: db).read('5', '1'))?.datos,
        {'mtd': 0.8});
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.getKeys(), isEmpty);
  });

  test('aísla el paquete heredado sin dueño incluso sin conexión', () async {
    final (db, _) = await baseOfflineDePrueba();
    final backend = BackendDePrueba()..conectarApp(database: db);
    final clave = backend.crearCuenta(
        usuario: 'tecnico', nombre: 'Técnico', rol: 'tecnico', id: 5);
    AppServices.session.value = await AppServices.auth
        .login(username: 'tecnico', password: clave, remember: false);
    addTearDown(() => AppServices.session.value = null);
    AppServices.isOnline.value = false;
    const key = 'sigat.paquete.v1.1';
    SharedPreferences.setMockInitialValues({
      key: jsonEncode({
        'version': 1,
        'hash': 'hash',
        'etag': 'etag',
        'guardado_en': '2026-11-01T00:00:00Z',
        'contenido': <String, dynamic>{},
      }),
    });
    expect(await AppServices.maps.isMapDownloaded('1'), isFalse);
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.containsKey(key), isFalse);
  });

  test('migra el catálogo offline y la fecha de sincronización', () async {
    const species = 'sigat.catalogo.especie_mosca.v1';
    const lastSync = 'sigat.sync.ultima';
    final date = DateTime.utc(2026, 11, 1);
    SharedPreferences.setMockInitialValues({
      species: jsonEncode([
        {'id': 53, 'descripcion': 'Catálogo local'}
      ]),
      lastSync: date.toIso8601String(),
    });
    final (db, _) = await baseOfflineDePrueba();
    BackendDePrueba().conectarApp(database: db);
    AppServices.isOnline.value = false;
    expect((await SpeciesCatalogService.instance.loadSpecies()).single.id, 53);
    expect(await AppServices.sync.lastSync(), date);
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.getKeys(), isEmpty);
  });

  test('el catálogo actualizado se conserva al reabrir sin conexión', () async {
    SharedPreferences.setMockInitialValues({});
    final (db, file) = await baseOfflineDePrueba();
    final backend = BackendDePrueba()..conectarApp(database: db);
    final clave = backend.crearCuenta(
        usuario: 'tec.catalogo', nombre: 'Técnico', rol: 'tecnico', id: 5);
    AppServices.session.value = await AppServices.auth
        .login(username: 'tec.catalogo', password: clave, remember: false);
    addTearDown(() => AppServices.session.value = null);
    AppServices.isOnline.value = true;
    backend.respuestasExtra['GET /catalogos/especie_mosca'] = [
      {'id': 53, 'descripcion': 'Catálogo en línea'},
      {'id': 54, 'descripcion': 'Inactiva', 'activo': false},
    ];
    final service = SpeciesCatalogService.instance;
    expect((await service.loadSpecies()).single.name, 'Catálogo en línea');
    await db.close();
    final reopened = OfflineDatabase(path: () async => file.path);
    backend.conectarApp(database: reopened);
    AppServices.isOnline.value = false;
    expect((await service.loadSpecies()).single.id, 53);
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.getKeys(), isEmpty);
  });
}
