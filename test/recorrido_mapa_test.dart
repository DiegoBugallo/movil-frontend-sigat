import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:vigilancia_durazno/data/models/mapa_predio.dart';
import 'package:vigilancia_durazno/data/models/trap.dart';
import 'package:vigilancia_durazno/features/map/offline_predio_map.dart';
import 'package:vigilancia_durazno/features/map/recorrido_mapa.dart';
import 'package:vigilancia_durazno/shared/widgets/map_overlays.dart';

void main() {
  test('interpreta GeoJSON como longitud y latitud y valida sus límites', () {
    expect(puntoGeoJson([-72.64, 7.36]), const LatLng(7.36, -72.64));
    expect(puntoGeoJson([181, 7.36]), isNull);
    expect(puntoGeoJson([double.nan, 7.36]), isNull);
  });

  test('usa el límite exterior del lote cuando no hay punto pulsado', () {
    expect(
        puntoDelLimite({
          'type': 'MultiPolygon',
          'coordinates': [
            [
              [
                [-72.64, 7.36],
                [-72.64, 7.361],
              ],
            ],
          ],
        }),
        const LatLng(7.36, -72.64));
  });

  test('calcula la distancia en metros y la reduce al acercarse', () {
    const destino = LatLng(7.36, -72.64);
    expect(distanciaRectaMetros(destino, destino), 0);
    expect(distanciaRectaMetros(const LatLng(7.361, -72.64), destino), 111);
    expect(distanciaRectaMetros(const LatLng(7.3605, -72.64), destino), 56);
  });

  test('la guía mueve el origen y conserva el destino con cada posición', () {
    const destino = LatLng(7.36, -72.64);
    final esperando = guiaGeoJson(null, destino)['features'] as List;
    expect(esperando, hasLength(1));
    final nueva =
        guiaGeoJson(const LatLng(7.361, -72.63), destino)['features'] as List;
    expect(nueva.first['geometry']['coordinates'], [
      [-72.63, 7.361],
      [-72.64, 7.36],
    ]);
    expect(guiaGeoJson(const LatLng(7.361, -72.63), null)['features'],
        hasLength(1));
  });

  testWidgets(
      'el recorrido tiene icono, ancho completo y separación de la acción principal',
      (tester) async {
    var started = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 350,
            child: TrapMapSheet(
              trap: const Trap(
                id: '1',
                icaCode: 'ICA-001',
                label: 'ICA-001',
                lotId: '1',
                type: 'Jackson',
                lat: 7.36,
                lng: -72.64,
              ),
              lotName: 'Lote A',
              onViewTrap: () {},
              onRoute: () => started = true,
            ),
          ),
        ),
      ),
    ));
    final main = find.widgetWithText(FilledButton, 'Ver trampa');
    final route = find.widgetWithText(OutlinedButton, 'Realizar recorrido');
    expect(
        find.descendant(
            of: route, matching: find.byIcon(Icons.directions_walk)),
        findsOneWidget);
    expect(tester.getSize(route).width, tester.getSize(main).width);
    expect(tester.getTopLeft(route).dy - tester.getBottomLeft(main).dy,
        greaterThanOrEqualTo(12));
    await tester.tap(route);
    expect(started, isTrue);
  });

  test('enriquece las trampas del mapa con el estado de la visita activa', () {
    const base = ColeccionGeo([
      FeatureGeo(
        id: '1',
        properties: {'tram_id': '1', 'tram_codigo': 'ICA-001', 'lote_id': '10'},
        geometry: {
          'type': 'Point',
          'coordinates': [-72.64, 7.36],
        },
      ),
      FeatureGeo(
        id: '2',
        properties: {'tram_id': '2', 'tram_codigo': 'ICA-002', 'lote_id': '10'},
        geometry: {
          'type': 'Point',
          'coordinates': [-72.641, 7.361],
        },
      ),
      FeatureGeo(
        id: '99',
        properties: {
          'tram_id': '99',
          'tram_codigo': 'ICA-099',
          'lote_id': '20'
        },
        geometry: {
          'type': 'Point',
          'coordinates': [-72.65, 7.37],
        },
      ),
    ]);
    const active = [
      Trap(
        id: '1',
        icaCode: 'ICA-001',
        label: 'ICA-001',
        lotId: '10',
        type: 'Jackson',
        lat: 7.36,
        lng: -72.64,
      ),
      Trap(
        id: '2',
        icaCode: 'ICA-002',
        label: 'ICA-002',
        lotId: '10',
        type: 'McPhail',
        lat: 7.361,
        lng: -72.641,
      ),
      Trap(
        id: '3',
        icaCode: 'ICA-003',
        label: 'ICA-003',
        lotId: '10',
        type: 'Jackson',
        lat: 7.362,
        lng: -72.642,
      ),
    ];

    final enriched = enriquecerTrampasGeoJson(base, active, const {
      '1': TrapVisitState.registrada,
      '2': TrapVisitState.justificada,
      '3': TrapVisitState.pendiente,
    });

    expect(enriched.features, hasLength(4));
    expect(enriched.features[0].properties['visit_state'], 'registrada');
    expect(enriched.features[1].properties['visit_state'], 'justificada');
    expect(enriched.features[2].properties.containsKey('visit_state'), isFalse);
    expect(enriched.features[3].properties['tram_id'], '3');
    expect(enriched.features[3].properties['visit_state'], 'pendiente');
    expect(enriched.features[3].geometry?['coordinates'], [-72.642, 7.362]);
  });

  testWidgets(
      'muestra fallback defensivo sin lanzar excepción fuera de móvil/web',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      const mapa = MapaPredio(
        predio: FeatureGeo(id: '1', properties: {}, geometry: null),
        lotes: ColeccionGeo([]),
        celdas: ColeccionGeo([]),
        trampas: ColeccionGeo([
          FeatureGeo(
            id: '1',
            properties: {'tram_id': '1'},
            geometry: {
              'type': 'Point',
              'coordinates': [-72.64, 7.36],
            },
          ),
        ]),
      );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: OfflinePredioMap(
            mapa: mapa,
            selection: null,
            onFeatureTap: (_, __, ___, ____) {},
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.text('Mapa no disponible'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
