import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vigilancia_durazno/app/routes.dart';
import 'package:vigilancia_durazno/data/app_services.dart';
import 'package:vigilancia_durazno/data/models/home_summary.dart';
import 'package:vigilancia_durazno/data/models/user_session.dart';
import 'package:vigilancia_durazno/features/agronomist/lot_summary_screen.dart';
import 'package:vigilancia_durazno/features/history/visit_detail_screen.dart';
import 'package:vigilancia_durazno/features/planning/report_lot_result_screen.dart';

void main() {
  test('el resumen conserva la última sincronización y los envíos por decidir',
      () {
    final summary = HomeSummary.fromJson({
      'date': '2026-11-20',
      'last_sync': '2026-11-20T15:01:00Z',
      'operations_to_decide': 2,
    });
    final withoutCounts = HomeSummary.fromJson({'date': '2026-11-20'});

    expect(summary.lastSync, DateTime.utc(2026, 11, 20, 15, 1));
    expect(summary.operationsToDecide, 2);
    expect(withoutCounts.lastSync, isNull);
    expect(withoutCounts.operationsToDecide, isNull);
  });

  testWidgets('las tres rutas conservan sus argumentos y su rol técnico', (
    tester,
  ) async {
    final previousSession = AppServices.session.value;
    addTearDown(() => AppServices.session.value = previousSession);
    AppServices.session.value = const UserSession(
      userId: '1',
      username: 'tecnico',
      displayName: 'Técnico de prueba',
      shortName: 'Técnico',
      role: UserRole.tecnico,
      scope: '',
      device: 'Móvil',
      token: '',
    );
    await tester.pumpWidget(const SizedBox());
    final context = tester.element(find.byType(SizedBox));

    Widget generatePage(String name, Object arguments) {
      final settings = RouteSettings(name: name, arguments: arguments);
      final route = AppRoutes.onGenerateRoute(settings);
      expect(route, isA<MaterialPageRoute<dynamic>>());
      expect(route!.settings, same(settings));
      return (route as MaterialPageRoute<dynamic>).builder(context);
    }

    expect(
      generatePage(AppRoutes.lotsSummary, 'L-01'),
      isA<LotSummaryScreen>().having((page) => page.lotId, 'lotId', 'L-01'),
    );
    expect(
      generatePage(AppRoutes.visitDetail, 'v-1'),
      isA<VisitDetailScreen>().having((page) => page.visitId, 'visitId', 'v-1'),
    );
    const result = ReportLotResultArgs(planningId: 'p-1', lotName: 'Lote 1');
    expect(
      generatePage(AppRoutes.planningReportResult, result),
      isA<ReportLotResultScreen>()
          .having((page) => page.args, 'args', same(result)),
    );

    for (final name in [
      AppRoutes.lotsSummary,
      AppRoutes.visitDetail,
      AppRoutes.planningReportResult,
    ]) {
      for (final role in [null, UserRole.productor, UserRole.agronomo]) {
        expect(AppRoutes.canAccess(name, role), isFalse,
            reason: '$name: $role');
      }
      expect(AppRoutes.onGenerateRoute(RouteSettings(name: name)), isNull);
    }
  });
}
