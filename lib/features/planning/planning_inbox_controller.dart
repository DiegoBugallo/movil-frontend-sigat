import 'package:flutter/foundation.dart';

import '../../core/utils/app_log.dart';
import '../../core/utils/canonical_json.dart';
import '../../data/app_services.dart';
import '../../data/models/planning.dart';
import '../../data/repositories/field_repositories.dart';

/// Planificaciones que RECIBE el usuario autenticado (técnico o productor).
///
/// La bandeja trae resúmenes. Conservamos aparte el detalle con resultados para
/// que una nueva carga de la bandeja no reemplace los resultados por lote.
class PlanningInboxController extends ChangeNotifier {
  PlanningInboxController._() {
    AppServices.session.addListener(reset);
  }
  static final instance = PlanningInboxController._();

  List<Planning> items = [];
  final _details = <String, Planning>{};
  final _detailRequests = <String, Object>{};
  Object? _inboxRequest;
  int _sessionGeneration = 0;
  bool loading = false;
  bool responding = false;
  bool lastResultQueuedOffline = false;
  String? error;

  String? get _userId => AppServices.session.value?.userId;

  bool hasDetail(String id) => _details.containsKey(id);

  int get pendingCount =>
      items.where((p) => p.status == PlanningStatus.pendiente).length;

  Planning? byId(String id) {
    final detail = _details[id];
    if (detail != null) return detail;
    for (final p in items) {
      if (p.id == id) return p;
    }
    return null;
  }

  List<Planning> filtered(PlanningStatus? status) =>
      status == null ? items : items.where((p) => p.status == status).toList();

  Future<void> load() async {
    final id = _userId;
    if (id == null) return;
    final request = _inboxRequest = Object();
    loading = true;
    error = null;
    notifyListeners();
    try {
      if (_inboxRequest != request) return;
      final received = await AppServices.plannings.getReceived(id);
      if (_inboxRequest == request) items = received;
    } catch (e) {
      if (_inboxRequest != request) return;
      error = e is DataException
          ? e.message
          : 'No se pudieron cargar tus planificaciones.';
      AppLog.error('PlanningInbox.load', e);
    } finally {
      if (_inboxRequest == request) {
        _inboxRequest = null;
        loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadDetail(String id) async {
    if (_userId == null) throw const DataException('No hay una sesión activa.');
    final request = _detailRequests[id] = Object();
    try {
      final detail = await AppServices.plannings.getDetail(id);
      if (_detailRequests[id] != request) return;
      _storeUpdated(detail, fromDetail: true);
      notifyListeners();
    } catch (_) {
      if (_detailRequests[id] == request) rethrow;
    } finally {
      if (_detailRequests[id] == request) _detailRequests.remove(id);
    }
  }

  Future<bool> accept(String id) =>
      _respond(() => AppServices.plannings.accept(id));

  Future<bool> reject(String id, String reason) =>
      _respond(() => AppServices.plannings.reject(id, reason));

  Future<bool> reportLotResult(
    String planningId,
    String lotName, {
    required bool executed,
    String? justification,
    String? lotId,
  }) {
    lastResultQueuedOffline = false;
    if (!AppServices.isOnline.value) {
      final plan = byId(planningId);
      final lote = plan?.assignedLots
          .where((l) => lotId != null
              ? l.id == lotId
              : (l.label == lotName || l.name == lotName))
          .firstOrNull;
      final effectiveLoteId = lote?.id ?? lotId ?? '';
      final effectiveSyncId = (lote?.syncId != null && lote!.syncId!.isNotEmpty)
          ? lote.syncId!
          : CanonicalJson.generarUuidV4();
      return queueLotResult(
        planningId,
        loteId: effectiveLoteId,
        syncId: effectiveSyncId,
        lotName: lote?.name ?? lotName,
        executed: executed,
        justification: justification,
      );
    }
    return _respond(
      () => AppServices.plannings.reportLotResult(
        planningId,
        lotName,
        executed: executed,
        justification: justification,
        lotId: lotId,
      ),
    );
  }

  /// Guarda el resultado sin conexión, actualiza la planificación en memoria y
  /// encola la operación `planificacion_lote` para enviarla al reconectar.
  Future<bool> queueLotResult(
    String planningId, {
    required String loteId,
    String? syncId,
    String? lotName,
    required bool executed,
    String? justification,
  }) async {
    if (responding) return false;
    responding = true;
    lastResultQueuedOffline = false;
    error = null;
    notifyListeners();
    try {
      final effectiveSyncId = (syncId != null && syncId.isNotEmpty)
          ? syncId
          : CanonicalJson.generarUuidV4();
      await AppServices.plannings.queueLotResult(
        planningId,
        loteId: loteId,
        syncId: effectiveSyncId,
        lotName: lotName,
        executed: executed,
        justification: justification,
      );
      _applyLocalLotResult(
        planningId,
        lotName: lotName ?? '',
        lotId: loteId.isEmpty ? null : loteId,
        syncId: effectiveSyncId,
        executed: executed,
        justification: justification,
      );
      lastResultQueuedOffline = true;
      return true;
    } catch (e) {
      error = e is DataException
          ? e.message
          : 'No se pudo guardar el resultado. Intenta de nuevo.';
      AppLog.error('PlanningInbox.queue', e);
      return false;
    } finally {
      responding = false;
      notifyListeners();
    }
  }

  void _applyLocalLotResult(
    String planningId, {
    required String lotName,
    String? lotId,
    String? syncId,
    required bool executed,
    String? justification,
  }) {
    final current = byId(planningId);
    if (current == null) return;
    final nameCounts = <String, int>{};
    for (final name in current.lotNames) {
      nameCounts[name] = (nameCounts[name] ?? 0) + 1;
    }
    final matched = current.assignedLots
        .where((l) =>
            (lotId != null && l.id == lotId) ||
            (lotName.isNotEmpty && (l.label == lotName || l.name == lotName)))
        .firstOrNull;
    final key = matched != null
        ? ((nameCounts[matched.name] ?? 0) > 1 && matched.id != null
            ? matched.id!
            : matched.name)
        : (lotName.isNotEmpty ? lotName : (lotId ?? ''));
    if (key.isEmpty) return;

    final nextResults = Map<String, LotResult>.from(current.lotResults)
      ..[key] = executed ? LotResult.ejecutada : LotResult.noEjecutada;
    final nextJustifications =
        Map<String, String>.from(current.lotJustifications);
    final motivo = justification?.trim();
    if (motivo != null && motivo.isNotEmpty) {
      nextJustifications[key] = motivo;
    } else {
      nextJustifications.remove(key);
    }
    final nextSyncIds = Map<String, String>.from(current.lotSyncIds);
    if (syncId != null && syncId.isNotEmpty) {
      nextSyncIds[key] = syncId;
    }
    var updated = current.copyWith(
      lotResults: nextResults,
      lotJustifications: nextJustifications,
      lotSyncIds: nextSyncIds,
    );
    if (updated.allLotsResolved) {
      updated = updated.copyWith(status: PlanningStatus.completada);
    }
    _storeUpdated(updated);
  }

  void _storeUpdated(Planning updated, {bool fromDetail = false}) {
    if (fromDetail || _details.containsKey(updated.id)) {
      _details[updated.id] = updated;
    }
    final i = items.indexWhere((p) => p.id == updated.id);
    if (i >= 0) items[i] = updated;
  }

  Future<bool> _respond(Future<Planning> Function() action) async {
    if (responding || _userId == null) return false;
    final generation = _sessionGeneration;
    responding = true;
    error = null;
    notifyListeners();
    try {
      if (generation != _sessionGeneration) return false;
      final updated = await action();
      if (generation != _sessionGeneration) return false;
      // La respuesta de escritura es más reciente que cualquier GET en vuelo.
      _detailRequests.remove(updated.id);
      _storeUpdated(updated);
      return true;
    } catch (e) {
      if (generation != _sessionGeneration) return false;
      error = 'No se pudo registrar tu respuesta. Intenta de nuevo.';
      AppLog.error('PlanningInbox.respond', e);
      return false;
    } finally {
      if (generation == _sessionGeneration) {
        responding = false;
        notifyListeners();
      }
    }
  }

  void reset() {
    _sessionGeneration++;
    _inboxRequest = null;
    _detailRequests.clear();
    items = [];
    _details.clear();
    loading = false;
    responding = false;
    lastResultQueuedOffline = false;
    error = null;
    notifyListeners();
  }
}
