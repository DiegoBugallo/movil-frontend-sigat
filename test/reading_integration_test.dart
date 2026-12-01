import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vigilancia_durazno/app/shell_nav.dart';
import 'package:vigilancia_durazno/core/widgets/app_messenger.dart';
import 'package:vigilancia_durazno/data/app_services.dart';
import 'package:vigilancia_durazno/data/models/reading.dart';
import 'package:vigilancia_durazno/data/models/trap.dart';
import 'package:vigilancia_durazno/data/repositories/field_repositories.dart';
import 'package:vigilancia_durazno/features/reading/register_reading_screen.dart';
import 'package:vigilancia_durazno/features/visit/visit_controller.dart';

const _trap = Trap(
  id: '17',
  icaCode: '54518-602-5',
  label: 'ICA-005',
  lotId: '6',
  type: 'Jackson',
  lat: 0,
  lng: 0,
);
const _visitId = '3daef279-556d-491a-88fe-ccebfe865dcc';

class _RecordingReadings extends Fake implements ReadingsRepository {
  final saved = <Reading>[];

  @override
  Future<void> saveReading(Reading reading) async => saved.add(reading);
}

Future<void> _select<T>(WidgetTester tester, String label) async {
  await tester.tap(find.byType(DropdownButtonFormField<T>));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

Future<void> _save(WidgetTester tester) async {
  await tester.tap(find.text('Guardar lectura'));
  await tester.pumpAndSettle();
}

void main() {
  test('species survives visit assignment and local JSON into sync data', () {
    final local = {
      'id': 'reading-1',
      'trap_id': _trap.id,
      'trap_label': _trap.label,
      'lot_id': _trap.lotId,
      'observed_at': '2026-01-09T08:00:00.000Z',
      'specimens': 2,
      'condition': 'danada',
      'species_id': 2,
      'species_name': 'Anastrepha sp.',
      'body_change_date': '2026-01-08T14:30:00.000Z',
    };
    final withVisit = Reading.fromJson(local).copyWith(visitId: _visitId);
    final saved = withVisit.toJson();
    expect(saved, containsPair('visit_id', _visitId));
    expect(saved, containsPair('species_id', 2));
    expect(saved, containsPair('species_name', 'Anastrepha sp.'));
    final restored = Reading.fromJson(saved);
    expect(restored.speciesName, 'Anastrepha sp.');
    expect(restored.toSyncDatos(), {
      'visi_id': _visitId,
      'tram_id': 17,
      'lect_leida': true,
      'lect_especimenes': 2,
      'lect_justificacion': null,
      'lect_especies': [
        {'espm_id': 2, 'lect_conteo': 2}
      ],
      'cond_id': 2,
      'lect_fecha_cambio_cuerpo': '2026-01-08',
      'lect_fecha_cambio_atrayente': null,
      'lect_observaciones': null,
    });
  });

  test('legacy unread JSON preserves its fallback, never syncing a species',
      () {
    final reading = Reading.fromJson({
      'id': 'reading-2',
      'trap_id': _trap.id,
      'lot_id': _trap.lotId,
      'observed_at': '2026-01-09T08:00:00.000Z',
      'condition': 'noEncontrada',
    });
    expect(reading.toJson(), isNot(contains('species_id')));
    expect(reading.toJson(), isNot(contains('species_name')));
    expect(reading.toSyncDatos(), {
      'visi_id': null,
      'tram_id': 17,
      'lect_leida': false,
      'lect_especimenes': null,
      'lect_justificacion': 'Trampa no leída',
      'cond_id': 2,
      'lect_fecha_cambio_cuerpo': null,
      'lect_fecha_cambio_atrayente': null,
      'lect_observaciones': null,
    });
    final stale = Reading.fromJson({...reading.toJson(), 'species_id': 1});
    expect(stale.toSyncDatos(), reading.toSyncDatos());
  });

  group('registration form', () {
    final visit = VisitController.instance;
    late _RecordingReadings readings;

    setUp(() {
      final previousReadings = AppServices.readings;
      final wasOnline = AppServices.isOnline.value;
      final previousTab = ShellNav.tab.value;
      SharedPreferences.setMockInitialValues({});
      AppServices.isOnline.value = false;
      AppServices.readings = readings = _RecordingReadings();
      visit.reset();
      visit.visitId = _visitId;
      addTearDown(() {
        visit.reset();
        ShellNav.tab.value = previousTab;
        AppServices.readings = previousReadings;
        AppServices.isOnline.value = wasOnline;
      });
    });

    Future<void> open(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
        scaffoldMessengerKey: AppMessenger.key,
        home: const RegisterReadingScreen(trap: _trap),
      ));
      await tester.pumpAndSettle();
    }

    for (final (count, species, message) in [
      (
        '0',
        'Anastrepha sp.',
        'Con 0 especímenes selecciona "No captura" o "Sin especificar".',
      ),
      (
        '2',
        'No captura',
        'Si registraste 2 especímenes, no puedes elegir "No captura".',
      ),
    ]) {
      testWidgets('$count specimens rejects $species', (tester) async {
        await open(tester);
        await tester.enterText(find.byType(TextFormField).first, count);
        await _select<FlySpecies>(tester, species);
        await _save(tester);

        expect(find.text('Revisa la especie seleccionada'), findsOneWidget);
        expect(find.text(message), findsOneWidget);
        expect(readings.saved, isEmpty);
        expect(visit.readingsThisVisit, 0);
        AppMessenger.dismiss();
        await tester.pumpAndSettle();
      });
    }

    testWidgets('unread clears capture data and requires a justification',
        (tester) async {
      await open(tester);
      final count = find.byType(TextFormField).first;
      await tester.enterText(count, '2');
      await _select<FlySpecies>(tester, 'Ceratitis capitata');
      await _select<TrapCondition>(tester, 'No encontrada');
      expect(find.byType(DropdownButtonFormField<FlySpecies>), findsNothing);
      expect(find.text('No aplica (trampa no leída)'), findsOneWidget);
      expect(tester.widget<TextFormField>(count).enabled, isFalse);

      await _select<TrapCondition>(tester, 'En buen estado');
      expect(find.text('Sin especificar / Pendiente'), findsOneWidget);
      expect(tester.widget<TextFormField>(count).controller!.text, isEmpty);
      await _select<TrapCondition>(tester, 'No encontrada');
      final reason = find.byType(TextFormField).last;
      await tester.enterText(reason, '   ');
      await _save(tester);
      expect(
        find.text('Debes ingresar el motivo por el cual no se leyó la trampa'),
        findsOneWidget,
      );
      expect(readings.saved, isEmpty);
      expect(visit.readingsThisVisit, 0);

      await tester.enterText(reason, '  No estaba en el lote  ');
      await _save(tester);
      expect(find.text('Lectura guardada'), findsOneWidget);
      final stored = readings.saved.single;
      expect(stored.visitId, visit.visiIdParaLote(_trap.lotId));
      expect(stored.condition, TrapCondition.noEncontrada);
      expect(stored.specimens, 0);
      expect(stored.speciesId, isNull);
      expect(stored.speciesName, isNull);
      expect(stored.observations, 'No estaba en el lote');
      expect(visit.readingsThisVisit, 1);
      await tester.pump(const Duration(milliseconds: 1100));
    });

    testWidgets('valid capture saves its species and per-lot visit',
        (tester) async {
      await open(tester);
      await tester.enterText(find.byType(TextFormField).first, '2');
      await _select<FlySpecies>(tester, 'Ceratitis capitata');
      await _save(tester);
      expect(find.text('Lectura guardada'), findsOneWidget);
      final stored = readings.saved.single;
      expect(stored.visitId, visit.visiIdParaLote(_trap.lotId));
      expect(stored.specimens, 2);
      expect(stored.speciesId, 1);
      expect(stored.speciesName, 'Ceratitis capitata');
      expect(visit.readingsThisVisit, 1);
      await tester.pump(const Duration(milliseconds: 1100));
    });
  });
}
