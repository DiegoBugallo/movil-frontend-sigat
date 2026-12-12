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
          {FlySpecies? especie,
          String? nombreEspecie,
          int conteo = 4,
          String? visitaId = visita}) =>
      Reading(
        id: id,
        trapId: trampa,
        trapLabel: 'ICA-00$trampa',
        lotId: '10',
        observedAt: inicio.add(Duration(
          days: visitaId == otraVisita ? 1 : 0,
          minutes: 5,
        )),
        specimens: conteo,
        condition: TrapCondition.buenEstado,
        visitId: visitaId,
        speciesId: especie?.id,
        speciesName: especie?.name ?? nombreEspecie,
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

  test('la lectura con especie se envía como desglose lect_especies', () async {
    const especie = FlySpecies(id: 1, name: 'Ceratitis capitata');
    await AppServices.readings
        .saveReading(lectura('con-especie', '3', especie: especie));
    await AppServices.readings.saveReading(lectura('sin-especie', '4'));

    final resumen = await AppServices.sync.push();

    // La visita del setUp también viaja en el mismo lote.
    expect(resumen.confirmadas, 3);
    expect(resumen.diferidas, 0);
    expect(resumen.rechazadas, 0);
    expect(resumen.enRevision, 0);
    expect(backend.operacionesRecibidas, hasLength(3));
    final enviadas =
        backend.operacionesRecibidas.map((o) => o['datos'] as Map).toList();
    final conEspecie = enviadas.singleWhere((d) => d['tram_id'] == 3);
    expect(conEspecie['lect_especies'], [
      {'espm_id': especie.id, 'lect_conteo': 4},
    ]);
    expect(conEspecie['lect_especimenes'], 4);
    expect(conEspecie, isNot(contains('espm_id')));
    final sinEspecie = enviadas.singleWhere((d) => d['tram_id'] == 4);
    expect(sinEspecie, isNot(contains('lect_especies')));
    expect(await AppServices.sync.getPending(), isEmpty);

    expect((await AppServices.sync.push()).diferidas, 0);
    expect(backend.operacionesRecibidas, hasLength(3));
  });

  for (final caso in ['conteo cero', 'nombre sin id']) {
    test('se difiere la lectura con especie que no se puede desglosar: $caso',
        () async {
      final diferida = caso == 'conteo cero'
          ? lectura('diferida', '3', especie: FlySpecies.defaults[2], conteo: 0)
          : lectura('diferida', '3', nombreEspecie: especieRegistrada.name);
      await AppServices.readings.saveReading(diferida);
      await AppServices.readings
          .saveReading(lectura('cero-sin-especie', '4', conteo: 0));

      final resumen = await AppServices.sync.push();

      expect(resumen.diferidas, 1);
      expect(resumen.confirmadas, 2);
      expect(resumen.enviadas, 2);
      expect(resumen.hayPendientes, isTrue);
      expect(
          describirLecturasDiferidas(resumen), ['1 con especie por corregir']);
      expect(backend.operacionesRecibidas.map((op) => op['entidad']),
          ['visita', 'lectura_trampa']);
      final enviada = backend.operacionesRecibidas.last['datos'] as Map;
      expect(enviada['tram_id'], 4);
      expect(enviada['lect_especimenes'], 0);
      expect(enviada, isNot(contains('lect_especies')));
      final pendiente = (await AppServices.sync.getPending()).single;
      expect(pendiente.id, diferida.id);
      expect(
          pendiente.lastError,
          'Corrige la lectura: selecciona una especie del catálogo con un conteo '
          'mayor que cero, o guárdala sin especie si no hubo captura.');
      final local = (await AppServices.readings.readingsForLot('10')).single;
      expect(local.toJson(), diferida.toJson());

      final reintento = await AppServices.sync.push();
      expect(reintento.diferidas, 1);
      expect(reintento.enviadas, 0);
      expect(backend.operacionesRecibidas, hasLength(2));
    });
  }

  test('la especie de una visita anterior se envía antes de la siguiente',
      () async {
    await AppServices.readings
        .saveReading(lectura('anterior', '3', especie: especieRegistrada));
    await AppServices.sync.push();
    final primera = backend.operacionesRecibidas
        .singleWhere((op) => op['entidad'] == 'lectura_trampa')['datos'] as Map;
    expect(primera['visi_id'], visita);
    expect(primera['lect_especies'], [
      {'espm_id': especieRegistrada.id, 'lect_conteo': 4},
    ]);
    expect(await AppServices.sync.getPending(), isEmpty);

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
        unorderedEquals(['posterior']));
    final resumen = await AppServices.sync.push();
    expect(resumen.confirmadas, 2);
    expect(resumen.diferidas, 0);
    final enviada = backend.operacionesRecibidas.last['datos'] as Map;
    expect(enviada['visi_id'], otraVisita);
    expect(enviada['tram_id'], 3);
    expect(await AppServices.sync.getPending(), isEmpty);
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

  testWidgets('el resultado separa las lecturas sin visita de las enviadas',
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
    expect(controlador.summary?.diferidas, 1);
    expect(controlador.summary?.enviadas, 2);
    expect(controlador.pendingCount, 1);
    expect(controlador.error, '2 registros confirmados · 1 sin visita.');
    expect(find.text('2 confirmadas · 1 sin visita'), findsOneWidget);
    expect(find.textContaining('2 sin visita'), findsNothing);
    expect(backend.operacionesRecibidas.map((op) => op['entidad']),
        ['visita', 'lectura_trampa']);
    expect((await AppServices.readings.readingsForLot('10')).map((r) => r.id),
        unorderedEquals(['sin-visita']));
  });

  // ------------------------- resultado de lote informado sin conexión

  const syncLote = '4869b290-ac63-4d8c-aaf6-b62ddcc99b97';

  test('el resultado informado sin conexión se envía como planificacion_lote',
      () async {
    await AppServices.plannings.queueLotResult(
      'plan-1',
      loteId: '12',
      syncId: syncLote,
      lotName: 'Lote Norte',
      executed: true,
    );
    final cola = await AppServices.pending.forOwner('5');
    final guardado =
        cola.singleWhere((r) => r.kind == PendingKind.resultadoLote);
    expect(guardado.payload['plan_id'], 'plan-1');
    expect(guardado.payload['plal_sync_id'], syncLote);
    expect(guardado.payload['lote_id'], 12);
    expect(guardado.payload['lot_name'], 'Lote Norte');
    expect(guardado.payload['plal_estado'], 'ejecutada');
    expect(guardado.payload['plal_observacion'], isNull);
    expect(DateTime.tryParse(guardado.payload['t_observacion'] as String),
        isNotNull);
    final pendientesAntes = await AppServices.sync.getPending();
    expect(
      pendientesAntes.where((p) => p.label.contains('Lote Norte')),
      hasLength(1),
    );

    backend.syncIdsPlanificacionLote.add(syncLote);
    await AppServices.sync.push();

    final op = backend.operacionesRecibidas.last;
    expect(op['entidad'], 'planificacion_lote');
    expect(op['accion'], 'crear');
    expect(op['registro_id'], syncLote);
    expect(op['linaje'], isNull);
    expect(op['hash_contenido'], matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(op['datos'], {'plal_estado': 'ejecutada', 'plal_observacion': null});
    expect(await AppServices.sync.getPending(), isEmpty);
  });

  test('sin plal_sync_id del servidor no se encola ningún resultado', () async {
    await expectLater(
      AppServices.plannings.queueLotResult(
        'plan-9',
        loteId: '15',
        syncId: '',
        lotName: 'Lote Sur',
        executed: true,
      ),
      throwsA(isA<DataException>().having((e) => e.message, 'mensaje',
          contains('identificador de sincronización'))),
    );
    await expectLater(
      AppServices.plannings.queueLotResult(
        'plan-9',
        loteId: '15',
        syncId: 'no-es-un-uuid',
        lotName: 'Lote Sur',
        executed: true,
      ),
      throwsA(isA<DataException>()
          .having((e) => e.message, 'mensaje', contains('no es válido'))),
    );
    final resultados = (await AppServices.pending.forOwner('5'))
        .where((p) => p.kind == PendingKind.resultadoLote);
    expect(resultados, isEmpty);
    expect(backend.operacionesRecibidas, isEmpty);
  });

  test('un resultado viejo sin plal_sync_id se descarta antes de enviarse',
      () async {
    await AppServices.pending.put(PendingRecord(
      id: 'plal-huerfano',
      ownerId: '5',
      kind: PendingKind.resultadoLote,
      label: 'Lote Viejo · ejecutada',
      observedAt: DateTime(2026, 11, 1),
      lotId: '12',
      payload: const {
        'plan_id': 'plan-1',
        'lote_id': 12,
        'lot_name': 'Lote Viejo',
        'plal_estado': 'ejecutada',
      },
    ));

    final pendientes = await AppServices.sync.getPending();
    expect(pendientes.where((p) => p.id == 'plal-huerfano'), isEmpty);
    final resultados = (await AppServices.pending.forOwner('5'))
        .where((p) => p.kind == PendingKind.resultadoLote);
    expect(resultados, isEmpty);
    await AppServices.sync.push();
    expect(
      backend.operacionesRecibidas
          .where((o) => o['entidad'] == 'planificacion_lote'),
      isEmpty,
    );
  });

  test('el servidor rechaza un planificacion_lote con sync id desconocido',
      () async {
    await AppServices.plannings.queueLotResult(
      'plan-1',
      loteId: '12',
      syncId: syncLote,
      lotName: 'Lote Norte',
      executed: true,
    );
    await AppServices.sync.push();

    final op = backend.operacionesRecibidas
        .singleWhere((o) => o['entidad'] == 'planificacion_lote');
    expect(op['registro_id'], syncLote);
    final pendiente = (await AppServices.sync.getPending())
        .singleWhere((p) => p.label.contains('Lote Norte'));
    expect(pendiente.lastError, contains('plal_sync_id'));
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
    backend.syncIdsPlanificacionLote.add(syncLote);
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
