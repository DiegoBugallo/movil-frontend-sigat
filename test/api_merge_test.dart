import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vigilancia_durazno/data/app_services.dart';
import 'package:vigilancia_durazno/data/local/offline_database.dart';
import 'package:vigilancia_durazno/data/local/pending_store.dart';
import 'package:vigilancia_durazno/data/models/reading.dart';
import 'package:vigilancia_durazno/data/repositories/field_repositories.dart';
import 'package:vigilancia_durazno/features/sync/sync_controller.dart';
import 'package:vigilancia_durazno/features/sync/sync_screen.dart';

import 'support/backend_de_prueba.dart';

class _ColaConPausa extends SqlitePendingStore {
  _ColaConPausa(OfflineDatabase database) : super(database: database);

  final capturada = Completer<void>();
  final continuar = Completer<void>();
  bool pausar = false;

  @override
  Future<List<PendingRecord>> forOwner(String ownerId) async {
    final lecturaSync = pausar;
    pausar = false;
    final pendientes = await super.forOwner(ownerId);
    if (lecturaSync) {
      capturada.complete();
      await continuar.future;
    }
    return pendientes;
  }
}

void main() {
  const visita = '11111111-1111-4111-8111-111111111111';
  const otraVisita = '22222222-2222-4222-8222-222222222222';
  const especieRegistrada = FlySpecies(id: 1, name: 'Ceratitis capitata');
  final inicio = DateTime.utc(2026, 11, 1, 8);
  late BackendDePrueba backend;

  Reading lectura(String id, String trampa,
          {FlySpecies? especie, String? visitaId = visita}) =>
      Reading(
        id: id,
        trapId: trampa,
        trapLabel: 'ICA-00$trampa',
        lotId: '10',
        observedAt: inicio.add(Duration(
          days: visitaId == otraVisita ? 1 : 0,
          minutes: 5,
        )),
        specimens: 4,
        condition: TrapCondition.buenEstado,
        visitId: visitaId,
        speciesId: especie?.id,
        speciesName: especie?.name,
      );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    backend = BackendDePrueba();
    final clave = backend.crearCuenta(
        usuario: 'tec.prueba', nombre: 'Técnico', rol: 'TECNICO', id: 5);
    final database = OfflineDatabase.memory();
    backend.conectarApp(
        database: database, store: SqlitePendingStore(database: database));
    AppServices.isOnline.value = true;
    AppServices.session.value = await AppServices.auth
        .login(username: 'tec.prueba', password: clave, remember: false);
    await AppServices.readings.saveFieldVisit(
      visiId: visita,
      predioId: '2',
      lotId: '10',
      startedAt: inicio,
      label: 'Lote 10',
    );
  });

  tearDown(() {
    AppServices.session.value = null;
    SyncController.instance.reset();
  });

  test('inicio sincroniza la visita y la lectura en un solo lote ordenado',
      () async {
    await AppServices.readings.saveReading(lectura('sin-especie', '3'));

    final ultima = await AppServices.home.syncNow();

    expect(ultima, await AppServices.sync.lastSync());
    expect(
      backend.peticiones.where((p) => p == 'POST /sincronizacion/lotes'),
      hasLength(1),
    );
    expect(backend.operacionesRecibidas.map((o) => o['entidad']),
        ['visita', 'lectura_trampa']);
    expect(backend.operacionesRecibidas.last['datos'], {
      'visi_id': visita,
      'tram_id': 3,
      'lect_leida': true,
      'lect_especimenes': 4,
      'lect_justificacion': null,
      'cond_id': 1,
      'lect_fecha_cambio_cuerpo': null,
      'lect_fecha_cambio_atrayente': null,
      'lect_observaciones': null,
    });
    expect(await AppServices.sync.getPending(), isEmpty);
  });

  test('la especie queda en el teléfono y no altera el contrato del lote',
      () async {
    const especie = FlySpecies(id: 1, name: 'Ceratitis capitata');
    await AppServices.readings
        .saveReading(lectura('con-especie', '3', especie: especie));
    await AppServices.readings.saveReading(lectura('sin-especie', '4'));

    final resumen = await AppServices.sync.push();

    expect(resumen.confirmadas, 2);
    expect(resumen.diferidas, 1);
    expect(resumen.rechazadas, 0);
    expect(resumen.enRevision, 0);
    expect(backend.operacionesRecibidas, hasLength(2));
    final enviada = backend.operacionesRecibidas.last['datos'] as Map;
    expect(enviada['tram_id'], 4);
    expect(enviada, isNot(contains('espm_id')));
    final pendiente = (await AppServices.sync.getPending()).single;
    expect(pendiente.id, 'con-especie');
    expect(pendiente.label, contains('4 moscas · Ceratitis capitata'));
    expect(pendiente.lastError,
        'El servidor todavía no recibe la especie. La lectura sigue guardada en este teléfono.');
    final local = (await AppServices.readings.readingsForLot('10')).single;
    expect(local.id, 'con-especie');
    expect(local.visitId, visita);
    expect(local.speciesId, especie.id);
    expect(local.speciesName, especie.name);
    expect(local.synced, isFalse);

    expect((await AppServices.sync.push()).diferidas, 1);
    expect(backend.operacionesRecibidas, hasLength(2));
    expect((await AppServices.sync.getPending()).single.id, pendiente.id);
  });

  test('una visita posterior no borra la especie pendiente de otra visita',
      () async {
    await AppServices.readings
        .saveReading(lectura('anterior', '3', especie: especieRegistrada));
    await AppServices.sync.push();
    await AppServices.readings.saveFieldVisit(
      visiId: otraVisita,
      predioId: '2',
      lotId: '10',
      startedAt: inicio.add(const Duration(days: 1)),
      label: 'Lote 10',
    );
    await AppServices.readings
        .saveReading(lectura('posterior', '3', visitaId: otraVisita));

    expect((await AppServices.readings.readingsForLot('10')).map((r) => r.id),
        unorderedEquals(['anterior', 'posterior']));
    final resumen = await AppServices.sync.push();
    expect(resumen.confirmadas, 2);
    expect(resumen.diferidas, 1);
    final enviada = backend.operacionesRecibidas.last['datos'] as Map;
    expect(enviada['visi_id'], otraVisita);
    expect(enviada['tram_id'], 3);
    final anterior = (await AppServices.readings.readingsForLot('10')).single;
    expect(anterior.id, 'anterior');
    expect(anterior.visitId, visita);
    expect(anterior.speciesId, especieRegistrada.id);
    expect(anterior.speciesName, especieRegistrada.name);
    expect((await AppServices.sync.getPending()).single.id, 'anterior');
  });

  test('una lectura reemplaza solo capturas de su propia visita', () async {
    Future<void> justificar(String visitaId, String motivo) =>
        AppServices.readings.justifyTrap(
          trapId: '3',
          lotId: '10',
          reason: motivo,
          visitId: visitaId,
        );
    await AppServices.readings
        .saveReading(lectura('lectura-a-corregir', '3', visitaId: otraVisita));
    await justificar(visita, 'Anterior');
    await justificar(otraVisita, 'Posterior');
    await justificar(otraVisita, 'Posterior corregida');
    final justificadas = (await AppServices.sync.getPending())
        .where((item) => item.label.startsWith('Trampa no leída'));
    expect(
        justificadas.map((item) => item.label),
        unorderedEquals([
          'Trampa no leída · Trampa no registrada · Anterior',
          'Trampa no leída · Trampa no registrada · Posterior corregida',
        ]));
    await AppServices.readings
        .saveReading(lectura('posterior', '3', visitaId: otraVisita));

    final pendientes = (await AppServices.sync.getPending())
        .where((item) => item.id != visita);
    expect(
        pendientes.map((item) => item.label),
        unorderedEquals([
          'Trampa no leída · Trampa no registrada · Anterior',
          'Lectura de trampa · ICA-003 · 4 moscas',
        ]));
  });

  test('sincronizar no vuelve a encolar una lectura corregida durante el envío',
      () async {
    final database = OfflineDatabase.memory();
    addTearDown(database.close);
    final cola = _ColaConPausa(database);
    AppServices.connect(store: cola, database: database);
    await AppServices.readings
        .saveReading(lectura('original', '3', especie: especieRegistrada));

    cola.pausar = true;
    final sincronizacion = AppServices.sync.push();
    await cola.capturada.future;
    try {
      await AppServices.readings.saveReading(lectura('corregida', '3'));
    } finally {
      cola.continuar.complete();
    }
    final resumen = await sincronizacion;

    final pendiente = (await AppServices.sync.getPending()).single;
    expect(pendiente.id, 'corregida');
    expect(pendiente.lastError, isNull);
    final local = (await AppServices.readings.readingsForLot('10')).single;
    expect(local.id, 'corregida');
    expect(local.speciesId, isNull);
    expect(resumen.diferidas, 0);
    expect(resumen.enviadas, 0);
    expect(backend.operacionesRecibidas, isEmpty);
  });

  testWidgets('el resultado separa las especies pendientes de las visitas',
      (tester) async {
    const canal = MethodChannel('dev.fluttercommunity.plus/connectivity');
    final mensajero = tester.binding.defaultBinaryMessenger;
    mensajero.setMockMethodCallHandler(canal, (_) async => ['wifi']);
    addTearDown(() => mensajero.setMockMethodCallHandler(canal, null));
    await AppServices.readings
        .saveReading(lectura('con-especie', '3', especie: especieRegistrada));
    await AppServices.readings
        .saveReading(lectura('sin-visita', '4', visitaId: null));

    await tester.pumpWidget(const MaterialApp(home: SyncScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sincronizar'));
    await tester.pumpAndSettle();

    final controlador = SyncController.instance;
    expect(controlador.summary?.diferidas, 2);
    expect(controlador.summary?.enviadas, 1);
    expect(controlador.pendingCount, 2);
    expect(controlador.error,
        '1 registro confirmado · 1 sin visita · 1 con especie sin soporte.');
    expect(
        find.text('1 confirmadas · 1 sin visita · 1 con especie sin soporte'),
        findsOneWidget);
    expect(find.textContaining('2 sin visita'), findsNothing);
    expect(backend.operacionesRecibidas.map((op) => op['entidad']), ['visita']);
    expect((await AppServices.readings.readingsForLot('10')).map((r) => r.id),
        unorderedEquals(['con-especie', 'sin-visita']));
  });

  // ------------------------- resultado de lote informado sin conexión

  const syncLote = '4869b290-ac63-4d8c-aaf6-b62ddcc99b97';

  test('el resultado informado sin conexión se envía como planificacion_lote',
      () async {
    await AppServices.plannings.queueLotResult(
      'plan-1',
      loteId: '12',
      syncId: syncLote,
      executed: true,
    );
    await AppServices.sync.push();

    final op = backend.operacionesRecibidas.last;
    expect(op['entidad'], 'planificacion_lote');
    expect(op['registro_id'], syncLote);
    expect(op['linaje'], isNull);
    expect(op['datos'], {'plal_estado': 'ejecutada', 'plal_observacion': null});
    expect(await AppServices.sync.getPending(), isEmpty);
  });

  test('el resultado sin conexión conserva la justificación al reenviarse',
      () async {
    await AppServices.plannings.queueLotResult(
      'plan-1',
      loteId: '12',
      syncId: syncLote,
      executed: false,
      justification: 'Lluvia toda la mañana',
    );
    await AppServices.sync.push();

    expect(backend.operacionesRecibidas.last['datos'], {
      'plal_estado': 'no_ejecutada',
      'plal_observacion': 'Lluvia toda la mañana',
    });
  });

  test('no ejecutada sin justificación no se encola ni se envía', () async {
    await expectLater(
      AppServices.plannings.queueLotResult('plan-1',
          loteId: '12', syncId: syncLote, executed: false),
      throwsA(isA<DataException>()),
    );
    final pendientes = await AppServices.sync.getPending();
    expect(pendientes.where((p) => p.label.contains('Actividad')), isEmpty);
    expect(backend.operacionesRecibidas, isEmpty);
  });
}
