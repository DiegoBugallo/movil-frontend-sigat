import 'dart:math' as math;

import 'package:maplibre_gl/maplibre_gl.dart';

import '../../data/models/mapa_predio.dart';
import '../../data/models/trap.dart';

/// Combina las trampas del paquete de campo con `VisitController.activeTraps`
/// e inyecta el estado de visita (`pendiente`, `registrada`, `justificada`) en
/// `properties['visit_state']` para colorear cada marcador en MapLibre.
ColeccionGeo enriquecerTrampasGeoJson(
  ColeccionGeo base,
  List<Trap> activeTraps,
  Map<String, TrapVisitState> trapStates,
) {
  final byId = <String, Trap>{for (final trap in activeTraps) trap.id: trap};
  final seen = <String>{};
  final features = <FeatureGeo>[];
  for (final feature in base.features) {
    final id = (feature.properties['tram_id'] ?? feature.id)?.toString();
    final state = id == null
        ? null
        : (trapStates[id] ??
            (byId.containsKey(id) ? TrapVisitState.pendiente : null));
    if (id != null) seen.add(id);
    if (state == null) {
      features.add(feature);
    } else {
      features.add(FeatureGeo(
        id: feature.id,
        properties: {
          ...feature.properties,
          'visit_state': state.name,
        },
        geometry: feature.geometry,
      ));
    }
  }
  for (final trap in activeTraps) {
    if (seen.contains(trap.id)) continue;
    final point = puntoGeoJson([trap.lng, trap.lat]);
    if (point == null) continue;
    final state = trapStates[trap.id] ?? TrapVisitState.pendiente;
    features.add(FeatureGeo(
      id: trap.id,
      properties: {
        'tram_id': trap.id,
        'tram_codigo': trap.icaCode,
        'lote_id': trap.lotId,
        'tipo': trap.type,
        'visit_state': state.name,
      },
      geometry: {
        'type': 'Point',
        'coordinates': [point.longitude, point.latitude],
      },
    ));
  }
  return ColeccionGeo(features);
}

LatLng? puntoGeoJson(Object? coordinates) {
  if (coordinates is! List || coordinates.length < 2) return null;
  final lng = coordinates[0];
  final lat = coordinates[1];
  if (lng is! num ||
      lat is! num ||
      !lng.isFinite ||
      !lat.isFinite ||
      lng.abs() > 180 ||
      lat.abs() > 90) {
    return null;
  }
  return LatLng(lat.toDouble(), lng.toDouble());
}

/// Cuando se abre la ficha sin tocar el mapa, el destino es su límite exterior.
LatLng? puntoDelLimite(Map<String, dynamic>? geometry) {
  final coordinates = geometry?['coordinates'];
  if (coordinates is! List) return null;
  final polygons = switch (geometry?['type']) {
    'Polygon' => [coordinates],
    'MultiPolygon' => coordinates,
    _ => const [],
  };
  for (final polygon in polygons) {
    if (polygon is! List || polygon.isEmpty || polygon.first is! List) continue;
    for (final vertex in polygon.first as List) {
      final point = puntoGeoJson(vertex);
      if (point != null) return point;
    }
  }
  return null;
}

int distanciaRectaMetros(LatLng desde, LatLng hasta) {
  const earthRadius = 6371008.8;
  const radians = math.pi / 180;
  final lat1 = desde.latitude * radians;
  final lat2 = hasta.latitude * radians;
  final sinLat = math.sin((lat2 - lat1) / 2);
  final sinLon = math.sin((hasta.longitude - desde.longitude) * radians / 2);
  final a = sinLat * sinLat + math.cos(lat1) * math.cos(lat2) * sinLon * sinLon;
  return (2 * earthRadius * math.asin(math.sqrt(a.clamp(0.0, 1.0)))).round();
}

Map<String, dynamic> guiaGeoJson(LatLng? ubicacion, LatLng? destino) {
  List<double> coordinates(LatLng point) => [point.longitude, point.latitude];

  Map<String, dynamic> feature(String kind, String type, Object coordinates) =>
      {
        'type': 'Feature',
        'properties': {'tipo': kind},
        'geometry': {'type': type, 'coordinates': coordinates},
      };

  return {
    'type': 'FeatureCollection',
    'features': [
      if (ubicacion != null && destino != null)
        feature('recorrido', 'LineString', [
          coordinates(ubicacion),
          coordinates(destino),
        ]),
      if (destino != null) feature('destino', 'Point', coordinates(destino)),
      if (ubicacion != null)
        feature('ubicacion', 'Point', coordinates(ubicacion)),
    ],
  };
}
