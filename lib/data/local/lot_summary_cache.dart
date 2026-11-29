import 'offline_cache.dart';
import 'offline_database.dart';

/// Copia del resumen de lote, con la fecha en que se obtuvo.
class CachedLotSummary {
  const CachedLotSummary(this.datos, this.guardadoEn);

  /// Respuesta tal como llegó del servidor.
  final Map<String, dynamic> datos;
  final DateTime guardadoEn;
}

/// Última copia por usuario, para consultar sin conexión.
class LotSummaryCache {
  LotSummaryCache({OfflineDatabase? database})
      : _cache = OfflineCache(OfflineDatabase.lotSummaries, database);

  final OfflineCache _cache;

  Future<void> save(String dueno, String lotId, Map<String, dynamic> datos) =>
      _cache.save(dueno, lotId, datos);

  Future<CachedLotSummary?> read(String dueno, String lotId) async {
    final entrada = await _cache.read(dueno, lotId);
    return entrada == null ? null : CachedLotSummary(entrada.$1, entrada.$2);
  }
}
