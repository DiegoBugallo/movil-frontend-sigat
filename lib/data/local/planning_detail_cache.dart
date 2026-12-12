import 'offline_cache.dart';
import 'offline_database.dart';

/// Copia del detalle de una planificación, con la fecha en que se obtuvo.
class CachedPlanningDetail {
  const CachedPlanningDetail(this.datos, this.guardadoEn);

  /// Detalle serializado, tal como lo guardó la app.
  final Map<String, dynamic> datos;
  final DateTime guardadoEn;
}

/// Última copia del detalle por usuario y planificación, para poder informar
/// resultados por lote después de reiniciar la app sin conexión.
class PlanningDetailCache {
  PlanningDetailCache({OfflineDatabase? database})
      : _cache = OfflineCache(OfflineDatabase.planningDetails, database);

  final OfflineCache _cache;

  Future<void> save(
          String owner, String planningId, Map<String, dynamic> datos) =>
      _cache.save(owner, planningId, datos);

  Future<CachedPlanningDetail?> read(String owner, String planningId) async {
    final entrada = await _cache.read(owner, planningId);
    return entrada == null
        ? null
        : CachedPlanningDetail(entrada.$1, entrada.$2);
  }
}
