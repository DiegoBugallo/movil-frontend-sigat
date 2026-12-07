import '../models/lot.dart';
import '../models/mapa_predio.dart';
import '../models/reading.dart';
import '../models/sync_models.dart';
import '../models/trap.dart';
import '../models/visit.dart';

/// Contratos del trabajo de campo. La UI solo conoce estas interfaces; las
/// implementaciones contra el backend están en `api_repositories.dart` y se
/// registran en `lib/data/app_services.dart`.

/// Error controlado con mensaje para mostrar al usuario.
class DataException implements Exception {
  const DataException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// La ruta existe en el contrato del backend pero todavía no está programada (501).
/// La pantalla lo dice tal cual; nunca muestra datos inventados en su lugar.
class NotAvailableYet extends DataException {
  const NotAvailableYet(super.message);
}

/// No hay conexión con el servidor (o no respondió a tiempo).
class OfflineException extends DataException {
  const OfflineException(super.message);
}

abstract class LotsRepository {
  Future<List<Lot>> getAssignedLots(String userId);
  Future<Lot> getLot(String lotId);
  Future<List<Trap>> getTraps(String lotId);
  Future<void> updateLotStatus(String lotId, LotStatus status);
}

abstract class TrapsRepository {
  /// Busca por código ICA (QR o digitado). Devuelve null si no existe en el catálogo.
  Future<TrapLookup?> findByCode(String code, {String? activeLotId});
}

abstract class ReadingsRepository {
  /// Guarda la lectura en local (pendiente de sincronizar).
  Future<void> saveReading(Reading reading);

  /// Marca una trampa como no registrada con su motivo.
  Future<void> justifyTrap(
      {required String trapId,
      required String lotId,
      required String reason,
      String? visitId});

  Future<List<Reading>> readingsForLot(String lotId);

  Future<void> saveFieldVisit({
    required String visiId,
    required String predioId,
    required String lotId,
    required DateTime startedAt,
    required String label,
  });
}

enum EstadoMapaLocal { sinDescargar, disponible, desactualizado }

abstract class MapRepository {
  /// Comprueba la versión local contra los metadatos vigentes cuando hay red.
  Future<EstadoMapaLocal> estadoMapa(String predioId);

  /// ¿El paquete de campo del predio está disponible en el dispositivo?
  Future<bool> isMapDownloaded(String predioId);

  /// Descarga el mapa (requiere conexión). `onProgress` de 0 a 1.
  Future<void> downloadMap(String predioId,
      {void Function(double progress)? onProgress});

  /// GeoJSON del predio guardado en el teléfono (sin red). null = paquete no descargado.
  Future<MapaPredio?> getMapaLocal(String predioId);
}

abstract class SyncRepository {
  Future<List<SyncItem>> getPending();

  Future<DateTime?> lastSync();

  Future<SyncPushSummary> push();

  Future<List<ServerOperation>> inbox();
}

abstract class HistoryRepository {
  Future<List<VisitRecord>> getVisits();
  Future<void> saveVisit(VisitRecord visit);

  /// Detalle de una visita: del servidor, de la cola local o la copia guardada sin red.
  Future<VisitRecord> getVisit(String id);
}
