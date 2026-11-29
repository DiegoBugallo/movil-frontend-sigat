import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'app_services.dart';
import 'models/reading.dart';

/// Catálogo de especies (`GET /catalogos/especie_mosca`) con respaldo offline.
class SpeciesCatalogService {
  SpeciesCatalogService._();
  static final instance = SpeciesCatalogService._();

  static const _cacheKey = 'sigat.catalogo.especie_mosca.v1';

  Future<List<FlySpecies>> loadSpecies() async {
    if (AppServices.isOnline.value) {
      try {
        final raw = await _fetchFromApi();
        if (raw.isNotEmpty) {
          await _saveCache(raw);
          return raw;
        }
      } catch (_) {
        // Si falla la red o el servidor, cae al caché o valores oficiales.
      }
    }
    return await _loadCache() ?? FlySpecies.defaults;
  }

  Future<List<FlySpecies>> _fetchFromApi() async {
    try {
      final rows = await AppServices.api.getList('/catalogos/especie_mosca');
      return _parseRows(rows);
    } catch (_) {
      final map = await AppServices.api.get('/catalogos/especie_mosca');
      final items = map?['items'] as List? ?? const [];
      return _parseRows(items);
    }
  }

  List<FlySpecies> _parseRows(List<dynamic> rows) => [
        for (final r in rows)
          if (r is Map && (r['activo'] as bool? ?? true))
            FlySpecies.fromApi(Map<String, dynamic>.from(r)),
      ];

  Future<void> _saveCache(List<FlySpecies> items) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          _cacheKey, jsonEncode([for (final s in items) s.toJson()]));
    } catch (_) {}
  }

  Future<List<FlySpecies>?> _loadCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cacheKey);
      if (raw == null || raw.isEmpty) return null;
      final list = jsonDecode(raw) as List;
      final parsed = _parseRows(list);
      return parsed.isEmpty ? null : parsed;
    } catch (_) {
      return null;
    }
  }
}
