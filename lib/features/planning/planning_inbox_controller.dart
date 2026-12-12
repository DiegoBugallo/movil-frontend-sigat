import 'package:flutter/foundation.dart';

import '../../core/utils/app_log.dart';
import '../../data/app_services.dart';
import '../../data/local/pending_store.dart';
import '../../data/local/planning_detail_cache.dart';
import '../../data/models/planning.dart';
import '../../data/repositories/field_repositories.dart';

/// Resultado guardado en el teléfono, todavía sin confirmar por el servidor.
class _LocalResult {
  const _LocalResult({
    required this.syncId,
    required this.lotId,
    required this.lotName,
    required this.executed,
    this.justification,
  });

  final String syncId;
  final String? lotId;
  final String lotName;
  final bool executed;
  final String? justification;
}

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
  final _pendingResults = <String, Map<String, _LocalResult>>{};
  Object? _inboxRequest;
  int _sessionGeneration = 0;
  bool loading = false;
  bool responding = false;
  bool lastResultQueuedOffline = false;
  String? error;

  String? get _userId => AppServices.session.value?.userId;

  bool hasDetail(String id) => _details.containsKey(id);

  /// Hay resultados de esta planificación guardados en el teléfono sin confirmar.
  bool hasPendingResults(String planningId) =>
      _pendingResults[planningId]?.isNotEmpty ?? false;

  /// El lote tiene un resultado local esperando confirmación del servidor.
  bool hasPendingResult(String planningId, String? syncId) =>
      syncId != null &&
      syncId.isNotEmpty &&
      (_pendingResults[planningId]?.containsKey(syncId) ?? false);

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
      if (!AppServices.isOnline.value) {
        final cached = await _leerDetalleGuardado(id);
        if (_detailRequests[id] != request) return;
        if (cached == null) {
          throw const OfflineException(
              'No hay una copia de esta planificación en el teléfono. '
              'Abre el detalle con conexión antes de informar resultados sin red.');
        }
        await _cargarPendientesDelPlan(id);
        if (_detailRequests[id] != request) return;
        _storeUpdated(cached, fromDetail: true, reconcile: true);
        notifyListeners();
        return;
      }

      final detail = await AppServices.plannings.getDetail(id);
      if (_detailRequests[id] != request) return;
      await _cargarPendientesDelPlan(id);
      if (_detailRequests[id] != request) return;
      _storeUpdated(detail, fromDetail: true, reconcile: true);
      await _guardarDetalle(_details[id] ?? detail);
      notifyListeners();
    } on OfflineException {
      final cached = await _leerDetalleGuardado(id);
      if (cached == null) rethrow;
      if (_detailRequests[id] != request) return;
      await _cargarPendientesDelPlan(id);
      if (_detailRequests[id] != request) return;
      _storeUpdated(cached, fromDetail: true, reconcile: true);
      notifyListeners();
    } catch (_) {
      if (_detailRequests[id] == request) rethrow;
    } finally {
      if (_detailRequests[id] == request) _detailRequests.remove(id);
    }
  }

  Future<Planning?> _leerDetalleGuardado(String id) async {
    final owner = _userId;
    if (owner == null) return null;
    try {
      final entrada = await PlanningDetailCache(database: AppServices.offline)
          .read(owner, id);
      return entrada == null ? null : Planning.fromJson(entrada.datos);
    } catch (error) {
      AppLog.error('PlanningInbox.cache', error);
      return null;
    }
  }

  Future<void> _guardarDetalle(Planning detail) async {
    final owner = _userId;
    if (owner == null) return;
    try {
      await PlanningDetailCache(database: AppServices.offline)
          .save(owner, detail.id, detail.toJson());
    } catch (error) {
      // Es solo un respaldo: no invalida el detalle que ya se mostró.
      AppLog.error('PlanningInbox.cacheSave', error);
    }
  }

  Future<void> _cargarPendientesDelPlan(String planningId) async {
    final owner = _userId;
    if (owner == null) return;
    try {
      final pendientes = <String, _LocalResult>{};
      for (final p in await AppServices.pending.forOwner(owner)) {
        if (p.kind != PendingKind.resultadoLote) continue;
        if ('${p.payload['plan_id']}' != planningId) continue;
        final sync = p.payload['plal_sync_id'];
        if (sync is! String || sync.isEmpty) continue;
        final lote = p.payload['lote_id'];
        pendientes[sync] = _LocalResult(
          syncId: sync,
          lotId: lote == null ? null : '$lote',
          lotName: '${p.payload['lot_name'] ?? ''}',
          executed: p.payload['plal_estado'] == 'ejecutada',
          justification: p.payload['plal_observacion'] as String?,
        );
      }
      if (pendientes.isEmpty) {
        _pendingResults.remove(planningId);
      } else {
        _pendingResults[planningId] = pendientes;
      }
    } catch (error) {
      AppLog.error('PlanningInbox.pending', error);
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
      final lote =
          _buscarLote(byId(planningId), lotId: lotId, lotName: lotName);
      if (lote == null || lote.id == null || lote.id!.isEmpty) {
        return Future.value(_fallarSinCopia(planningId));
      }
      final sync = lote.syncId?.trim();
      if (sync == null || sync.isEmpty) {
        error = 'El servidor todavía no asignó un identificador de '
            'sincronización a este lote. Abre el detalle con conexión y '
            'vuelve a intentarlo.';
        lastResultQueuedOffline = false;
        notifyListeners();
        return Future.value(false);
      }
      return queueLotResult(
        planningId,
        loteId: lote.id!,
        syncId: sync,
        lotName: lote.name,
        executed: executed,
        justification: justification,
      );
    }
    return _respond(() async {
      final updated = await AppServices.plannings.reportLotResult(
        planningId,
        lotName,
        executed: executed,
        justification: justification,
        lotId: lotId,
      );
      // Si había una corrección guardada en el teléfono para este lote, el
      // envío en línea ya la reemplazó: no debe reenviarse al sincronizar.
      final sync = _buscarLote(byId(planningId), lotId: lotId, lotName: lotName)
          ?.syncId
          ?.trim();
      if (sync != null && sync.isNotEmpty) {
        await _descartarResultadoLocal(planningId, sync);
      }
      return updated;
    });
  }

  /// Quita de la cola y de la memoria el resultado local de un lote que ya fue
  /// confirmado por otra vía (por ejemplo, una corrección enviada en línea).
  Future<void> _descartarResultadoLocal(
      String planningId, String syncId) async {
    final pendientes = _pendingResults[planningId];
    if (pendientes != null) {
      pendientes.remove(syncId);
      if (pendientes.isEmpty) _pendingResults.remove(planningId);
    }
    try {
      await AppServices.pending.remove('plal-$syncId');
    } catch (error) {
      AppLog.error('PlanningInbox.pendingRemove', error);
    }
  }

  /// Busca el lote por ID (preferido) y, si no se conoce, por su nombre visible.
  PlanningLot? _buscarLote(
    Planning? plan, {
    String? lotId,
    required String lotName,
  }) {
    if (plan == null) return null;
    if (lotId != null && lotId.isNotEmpty) {
      for (final lote in plan.assignedLots) {
        if (lote.id == lotId) return lote;
      }
    }
    if (lotName.isNotEmpty) {
      for (final lote in plan.assignedLots) {
        if (lote.label == lotName || lote.name == lotName) return lote;
      }
    }
    return null;
  }

  bool _fallarSinCopia(String planningId) {
    error = AppServices.isOnline.value
        ? 'No se reconoce el lote de esta actividad. Intenta de nuevo.'
        : 'No hay una copia actualizada de esta planificación en el teléfono. '
            'Abre el detalle con conexión antes de informar resultados sin red.';
    lastResultQueuedOffline = false;
    AppLog.error(
      'PlanningInbox.sinCopia',
      'No se pudo resolver el lote con sync id para la planificación $planningId.',
    );
    notifyListeners();
    return false;
  }

  /// Guarda el resultado sin conexión, actualiza la planificación en memoria y
  /// encola la operación `planificacion_lote` para enviarla al reconectar.
  ///
  /// [syncId] es el `plal_sync_id` del servidor: sin él la operación no se
  /// puede enviar, así que nunca se inventa en el teléfono.
  Future<bool> queueLotResult(
    String planningId, {
    required String loteId,
    required String syncId,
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
      final local = _LocalResult(
        syncId: syncId,
        lotId: loteId.isEmpty ? null : loteId,
        lotName: lotName ?? '',
        executed: executed,
        justification: justification?.trim(),
      );
      await AppServices.plannings.queueLotResult(
        planningId,
        loteId: loteId,
        syncId: syncId,
        lotName: lotName,
        executed: executed,
        justification: justification,
      );
      (_pendingResults[planningId] ??= {})[syncId] = local;
      final detail = _details[planningId];
      if (detail != null) {
        final updated = _conResultadoLocal(detail, local);
        _storeUpdated(updated, fromDetail: true);
        await _guardarDetalle(updated);
      } else {
        final summary = items.where((p) => p.id == planningId).firstOrNull;
        if (summary != null) {
          _storeUpdated(_conResultadoLocal(summary, local));
        }
      }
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

  /// Superpone un resultado local sobre el estado que conoce el servidor, sin
  /// marcarlo como completado: la planificación solo se completa cuando el
  /// servidor lo confirma.
  Planning _conResultadoLocal(Planning current, _LocalResult local) {
    final nameCounts = <String, int>{};
    for (final name in current.lotNames) {
      nameCounts[name] = (nameCounts[name] ?? 0) + 1;
    }
    final matched = current.assignedLots
        .where((l) =>
            (local.lotId != null &&
                local.lotId!.isNotEmpty &&
                l.id == local.lotId) ||
            (l.syncId != null && l.syncId == local.syncId) ||
            (local.lotName.isNotEmpty &&
                (l.label == local.lotName || l.name == local.lotName)))
        .firstOrNull;
    final key = matched != null
        ? ((nameCounts[matched.name] ?? 0) > 1 && matched.id != null
            ? matched.id!
            : matched.name)
        : (local.lotName.isNotEmpty
            ? local.lotName
            : (local.lotId ?? local.syncId));
    if (key.isEmpty) return current;

    final nextResults = Map<String, LotResult>.from(current.lotResults)
      ..[key] = local.executed ? LotResult.ejecutada : LotResult.noEjecutada;
    final nextJustifications =
        Map<String, String>.from(current.lotJustifications);
    final motivo = local.justification?.trim();
    if (motivo != null && motivo.isNotEmpty) {
      nextJustifications[key] = motivo;
    } else {
      nextJustifications.remove(key);
    }
    final nextSyncIds = Map<String, String>.from(current.lotSyncIds)
      ..[key] = local.syncId;
    return current.copyWith(
      lotResults: nextResults,
      lotJustifications: nextJustifications,
      lotSyncIds: nextSyncIds,
    );
  }

  void _storeUpdated(
    Planning updated, {
    bool fromDetail = false,
    bool reconcile = false,
  }) {
    var next = updated;
    if (reconcile) {
      final pendientes = _pendingResults[updated.id];
      if (pendientes != null) {
        for (final local in pendientes.values) {
          next = _conResultadoLocal(next, local);
        }
      }
    }
    if (fromDetail || _details.containsKey(next.id)) {
      _details[next.id] = next;
    }
    final i = items.indexWhere((p) => p.id == next.id);
    if (i >= 0) items[i] = next;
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
      _storeUpdated(updated, reconcile: true);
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
    _pendingResults.clear();
    loading = false;
    responding = false;
    lastResultQueuedOffline = false;
    error = null;
    notifyListeners();
  }
}
