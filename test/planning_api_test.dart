import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vigilancia_durazno/data/app_services.dart';
import 'package:vigilancia_durazno/data/local/pending_store.dart';
import 'package:vigilancia_durazno/data/models/planning.dart';
import 'package:vigilancia_durazno/data/repositories/field_repositories.dart';
import 'package:vigilancia_durazno/features/agronomist/new_planning_wizard_screen.dart';

import 'support/backend_de_prueba.dart';

const _rechazada = <String, dynamic>{
  'plan_id': 7,
  'usua_id_destinatario': 5,
  'destinatario': 'Destinatario',
  'rol_destinatario': 'TECNICO',
  'tipo': 'tecnico',
  'plan_actividad': 'Muestreo',
  'plan_fecha_inicio': '2026-11-03',
  'plan_creada_en': '2026-10-29T00:00:00Z',
  'plan_estado': 'rechazada',
  'lotes': ['A', 'A'],
  'lote_ids': [10, 12],
};

/// Planificaciones: lo que hace el CLIENTE (rutas, cuerpos, validaciones antes de enviar).
/// Las reglas de negocio (solo el destinatario responde, una sola respuesta, aviso al
/// destinatario) las aplica el backend en `/planificaciones…`, que hoy responde 501: la app
/// lo dice y no finge que se guardó.
void main() {
  late BackendDePrueba backend;
  late PendingStore pendientes;

  Planning nueva({
    PlanningDoc? doc,
    List<String> lotes = const [],
    List<String?> ids = const [],
  }) =>
      Planning(
        id: 'local',
        target: PlanningTarget.tecnico,
        recipientId: '5',
        recipientName: 'Destinatario',
        activity: 'Muestreo',
        lotNames: lotes,
        lotIdsInOrder: ids,
        startDate: DateTime(2026, 11, 3),
        createdAt: DateTime(2026, 10, 29),
        createdByName: 'Agrónomo',
        doc: doc,
      );

  setUp(() async {
    backend = BackendDePrueba();
    final clave = backend.crearCuenta(
        usuario: 'agro.prueba',
        nombre: 'Agrónomo Prueba',
        rol: 'AGRONOMO_SUPERVISOR');
    pendientes = backend.conectarApp();
    AppServices.session.value = await AppServices.auth
        .login(username: 'agro.prueba', password: clave, remember: false);
  });
  tearDown(() => AppServices.session.value = null);

  test('bandejas: recibidas y creadas piden su filtro al servidor', () async {
    await expectLater(AppServices.plannings.getReceived('1'),
        throwsA(isA<NotAvailableYet>()));
    await expectLater(
        AppServices.plannings.getCreated(), throwsA(isA<NotAvailableYet>()));
    expect(
        backend.peticiones,
        containsAll([
          'GET /planificaciones?bandeja=recibidas',
          'GET /planificaciones?bandeja=creadas'
        ]));
  });

  test('responder va a la ruta del contrato; con 501 se informa y no se finge',
      () async {
    await expectLater(
        AppServices.plannings.accept('7'), throwsA(isA<NotAvailableYet>()));
    await expectLater(
        AppServices.plannings.reject('7', '  Esa semana estoy en cosecha  '),
        throwsA(isA<NotAvailableYet>()));
    expect(
        backend.peticiones,
        containsAll([
          'POST /planificaciones/7/aceptacion',
          'POST /planificaciones/7/rechazo'
        ]));
    expect(backend.cuerpos['POST /planificaciones/7/rechazo'],
        {'motivo': 'Esa semana estoy en cosecha'});
  });

  test('rechazar sin motivo no llega al servidor, ni con espacios', () async {
    for (final motivo in ['', '    ']) {
      await expectLater(AppServices.plannings.reject('7', motivo),
          throwsA(isA<DataException>()));
    }
    expect(backend.peticiones.where((p) => p.contains('rechazo')), isEmpty);
  });

  test('"no ejecutada" exige justificación antes de enviar', () async {
    await expectLater(
      AppServices.plannings
          .reportLotResult('7', 'Lote A', executed: false, justification: '  '),
      throwsA(isA<DataException>()),
    );
    expect(backend.peticiones.where((p) => p.contains('/resultado')), isEmpty);
  });

  test('crear: los lotes viajan por su lote_id del servidor', () async {
    backend.respuestasExtra['GET /planificaciones/lotes-asignables'] = [
      {
        'lote_id': 10,
        'lote_codigo': 'A',
        'lote_descripcion': 'Lote A',
        'pred_id': 1,
        'pred_nombre': 'Predio'
      },
    ];
    final lotes = await AppServices.plannings.getAssignableLots();
    expect(lotes, ['Predio · Lote A']);

    await expectLater(AppServices.plannings.create(nueva(lotes: lotes)),
        throwsA(isA<NotAvailableYet>()));
    final cuerpo =
        backend.cuerpos['POST /planificaciones'] as Map<String, dynamic>;
    expect(cuerpo['lote_ids'], [10]);
    expect(cuerpo['usua_id_destinatario'], 5);
    expect(cuerpo['plan_fecha_inicio'], '2026-11-03');
  });

  test('crear conserva los IDs propios de un plan con códigos repetidos',
      () async {
    backend.respuestasExtra['GET /planificaciones'] = {
      'items': [_rechazada],
    };
    final original = (await AppServices.plannings.getCreated()).single;

    await expectLater(
      AppServices.plannings.create(
        original.copyWith(status: PlanningStatus.pendiente),
      ),
      throwsA(isA<NotAvailableYet>()),
    );
    expect(backend.cuerpos['POST /planificaciones'], {
      'usua_id_destinatario': 5,
      'plan_actividad': 'Muestreo',
      'plan_fecha_inicio': '2026-11-03',
      'plan_fecha_fin': null,
      'plan_hora_desde': null,
      'plan_hora_hasta': null,
      'plan_observaciones': null,
      'plan_id_origen': null,
      'lote_ids': [10, 12],
    });
  });

  test('crear no envía una selección parcial ni un nombre ambiguo', () async {
    backend.respuestasExtra['GET /planificaciones/lotes-asignables'] = [
      {'lote_id': 10, 'lote_codigo': 'A', 'pred_nombre': 'Predio'},
      {'lote_id': 11, 'lote_codigo': 'B', 'pred_nombre': 'Predio'},
      {'lote_id': 12, 'lote_codigo': 'B', 'pred_nombre': 'Predio'},
    ];
    await AppServices.plannings.getAssignableLots();

    for (final (lotes, ids, sinResolver)
        in <(List<String>, List<String?>, String)>[
      (['Predio · Lote A', 'Lote sin ID'], [], 'Lote sin ID'),
      (['Predio · Lote B'], [], 'Predio · Lote B'),
      (['Predio · Lote A'], [null], 'Predio · Lote A'),
    ]) {
      await expectLater(
        AppServices.plannings.create(nueva(lotes: lotes, ids: ids)),
        throwsA(isA<DataException>().having((e) => e.message, 'mensaje',
            'No se pudo identificar el lote "$sinResolver" con certeza.')),
      );
      expect(backend.peticiones, isNot(contains('POST /planificaciones')));
      expect(backend.cuerpos, isNot(contains('POST /planificaciones')));
    }
  });

  testWidgets('reemitir conserva ambos lotes y no elige otro del mismo código',
      (tester) async {
    backend.respuestasExtra['GET /planificaciones/destinatarios'] = [
      {'usua_id': 5, 'nombre': 'Destinatario'},
    ];
    backend.respuestasExtra['GET /planificaciones/lotes-asignables'] = [
      {'lote_id': 10, 'lote_codigo': 'A', 'pred_nombre': 'Norte'},
      {'lote_id': 99, 'lote_codigo': 'A', 'pred_nombre': 'Sur'},
    ];
    await tester.binding.setSurfaceSize(const Size(800, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: NewPlanningWizardScreen(
        target: PlanningTarget.tecnico,
        from: Planning.fromApi(_rechazada),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('dd / mm / aaaa').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Siguiente'));
    await tester.pumpAndSettle();
    expect(find.text('Lote A (ID 10)'), findsOneWidget);
    expect(find.text('Lote A (ID 12)'), findsOneWidget);
    expect(find.text('Norte · Lote A'), findsNothing);
    expect(find.text('2 lote(s) seleccionado(s)'), findsOneWidget);
    await tester.tap(find.text('Siguiente'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Guardar asignación'));
    await tester.pumpAndSettle();

    final cuerpo =
        backend.cuerpos['POST /planificaciones'] as Map<String, dynamic>;
    expect(cuerpo['lote_ids'], [10, 12]);
    expect(cuerpo['usua_id_destinatario'], 5);
    expect(backend.peticiones.where((p) => p == 'POST /planificaciones'),
        hasLength(1));
  });

  testWidgets('reemitir para un productor conserva los dos IDs de lote',
      (tester) async {
    const instrucciones = 'Revisar el riego de ambos lotes.';
    backend.respuestasExtra['GET /planificaciones'] = {
      'items': [
        {
          ..._rechazada,
          'rol_destinatario': 'PRODUCTOR',
          'tipo': 'productor',
          'plan_observacion_respuesta': 'No puedo en la fecha propuesta.',
          'plan_observaciones': instrucciones,
        },
      ],
    };
    backend.respuestasExtra['GET /planificaciones/destinatarios'] = [
      {'usua_id': 5, 'nombre': 'Destinatario'},
    ];
    final original = (await AppServices.plannings.getCreated()).single;
    await tester.binding.setSurfaceSize(const Size(800, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: NewPlanningWizardScreen(target: original.target, from: original),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('dd / mm / aaaa').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Siguiente'));
    await tester.pumpAndSettle();
    expect(find.text('Subir documento (instrucciones)'), findsOneWidget);
    await tester.tap(find.text('Siguiente'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Guardar planeación'));
    await tester.pumpAndSettle();

    const envio = 'POST /planificaciones';
    final cuerpo = backend.cuerpos[envio] as Map<String, dynamic>;
    expect(cuerpo['lote_ids'], [10, 12]);
    expect(cuerpo['usua_id_destinatario'], 5);
    expect(cuerpo['plan_observaciones'], instrucciones);
    expect(backend.peticiones.where((p) => p == envio), hasLength(1));
    expect(backend.peticiones,
        isNot(contains('GET /planificaciones/lotes-asignables')));
  });

  test('crear con documento: la subida aún no existe, no se envía nada',
      () async {
    const doc =
        PlanningDoc(id: 'd', fileName: 'instrucciones.pdf', sizeBytes: 10);
    await expectLater(AppServices.plannings.create(nueva(doc: doc)),
        throwsA(isA<NotAvailableYet>()));
    expect(backend.peticiones, isNot(contains('POST /planificaciones')));
  });

  test(
      'terminar la visita de un lote deja su resultado PENDIENTE en el teléfono',
      () async {
    await AppServices.plannings.markLotExecutedForUser('1', 'Lote A');
    final cola = await pendientes.forOwner('1');
    expect(cola.single.kind, PendingKind.resultadoLote);
  });

  test(
      'modelo: la actividad del técnico ya viene autorizada; la planeación del productor se responde',
      () {
    Planning desde(String rol) => Planning.fromApi({
          'plan_id': 7,
          'plan_actividad': 'Muestreo',
          'plan_fecha_inicio': '2026-11-22',
          'plan_estado': 'pendiente',
          'plan_creada_en': '2026-11-15T10:00:00Z',
          'usua_id_destinatario': 3,
          'destinatario': 'Destinatario',
          'rol_destinatario': rol,
          'creador': 'Agrónomo',
          'lotes': ['A'],
        });
    expect(desde('Técnico').recipientCanRespond, isFalse);
    expect(desde('Productor').recipientCanRespond, isTrue);
    expect(desde('Productor').status.canRespond, isTrue);
  });
}
