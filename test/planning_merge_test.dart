import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vigilancia_durazno/app/routes.dart';
import 'package:vigilancia_durazno/core/widgets/widgets.dart';
import 'package:vigilancia_durazno/data/app_services.dart';
import 'package:vigilancia_durazno/data/local/pending_store.dart';
import 'package:vigilancia_durazno/data/models/planning.dart';
import 'package:vigilancia_durazno/data/repositories/field_repositories.dart';
import 'package:vigilancia_durazno/features/planning/planning_detail_screen.dart';
import 'package:vigilancia_durazno/features/planning/planning_inbox_controller.dart';
import 'package:vigilancia_durazno/features/planning/report_lot_result_screen.dart';

import 'support/backend_de_prueba.dart';

const _justificacion = 'El acceso estaba inundado.';

const _planBase = <String, dynamic>{
  'plan_id': 7,
  'usua_id_destinatario': 3,
  'destinatario': 'Destinatario',
  'plan_actividad': 'Muestreo',
  'plan_fecha_inicio': '2026-11-22',
  'plan_creada_en': '2026-11-15T10:00:00Z',
  'plan_estado': 'pendiente',
};

const _resumenTecnico = <String, dynamic>{
  ..._planBase,
  'tipo': 'tecnico',
  'rol_destinatario': 'TECNICO',
  'lotes': ['A', 'B', 'C'],
  'lote_ids': [10, 11, 12],
};

const _planTecnico = <String, dynamic>{
  ..._resumenTecnico,
  'resultados_lote': [
    {'lote_codigo': 'A', 'plal_estado': 'ejecutada'},
    {
      'lote_id': 11,
      'plal_estado': 'no_ejecutada',
      'plal_observacion': _justificacion,
    },
  ],
};

final _planCompletado = <String, dynamic>{
  ..._planTecnico,
  'plan_estado': 'completada',
  'resultados_lote': [
    {'lote_codigo': 'A', 'plal_estado': 'ejecutada'},
    {
      'lote_id': 11,
      'plal_estado': 'no_ejecutada',
      'plal_observacion': _justificacion,
    },
    {'lote_codigo': 'C', 'plal_estado': 'ejecutada'},
  ],
};

const _planProductor = <String, dynamic>{
  ..._planBase,
  'rol_destinatario': 'Productor',
};

Future<BackendDePrueba> _cargarBandeja(
  Map<String, dynamic> plan,
  String rol, {
  Map<String, dynamic>? detalle,
  bool cargarBandeja = true,
}) async {
  final backend = BackendDePrueba();
  final clave = backend.crearCuenta(
    usuario: 'destinatario.prueba',
    nombre: 'Destinatario',
    rol: rol,
    id: plan['usua_id_destinatario'] as int,
  );
  backend.respuestasExtra['GET /planificaciones'] = {
    'items': [plan],
  };
  if (detalle != null) {
    backend.respuestasExtra['GET /planificaciones/${plan['plan_id']}'] =
        detalle;
  }
  backend.conectarApp();
  final bandeja = PlanningInboxController.instance;
  addTearDown(() {
    AppServices.session.value = null;
    bandeja.reset();
  });
  AppServices.session.value = await AppServices.auth.login(
    username: 'destinatario.prueba',
    password: clave,
    remember: false,
  );
  if (cargarBandeja) await bandeja.load();
  return backend;
}

void main() {
  test('el plan técnico conserva IDs y resultados por código o por ID', () {
    final plan = Planning.fromApi(_planTecnico);
    final copia = Planning.fromJson(plan.copyWith().toJson());

    for (final actual in [plan, copia]) {
      expect(actual.target, PlanningTarget.tecnico);
      expect(actual.recipientCanRespond, isFalse);
      expect(actual.lotNames, ['Lote A', 'Lote B', 'Lote C']);
      expect(actual.lotIds, {'Lote A': '10', 'Lote B': '11', 'Lote C': '12'});
      expect(actual.resultOf('Lote A'), LotResult.ejecutada);
      expect(actual.resultOf('Lote B'), LotResult.noEjecutada);
      expect(actual.resultOf('Lote C'), LotResult.pendiente);
      expect(actual.lotJustifications, {'Lote B': _justificacion});
      expect(actual.allLotsResolved, isFalse);
    }
  });

  test('sin tipo, el rol distingue quién puede responder un plan pendiente',
      () {
    final tecnico = Planning.fromApi({
      ..._planBase,
      'rol_destinatario': 'Técnico',
    });
    final productor = Planning.fromApi(_planProductor);

    expect(tecnico.target, PlanningTarget.tecnico);
    expect(tecnico.recipientCanRespond, isFalse);
    expect(productor.target, PlanningTarget.productor);
    expect(productor.recipientCanRespond, isTrue);
    expect(
      productor.copyWith(status: PlanningStatus.aceptada).recipientCanRespond,
      isFalse,
    );
  });

  test('informar sin bandeja obtiene el ID del lote desde el detalle',
      () async {
    final backend = await _cargarBandeja(
      _resumenTecnico,
      'TECNICO',
      detalle: _planTecnico,
      cargarBandeja: false,
    );

    await expectLater(
      AppServices.plannings.reportLotResult('7', 'Lote C', executed: true),
      throwsA(isA<NotAvailableYet>()),
    );

    const envio = 'POST /planificaciones/7/lotes/12/resultado';
    expect(
      backend.peticiones.where((p) => p.contains('/planificaciones')),
      ['GET /planificaciones/7', envio],
    );
    expect(backend.cuerpos[envio], {
      'plal_estado': 'ejecutada',
      'plal_observacion': null,
    });
  });

  test('un detalle tardío de otro plan no cambia el lote del envío', () async {
    final backend = await _cargarBandeja(
      _resumenTecnico,
      'TECNICO',
      detalle: _planTecnico,
    );
    final anterior = Completer<Object?>();
    backend.respuestasDiferidas['GET /planificaciones/8'] = anterior.future;
    final solicitud = AppServices.plannings.getDetail('8');
    await AppServices.plannings.getDetail('7');
    anterior.complete({
      ..._resumenTecnico,
      'plan_id': 8,
      'lotes': ['C'],
      'lote_ids': [99],
      'resultados_lote': [],
    });
    await solicitud;

    const correcto = 'POST /planificaciones/7/lotes/12/resultado';
    backend.respuestasExtra[correcto] = _planCompletado;
    final resultado = await AppServices.plannings
        .reportLotResult('7', 'Lote C', executed: true)
        .then<Object>((plan) => plan, onError: (Object error) => error);
    expect(
        backend.peticiones.where((p) => p.endsWith('/resultado')), [correcto]);
    expect(
        resultado,
        isA<Planning>()
            .having((p) => p.status, 'estado', PlanningStatus.completada));
    expect(backend.cuerpos[correcto], {
      'plal_estado': 'ejecutada',
      'plal_observacion': null,
    });

    await expectLater(
      AppServices.plannings
          .reportLotResult('7', 'Lote C', executed: true, lotId: '99'),
      throwsA(isA<DataException>().having((e) => e.message, 'mensaje',
          'No se reconoce el lote de esta actividad.')),
    );
    expect(
        backend.peticiones.where((p) => p.endsWith('/resultado')), [correcto]);
  });

  testWidgets('dos lotes del mismo código tienen resultados independientes',
      (tester) async {
    final resumen = {
      ..._resumenTecnico,
      'lotes': ['A', 'A'],
      'lote_ids': [10, 12],
    };
    final detalle = {
      ...resumen,
      'resultados_lote': [
        {'lote_id': 10, 'lote_codigo': 'A', 'plal_estado': 'ejecutada'},
        {'lote_id': 12, 'lote_codigo': 'A', 'plal_estado': 'pendiente'},
      ],
    };
    final backend = await _cargarBandeja(resumen, 'TECNICO', detalle: detalle);
    await tester.binding.setSurfaceSize(const Size(800, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: const PlanningDetailScreen(planningId: '7'),
      onGenerateRoute: (settings) => MaterialPageRoute<void>(
        builder: (_) => ReportLotResultScreen(
            args: settings.arguments! as ReportLotResultArgs),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Ejecutada'), findsOneWidget);
    expect(find.text('Lote A (ID 10)'), findsOneWidget);
    expect(find.text('Lote A (ID 12)'), findsOneWidget);
    final copia = Planning.fromJson(
      Planning.fromApi(detalle).copyWith().toJson(),
    );
    expect(copia.assignedLots.map((l) => (l.id, l.result)), [
      ('10', LotResult.ejecutada),
      ('12', LotResult.pendiente),
    ]);
    expect(copia.allLotsResolved, isFalse);
    final informar = find.text('Informar resultado');
    expect(informar, findsOneWidget);

    await expectLater(
      AppServices.plannings.reportLotResult('7', 'Lote A', executed: true),
      throwsA(isA<DataException>().having((e) => e.message, 'mensaje',
          'Hay más de un lote con ese nombre en esta actividad.')),
    );
    expect(backend.peticiones.where((p) => p.endsWith('/resultado')), isEmpty);

    const correcto = 'POST /planificaciones/7/lotes/12/resultado';
    backend.respuestasExtra[correcto] = {
      ...detalle,
      'plan_estado': 'completada',
      'resultados_lote': [
        {'lote_id': 10, 'lote_codigo': 'A', 'plal_estado': 'ejecutada'},
        {'lote_id': 12, 'lote_codigo': 'A', 'plal_estado': 'ejecutada'},
      ],
    };
    await tester.tap(informar);
    await tester.pumpAndSettle();
    expect(find.text('Lote A (ID 12)'), findsOneWidget);
    await tester.tap(find.text('Enviar resultado'));
    await tester.pumpAndSettle();
    expect(
        backend.peticiones.where((p) => p.endsWith('/resultado')), [correcto]);
    expect(find.text('Completada'), findsOneWidget);
    expect(find.text('Informar resultado'), findsNothing);
  });

  testWidgets('el técnico informa solo el lote pendiente desde el detalle',
      (tester) async {
    final backend = await _cargarBandeja(
      _resumenTecnico,
      'TECNICO',
      detalle: _planTecnico,
    );
    await tester.binding.setSurfaceSize(const Size(800, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    RouteSettings? destino;
    await tester.pumpWidget(MaterialApp(
      home: const PlanningDetailScreen(planningId: '7'),
      onGenerateRoute: (settings) {
        destino = settings;
        return MaterialPageRoute<void>(
          settings: settings,
          builder: (_) => const Scaffold(body: SizedBox.shrink()),
        );
      },
    ));

    await tester.pumpAndSettle();

    expect(find.text('Lote A'), findsOneWidget);
    expect(find.text('Lote B'), findsOneWidget);
    expect(find.text('Ejecutada'), findsOneWidget);
    expect(find.text('No ejecutada'), findsOneWidget);
    expect(find.text(_justificacion), findsOneWidget);
    expect(find.text('Aceptar'), findsNothing);
    expect(find.text('Rechazar'), findsNothing);
    final informar = find.text('Informar resultado');
    expect(informar, findsOneWidget);
    await tester.tap(informar);
    await tester.pumpAndSettle();

    expect(destino?.name, AppRoutes.planningReportResult);
    expect(
      destino?.arguments,
      isA<ReportLotResultArgs>()
          .having((args) => args.planningId, 'planningId', '7')
          .having((args) => args.lotName, 'lotName', 'Lote C'),
    );
    expect(
      backend.peticiones.where((p) => p.startsWith('GET /planificaciones')),
      ['GET /planificaciones?bandeja=recibidas', 'GET /planificaciones/7'],
    );

    // Al volver a abrir, ni la bandeja ni el detalle anterior son fuente actual.
    backend.respuestasExtra['GET /planificaciones/7'] = _planCompletado;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(const MaterialApp(
      home: PlanningDetailScreen(planningId: '7'),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Completada'), findsOneWidget);
    expect(find.text('Ejecutada'), findsNWidgets(2));
    expect(find.text('Informar resultado'), findsNothing);
    expect(
      backend.peticiones.where((p) => p == 'GET /planificaciones/7'),
      hasLength(2),
    );
  });

  testWidgets('una respuesta de detalle tardía no deshace el resultado',
      (tester) async {
    final backend = await _cargarBandeja(_resumenTecnico, 'TECNICO');
    const detalle = 'GET /planificaciones/7';
    const resultado = 'POST /planificaciones/7/lotes/12/resultado';
    final primera = Completer<Object?>();
    backend.respuestasDiferidas[detalle] = primera.future;
    await tester.binding.setSurfaceSize(const Size(800, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final app = MaterialApp(
      home: const PlanningDetailScreen(planningId: '7'),
      onGenerateRoute: (settings) => MaterialPageRoute<void>(
        builder: (_) => ReportLotResultScreen(
            args: settings.arguments! as ReportLotResultArgs),
      ),
    );
    await tester.pumpWidget(app);
    await tester.pump();
    expect(backend.peticiones.where((p) => p == detalle), hasLength(1));

    await tester.pumpWidget(const SizedBox.shrink());
    backend.respuestasExtra[detalle] = _planTecnico;
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    expect(backend.peticiones.where((p) => p == detalle), hasLength(2));
    await tester.tap(find.text('Informar resultado'));
    await tester.pumpAndSettle();

    // También queda en vuelo una lectura más reciente cuando se confirma el POST.
    final ultima = Completer<Object?>();
    backend.respuestasDiferidas[detalle] = ultima.future;
    final recarga = PlanningInboxController.instance.loadDetail('7');
    await tester.pump();
    expect(backend.peticiones.where((p) => p == detalle), hasLength(3));

    backend.respuestasExtra[resultado] = _planCompletado;
    await tester.tap(find.text('Enviar resultado'));
    await tester.pumpAndSettle();
    expect(backend.peticiones.where((p) => p == resultado), hasLength(1));
    expect(find.text('Completada'), findsOneWidget);

    primera.complete(_planTecnico);
    await tester.pumpAndSettle();
    expect(find.text('Completada'), findsOneWidget);
    expect(find.text('Informar resultado'), findsNothing);

    ultima.complete(_planTecnico);
    await recarga;
    await tester.pumpAndSettle();
    expect(find.text('Completada'), findsOneWidget);
    expect(find.text('Informar resultado'), findsNothing);
  });

  test('un cambio de cuenta descarta la bandeja y las respuestas anteriores',
      () async {
    final backend = await _cargarBandeja(
      _resumenTecnico,
      'TECNICO',
      detalle: _planTecnico,
    );
    final bandeja = PlanningInboxController.instance;
    await bandeja.loadDetail('7');

    const lista = 'GET /planificaciones';
    const detalle = 'GET /planificaciones/7';
    const resultado = 'POST /planificaciones/7/lotes/12/resultado';
    final listaAnterior = Completer<Object?>();
    final detalleAnterior = Completer<Object?>();
    final resultadoAnterior = Completer<Object?>();
    backend.respuestasDiferidas[lista] = listaAnterior.future;
    backend.respuestasDiferidas[detalle] = detalleAnterior.future;
    backend.respuestasDiferidas[resultado] = resultadoAnterior.future;

    final carga = bandeja.load();
    final consulta = bandeja.loadDetail('7').then<Object?>(
          (_) => null,
          onError: (Object error) => error,
        );
    final envio = bandeja.reportLotResult('7', 'Lote C', executed: true);
    await Future<void>.delayed(Duration.zero);
    expect(backend.peticiones.where((p) => p == '$lista?bandeja=recibidas'),
        hasLength(2));
    expect(backend.peticiones.where((p) => p == detalle), hasLength(2));
    expect(backend.peticiones.where((p) => p == resultado), hasLength(1));

    final clave = backend.crearCuenta(
      usuario: 'otra.cuenta',
      nombre: 'Otra cuenta',
      rol: 'PRODUCTOR',
      id: 8,
    );
    AppServices.session.value = await AppServices.auth.login(
      username: 'otra.cuenta',
      password: clave,
      remember: false,
    );
    final estadoAlCambiar = (
      bandeja.byId('7')?.id,
      bandeja.pendingCount,
      bandeja.loading,
      bandeja.responding,
    );

    backend.respuestasExtra[lista] = {
      'items': [
        {..._planProductor, 'plan_id': 8, 'usua_id_destinatario': 8},
      ],
    };
    await bandeja.load();
    listaAnterior.complete({
      'items': [_resumenTecnico],
    });
    detalleAnterior.complete(_planTecnico);
    resultadoAnterior.complete(_planCompletado);
    await carga;
    final errorConsulta = await consulta;
    final seConfirmo = await envio;
    expect(estadoAlCambiar, (null, 0, false, false));
    expect(errorConsulta, isNull);
    expect(seConfirmo, isFalse);
    expect(bandeja.byId('7'), isNull);
    expect(bandeja.byId('8')?.recipientCanRespond, isTrue);
    expect(bandeja.pendingCount, 1);
    expect(bandeja.error, isNull);
  });

  testWidgets('si el detalle falla, el resumen no habilita informar lotes',
      (tester) async {
    final backend = await _cargarBandeja(_resumenTecnico, 'TECNICO');
    await tester.pumpWidget(const MaterialApp(
      home: PlanningDetailScreen(planningId: '7'),
    ));
    await tester.pumpAndSettle();

    expect(find.text('No se pudo cargar el detalle'), findsOneWidget);
    expect(find.text('Informar resultado'), findsNothing);
    expect(backend.peticiones, contains('GET /planificaciones/7'));

    backend.respuestasExtra['GET /planificaciones/7'] = _planTecnico;
    await tester.tap(find.text('Reintentar'));
    await tester.pumpAndSettle();

    expect(find.text('No se pudo cargar el detalle'), findsNothing);
    expect(find.text('Ejecutada'), findsOneWidget);
  });

  testWidgets('el productor conserva las acciones de aceptar y rechazar',
      (tester) async {
    final backend = await _cargarBandeja(_planProductor, 'PRODUCTOR');
    await tester.pumpWidget(const MaterialApp(
      home: PlanningDetailScreen(planningId: '7'),
    ));

    expect(find.text('Aceptar'), findsOneWidget);
    expect(find.text('Rechazar'), findsOneWidget);
    expect(find.text('Informar resultado'), findsNothing);
    expect(backend.peticiones, isNot(contains('GET /planificaciones/7')));
  });

  testWidgets(
      'sin red, informar resultado encola localmente, actualiza la UI y sincroniza al reconectar',
      (tester) async {
    const syncId = '4869b290-ac63-4d8c-aaf6-b62ddcc99b97';
    final detalleConSync = {
      ..._planTecnico,
      'resultados_lote': [
        {'lote_id': 10, 'lote_codigo': 'A', 'plal_estado': 'ejecutada'},
        {
          'lote_id': 11,
          'lote_codigo': 'B',
          'plal_estado': 'no_ejecutada',
          'plal_observacion': _justificacion,
        },
        {
          'lote_id': 12,
          'lote_codigo': 'C',
          'plal_estado': 'pendiente',
          'plal_sync_id': syncId,
        },
      ],
    };
    final backend = await _cargarBandeja(
      _resumenTecnico,
      'TECNICO',
      detalle: detalleConSync,
    );
    await PlanningInboxController.instance.loadDetail('7');
    AppServices.isOnline.value = false;
    addTearDown(() => AppServices.isOnline.value = true);
    backend.peticiones.clear();

    await tester.binding.setSurfaceSize(const Size(800, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      scaffoldMessengerKey: AppMessenger.key,
      home: const PlanningDetailScreen(planningId: '7'),
      onGenerateRoute: (settings) => MaterialPageRoute<void>(
        builder: (_) => ReportLotResultScreen(
            args: settings.arguments! as ReportLotResultArgs),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Informar resultado'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enviar resultado'));
    await tester.pumpAndSettle();

    // Ninguna petición HTTP mientras está sin red.
    expect(backend.peticiones, isEmpty);
    expect(find.text('Guardado localmente · se enviará al reconectar'),
        findsOneWidget);
    // La planificación en memoria muestra el resultado local, pero el estado
    // sigue pendiente: solo el servidor puede completarla.
    final actualizada = PlanningInboxController.instance.byId('7')!;
    expect(actualizada.resultOf('Lote C'), LotResult.ejecutada);
    expect(actualizada.status, PlanningStatus.pendiente);
    expect(find.text('Completada'), findsNothing);
    expect(find.text('Resultados pendientes de enviar'), findsOneWidget);
    expect(find.text('Pendiente de enviar'), findsOneWidget);
    expect(find.text('Corregir resultado'), findsOneWidget);

    // El registro está en la cola local y visible en sincronización.
    final cola = await AppServices.pending.forOwner('3');
    expect(cola, hasLength(1));
    expect(cola.single.kind, PendingKind.resultadoLote);
    expect(cola.single.payload['plal_sync_id'], syncId);
    expect(cola.single.payload['lote_id'], 12);
    expect(cola.single.payload['lot_name'], 'Lote C');
    expect(await AppServices.sync.getPending(), hasLength(1));

    // Al reconectar se envía en POST /sincronizacion/lotes y se limpia de la cola.
    backend.syncIdsPlanificacionLote.add(syncId);
    AppServices.isOnline.value = true;
    await AppServices.sync.push();
    expect(
        backend.operacionesRecibidas.single['entidad'], 'planificacion_lote');
    expect(backend.operacionesRecibidas.single['registro_id'], syncId);
    expect(await AppServices.sync.getPending(), isEmpty);
  });

  test('sin plal_sync_id del servidor no se inventa un identificador',
      () async {
    final backend = await _cargarBandeja(
      _resumenTecnico,
      'TECNICO',
      detalle: _planTecnico,
    );
    await PlanningInboxController.instance.loadDetail('7');
    AppServices.isOnline.value = false;
    addTearDown(() => AppServices.isOnline.value = true);

    final ok = await PlanningInboxController.instance
        .reportLotResult('7', 'Lote C', executed: true);

    expect(ok, isFalse);
    expect(
      PlanningInboxController.instance.error,
      contains('identificador de sincronización'),
    );
    expect(await AppServices.pending.forOwner('3'), isEmpty);
    expect(backend.peticiones.where((p) => p.endsWith('/resultado')), isEmpty);
  });

  test('el detalle guardado permite informar sin red tras reiniciar la app',
      () async {
    const syncId = '4869b290-ac63-4d8c-aaf6-b62ddcc99b97';
    final detalleConSync = {
      ..._planTecnico,
      'resultados_lote': [
        {'lote_id': 10, 'lote_codigo': 'A', 'plal_estado': 'ejecutada'},
        {
          'lote_id': 11,
          'lote_codigo': 'B',
          'plal_estado': 'no_ejecutada',
          'plal_observacion': _justificacion,
        },
        {
          'lote_id': 12,
          'lote_codigo': 'C',
          'plal_estado': 'pendiente',
          'plal_sync_id': syncId,
        },
      ],
    };
    await _cargarBandeja(_resumenTecnico, 'TECNICO', detalle: detalleConSync);
    final bandeja = PlanningInboxController.instance;
    await bandeja.loadDetail('7');
    bandeja.reset(); // como si se cerrara y abriera la app

    AppServices.isOnline.value = false;
    addTearDown(() => AppServices.isOnline.value = true);
    await bandeja.loadDetail('7');

    expect(bandeja.hasDetail('7'), isTrue);
    expect(bandeja.byId('7')?.assignedLots.last.syncId, syncId);
    final ok = await bandeja.reportLotResult('7', 'Lote C', executed: true);
    expect(ok, isTrue);
    expect(await AppServices.pending.forOwner('3'), hasLength(1));
  });

  test('una corrección en línea descarta el resultado local pendiente',
      () async {
    const syncId = '4869b290-ac63-4d8c-aaf6-b62ddcc99b97';
    final detalleConSync = {
      ..._planTecnico,
      'resultados_lote': [
        {'lote_id': 10, 'lote_codigo': 'A', 'plal_estado': 'ejecutada'},
        {
          'lote_id': 11,
          'lote_codigo': 'B',
          'plal_estado': 'no_ejecutada',
          'plal_observacion': _justificacion,
        },
        {
          'lote_id': 12,
          'lote_codigo': 'C',
          'plal_estado': 'pendiente',
          'plal_sync_id': syncId,
        },
      ],
    };
    final backend = await _cargarBandeja(_resumenTecnico, 'TECNICO',
        detalle: detalleConSync);
    final bandeja = PlanningInboxController.instance;
    await bandeja.loadDetail('7');

    AppServices.isOnline.value = false;
    addTearDown(() => AppServices.isOnline.value = true);
    expect(
      await bandeja.reportLotResult('7', 'Lote C',
          executed: false, justification: _justificacion),
      isTrue,
    );
    expect(
      (await AppServices.pending.forOwner('3'))
          .where((p) => p.kind == PendingKind.resultadoLote),
      hasLength(1),
    );
    expect(bandeja.hasPendingResult('7', syncId), isTrue);

    const correcto = 'POST /planificaciones/7/lotes/12/resultado';
    backend.respuestasExtra[correcto] = _planCompletado;
    AppServices.isOnline.value = true;
    expect(
      await bandeja.reportLotResult('7', 'Lote C', executed: true),
      isTrue,
    );

    expect(
      (await AppServices.pending.forOwner('3'))
          .where((p) => p.kind == PendingKind.resultadoLote),
      isEmpty,
    );
    expect(bandeja.hasPendingResult('7', syncId), isFalse);
    expect(bandeja.hasPendingResults('7'), isFalse);
    expect(backend.cuerpos[correcto], {
      'plal_estado': 'ejecutada',
      'plal_observacion': null,
    });
  });

  test('el detalle del servidor no oculta un resultado local pendiente',
      () async {
    const syncId = '4869b290-ac63-4d8c-aaf6-b62ddcc99b97';
    final detalleConSync = {
      ..._planTecnico,
      'resultados_lote': [
        {'lote_id': 10, 'lote_codigo': 'A', 'plal_estado': 'ejecutada'},
        {
          'lote_id': 11,
          'lote_codigo': 'B',
          'plal_estado': 'no_ejecutada',
          'plal_observacion': _justificacion,
        },
        {
          'lote_id': 12,
          'lote_codigo': 'C',
          'plal_estado': 'pendiente',
          'plal_sync_id': syncId,
        },
      ],
    };
    await _cargarBandeja(_resumenTecnico, 'TECNICO', detalle: detalleConSync);
    final bandeja = PlanningInboxController.instance;
    await bandeja.loadDetail('7');

    AppServices.isOnline.value = false;
    addTearDown(() => AppServices.isOnline.value = true);
    expect(
        await bandeja.reportLotResult('7', 'Lote C', executed: true), isTrue);
    expect(bandeja.byId('7')?.status, PlanningStatus.pendiente);

    // El servidor todavía no confirma el resultado, pero el detalle se recarga:
    // el resultado local debe seguir visible y marcado como pendiente.
    AppServices.isOnline.value = true;
    await bandeja.loadDetail('7');

    final actual = bandeja.byId('7')!;
    expect(actual.resultOf('Lote C'), LotResult.ejecutada);
    expect(actual.status, PlanningStatus.pendiente);
    expect(bandeja.hasPendingResult('7', syncId), isTrue);
    expect(bandeja.hasPendingResults('7'), isTrue);
  });
}
