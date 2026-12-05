import 'dart:convert';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vigilancia_durazno/app/shell_nav.dart';
import 'package:vigilancia_durazno/data/app_services.dart';
import 'package:vigilancia_durazno/data/local/offline_database.dart';
import 'package:vigilancia_durazno/data/local/paquete_campo_store.dart';
import 'package:vigilancia_durazno/data/local/record_owner.dart';
import 'package:vigilancia_durazno/data/models/lot.dart';
import 'package:vigilancia_durazno/data/repositories/field_repositories.dart';
import 'package:vigilancia_durazno/features/map/map_screen.dart';
import 'package:vigilancia_durazno/features/visit/visit_controller.dart';

import 'support/backend_de_prueba.dart';
import 'support/offline_database_de_prueba.dart';

/// Descarga, caché e invalidación del paquete de campo del predio. No se prueba el GeoJSON.
void main() {
  late BackendDePrueba prueba;
  late OfflineDatabase database;
  late String dbPath;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final (db, file) = await baseOfflineDePrueba();
    database = db;
    dbPath = file.path;
    prueba = BackendDePrueba()..conectarApp(database: database);
    prueba.paquetes['1'] =
        BackendDePrueba.paqueteDePrueba(version: 1, hash: 'a' * 64);
    AppServices.isOnline.value = true;
  });

  Future<void> iniciarSesion() async {
    final clave = prueba.crearCuenta(
        usuario: 'tec.a', nombre: 'Ana Pérez', rol: 'tecnico', id: 11);
    AppServices.session.value = await AppServices.auth
        .login(username: 'tec.a', password: clave, remember: false);
  }

  tearDown(() => AppServices.session.value = null);

  test('un paquete heredado sin dueño no se ofrece a la cuenta activa',
      () async {
    await iniciarSesion();
    final prefs = await SharedPreferences.getInstance();
    const clave = 'sigat.paquete.v1.1';
    final heredado = jsonEncode({
      'version': 1,
      'hash': 'a' * 64,
      'etag': '"${'a' * 64}"',
      'guardado_en': DateTime.utc(2026, 11, 1).toIso8601String(),
      'contenido': prueba.paquetes['1'],
    });
    await prefs.setString(clave, heredado);
    AppServices.isOnline.value = false;
    expect(await AppServices.maps.isMapDownloaded('1'), isFalse);
    expect(await AppServices.maps.getMapaLocal('1'), isNull);
    await prefs.reload();
    expect(prefs.containsKey(clave), isFalse);
    expect(await database.read(clave), heredado);
    AppServices.isOnline.value = true;
    await AppServices.maps.downloadMap('1');
    expect(await AppServices.maps.isMapDownloaded('1'), isTrue);
  });

  test('otra cuenta no puede ver el paquete descargado', () async {
    await iniciarSesion();
    await AppServices.maps.downloadMap('1');
    final original = AppServices.session.value;
    final clave = prueba.crearCuenta(
        usuario: 'tec.b', nombre: 'Otro técnico', rol: 'tecnico', id: 12);
    AppServices.session.value = await AppServices.auth
        .login(username: 'tec.b', password: clave, remember: false);
    AppServices.isOnline.value = false;
    expect(await AppServices.maps.isMapDownloaded('1'), isFalse);
    expect(await AppServices.maps.getMapaLocal('1'), isNull);
    AppServices.session.value = original;
    expect(await AppServices.maps.isMapDownloaded('1'), isTrue);
  });

  test('un cambio de sesión interrumpe la descarga sin guardar el paquete',
      () async {
    await iniciarSesion();
    final sesion = AppServices.session.value;
    await expectLater(
      AppServices.maps.downloadMap('1', onProgress: (p) {
        if (p == 0.8) AppServices.session.value = null;
      }),
      throwsA(isA<SinSesionException>()),
    );
    expect(await PaqueteCampoStore(database: database).leer('1'), isNull);
    AppServices.session.value = sesion;
    expect(await PaqueteCampoStore(database: database).leer('1'), isNull);
  });

  test('descarga el paquete y queda disponible', () async {
    await iniciarSesion();
    expect(await AppServices.maps.isMapDownloaded('1'), isFalse);

    await AppServices.maps.downloadMap('1');

    expect(await AppServices.maps.isMapDownloaded('1'), isTrue);
    await database.close();
    final nueva = OfflineDatabase(path: () async => dbPath);
    addTearDown(nueva.close);
    final local = await PaqueteCampoStore(database: nueva).leer('1');
    expect(local!.version, 1);
    expect(local.hash, 'a' * 64);
  });

  test('con el mismo hash no vuelve a bajar el contenido', () async {
    await iniciarSesion();
    await AppServices.maps.downloadMap('1');
    prueba.peticiones.clear();

    await AppServices.maps.downloadMap('1');

    expect(prueba.peticiones.where((p) => p.contains('/contenido')), isEmpty);
  });

  test('si cambia el hash, la copia se invalida y se reemplaza', () async {
    await iniciarSesion();
    await AppServices.maps.downloadMap('1');
    prueba.paquetes['1'] =
        BackendDePrueba.paqueteDePrueba(version: 2, hash: 'b' * 64);

    expect(
        await AppServices.maps.estadoMapa('1'), EstadoMapaLocal.desactualizado);
    expect(await PaqueteCampoStore(database: database).leer('1'), isNull);

    await AppServices.maps.downloadMap('1');
    final local = await PaqueteCampoStore(database: database).leer('1');
    expect(local!.version, 2);
    expect(local.hash, 'b' * 64);
  });

  test('un predio nuevo requiere su propio paquete', () async {
    await iniciarSesion();
    await AppServices.maps.downloadMap('1');
    prueba.paquetes['2'] =
        BackendDePrueba.paqueteDePrueba(version: 1, hash: 'b' * 64);

    expect(
        await AppServices.maps.estadoMapa('2'), EstadoMapaLocal.sinDescargar);
    expect(await AppServices.maps.getMapaLocal('2'), isNull);
    expect(await AppServices.maps.estadoMapa('1'), EstadoMapaLocal.disponible);

    await AppServices.maps.downloadMap('2');
    expect(await AppServices.maps.estadoMapa('2'), EstadoMapaLocal.disponible);
  });

  test('una versión nueva se descarga aunque el hash sea igual', () async {
    await iniciarSesion();
    await AppServices.maps.downloadMap('1');
    prueba.paquetes['1'] =
        BackendDePrueba.paqueteDePrueba(version: 2, hash: 'a' * 64);

    await AppServices.maps.downloadMap('1');

    final local = await PaqueteCampoStore(database: database).leer('1');
    expect(local!.version, 2);
  });

  test('una invalidación tardía conserva una descarga más reciente', () async {
    await iniciarSesion();
    final store = PaqueteCampoStore(database: database);
    await AppServices.maps.downloadMap('1');
    final antigua = (await store.leer('1'))!;
    prueba.paquetes['1'] =
        BackendDePrueba.paqueteDePrueba(version: 2, hash: 'b' * 64);
    await AppServices.maps.downloadMap('1');

    expect(await store.borrarSiEs('1', antigua), isFalse);
    expect((await store.leer('1'))!.version, 2);
  });

  test('si el servidor deja de ofrecer el paquete se descarta la copia',
      () async {
    await iniciarSesion();
    await AppServices.maps.downloadMap('1');
    prueba.paquetes.remove('1');

    expect(
        await AppServices.maps.estadoMapa('1'), EstadoMapaLocal.desactualizado);
    expect(await AppServices.maps.getMapaLocal('1'), isNull);
  });

  test('un paquete invalidado en el servidor se descarta', () async {
    await iniciarSesion();
    await AppServices.maps.downloadMap('1');
    prueba.paquetes['1']!['invalidado_en'] = '2026-11-21T08:00:00+00:00';

    expect(await AppServices.maps.isMapDownloaded('1'), isFalse);
  });

  test('sin red con copia guardada sigue disponible', () async {
    await iniciarSesion();
    await AppServices.maps.downloadMap('1');

    prueba.sinRed = true;

    expect(await AppServices.maps.isMapDownloaded('1'), isTrue);
  });

  test('sin red y sin copia no está descargado', () async {
    prueba.sinRed = true;

    expect(await AppServices.maps.isMapDownloaded('1'), isFalse);
  });

  test('sin conexión declarada no llama al servidor', () async {
    AppServices.isOnline.value = false;

    await expectLater(
        AppServices.maps.downloadMap('1'), throwsA(isA<OfflineException>()));
    expect(prueba.peticiones, isEmpty);
  });

  testWidgets('actualiza la vigencia al reabrir el mapa y recuperar la red',
      (tester) async {
    final visita = VisitController.instance;
    addTearDown(() {
      visita.reset();
      ShellNav.tab.value = AppTab.inicio;
    });

    Map<String, dynamic> paquete(int version, String hash) {
      final data =
          BackendDePrueba.paqueteDePrueba(version: version, hash: hash);
      // La vigencia se prueba sin arrancar la vista nativa de MapLibre.
      final mapa = data['mapa'] as Map<String, dynamic>;
      for (final capa in ['lotes', 'celdas', 'trampas']) {
        (mapa[capa] as Map)['features'] = [];
      }
      return data;
    }

    prueba.paquetes['1'] = paquete(1, 'a' * 64);
    await tester.runAsync(() async {
      await iniciarSesion();
      await AppServices.maps.downloadMap('1');
    });
    visita.activeLot = lotFromApi({
      'lote_id': 10,
      'lote_codigo': 'A',
      'lote_descripcion': 'Lote A',
      'pred_id': 1,
      'pred_nombre': 'Predio de prueba',
    });
    ShellNav.tab.value = AppTab.mapa;

    await tester
        .pumpWidget(const MaterialApp(home: Scaffold(body: MapScreen())));
    await tester.pumpAndSettle();
    expect(find.text('Actualizar mapa'), findsNothing);
    expect(find.text('Escanear trampa'), findsOneWidget);

    ShellNav.tab.value = AppTab.inicio;
    prueba.paquetes['1'] = paquete(2, 'b' * 64);
    ShellNav.tab.value = AppTab.mapa;
    await tester.pumpAndSettle();
    expect(find.text('Actualizar mapa'), findsOneWidget);

    await tester.tap(find.text('Actualizar mapa'));
    await tester.pumpAndSettle();
    expect(find.text('Actualizar mapa'), findsNothing);

    AppServices.isOnline.value = false;
    prueba.paquetes['1'] = paquete(3, 'c' * 64);
    AppServices.isOnline.value = true;
    await tester.pumpAndSettle();
    expect(find.text('Actualizar mapa'), findsOneWidget);

    await tester.tap(find.text('Actualizar mapa'));
    await tester.pumpAndSettle();
    prueba.paquetes['1'] = paquete(4, 'd' * 64);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(find.text('Actualizar mapa'), findsOneWidget);

    visita.activeLot = lotFromApi({
      'lote_id': 20,
      'lote_codigo': 'B',
      'pred_id': 2,
      'pred_nombre': 'Otro predio',
    });
    visita.focusTrap(null);
    await tester.pumpAndSettle();
    expect(find.text('Actualizar mapa'), findsNothing);
    expect(find.text('Descargar Mapa'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });

  test('304: el dispositivo ya tiene la versión vigente', () async {
    await iniciarSesion();
    await AppServices.maps.downloadMap('1');
    final etiqueta = '"${'a' * 64}"';

    final respuesta = await AppServices.api
        .getCondicional('/predios/1/paquete-campo/contenido', etag: etiqueta);

    expect(respuesta.modificado, isFalse);
    expect(respuesta.cuerpo, isNull);
  });
}
