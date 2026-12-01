import 'dart:convert';

import 'offline_database.dart';
import 'record_owner.dart';

/// Conserva el formato de las dos cachés heredadas, con actualizaciones atómicas.
class OfflineCache {
  OfflineCache(this._clave, OfflineDatabase? database)
      : _db = database ?? OfflineDatabase.shared;

  final String _clave;
  final OfflineDatabase _db;

  Future<void> save(String owner, String id, Map<String, dynamic> datos) async {
    if (!RecordOwner.esValido(owner)) return;
    try {
      await _db.update(_clave, (texto) {
        final todos = _decode(texto);
        todos['$owner|$id'] = {
          'guardado_en': DateTime.now().toIso8601String(),
          'datos': datos,
        };
        return jsonEncode(todos);
      });
    } catch (_) {
      // La consulta en línea ya funcionó; un fallo del respaldo no la invalida.
    }
  }

  Future<(Map<String, dynamic>, DateTime)?> read(
      String owner, String id) async {
    if (!RecordOwner.esValido(owner)) return null;
    final entrada = _decode(await _db.read(_clave))['$owner|$id'];
    if (entrada is! Map) return null;
    final fecha = DateTime.tryParse('${entrada['guardado_en']}');
    final datos = entrada['datos'];
    if (fecha == null || datos is! Map) return null;
    return (Map<String, dynamic>.from(datos), fecha.toLocal());
  }

  static Map<String, dynamic> _decode(String? texto) {
    if (texto == null || texto.isEmpty) return {};
    try {
      return Map<String, dynamic>.from(jsonDecode(texto) as Map);
    } catch (_) {
      return {};
    }
  }
}
