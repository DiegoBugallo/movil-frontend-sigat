import 'offline_cache.dart';
import 'offline_database.dart';

/// Copia del detalle de visita, con la fecha en que se obtuvo.
class CachedVisit {
  const CachedVisit(this.datos, this.guardadoEn);

  /// Respuesta tal como llegó del servidor.
  final Map<String, dynamic> datos;
  final DateTime guardadoEn;
}

/// Última copia por usuario, para consultar sin conexión.
class VisitDetailCache {
  VisitDetailCache({OfflineDatabase? database})
      : _cache = OfflineCache(OfflineDatabase.visitDetails, database);

  final OfflineCache _cache;

  Future<void> save(String dueno, String visitId, Map<String, dynamic> datos) =>
      _cache.save(dueno, visitId, datos);

  Future<CachedVisit?> read(String dueno, String visitId) async {
    final entrada = await _cache.read(dueno, visitId);
    return entrada == null ? null : CachedVisit(entrada.$1, entrada.$2);
  }
}
