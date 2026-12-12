import 'package:flutter/material.dart';

import '../../app/routes.dart';
import '../../core/widgets/widgets.dart';
import '../../data/app_services.dart';
import '../../data/models/planning.dart';
import '../../data/models/user_session.dart';
import '../../data/pdf_service.dart';
import '../../shared/shared.dart';
import 'planning_inbox_controller.dart';
import 'report_lot_result_screen.dart';

/// Detalle de una planificación recibida. El PRODUCTOR la acepta o rechaza; la actividad del
/// TÉCNICO ya viene autorizada (regla de la BD) y permite informar su avance por lote.
class PlanningDetailScreen extends StatefulWidget {
  const PlanningDetailScreen({super.key, required this.planningId});
  final String planningId;

  @override
  State<PlanningDetailScreen> createState() => _PlanningDetailScreenState();
}

class _PlanningDetailScreenState extends State<PlanningDetailScreen> {
  bool _downloading = false;
  final _ctrl = PlanningInboxController.instance;
  Future<void>? _detailRequest;

  bool get _esTecnico => AppServices.session.value?.role == UserRole.tecnico;

  @override
  void initState() {
    super.initState();
    _requestDetail();
  }

  @override
  void didUpdateWidget(covariant PlanningDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.planningId != widget.planningId) _requestDetail();
  }

  void _requestDetail() {
    if (!_esTecnico) {
      _detailRequest = null;
      return;
    }
    if (!AppServices.isOnline.value && _ctrl.hasDetail(widget.planningId)) {
      _detailRequest = null;
      return;
    }
    _detailRequest = _ctrl.loadDetail(widget.planningId);
  }

  Widget _detailBody({required WidgetBuilder builder}) {
    return FutureBuilder<void>(
      future: _detailRequest,
      builder: (context, snapshot) {
        // El resumen de bandeja no trae los resultados por lote.
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return EmptyState(
            icon: Icons.error_outline,
            title: 'No se pudo cargar el detalle',
            message: 'Intenta de nuevo para consultar los resultados por lote.',
            action: SecondaryButton(
              label: 'Reintentar',
              onPressed: () => setState(_requestDetail),
            ),
          );
        }
        return ListenableBuilder(
          listenable: _ctrl,
          builder: (context, _) => builder(context),
        );
      },
    );
  }

  Future<void> _download(Planning p) async {
    if (_downloading) return;
    _downloading = true;
    try {
      await PdfService.instance.downloadInstructions(p);
    } catch (_) {
      if (mounted) {
        AppMessenger.error('No se pudo preparar el documento',
            message: 'Intenta de nuevo.');
      }
    } finally {
      _downloading = false;
    }
  }

  Future<void> _accept(Planning p) async {
    final ok = await showAppConfirmDialog(
      context,
      title: 'Aceptar planificación',
      message:
          '¿Confirmas que aceptas "${p.activity}" para el ${Fmt.date(p.startDate)}?',
      confirmLabel: 'Aceptar',
    );
    if (!ok || !mounted) return;
    final hecho = await _ctrl.accept(p.id);
    if (!mounted) return;
    if (hecho) {
      AppMessenger.success('Planificación aceptada',
          message: 'Ya aparece como aceptada en tu lista.');
    } else {
      AppMessenger.error('No se pudo aceptar', message: _ctrl.error);
    }
  }

  void _openReport(Planning p, PlanningLot lot) {
    if (lot.id == null) return;
    Navigator.of(context).pushNamed(
      AppRoutes.planningReportResult,
      arguments: ReportLotResultArgs(
        planningId: p.id,
        lotName: lot.label,
        lotId: lot.id,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.surface,
      appBar: const SimpleAppBar(title: 'Detalles de asignación'),
      body: _detailBody(
        builder: (context) {
          final p = _ctrl.byId(widget.planningId);
          if (p == null) {
            return EmptyState(
              icon: Icons.help_outline,
              title: 'Planificación no encontrada',
              message: 'Es posible que ya no esté disponible.',
              action: SecondaryButton(
                  label: 'Volver',
                  onPressed: () => Navigator.of(context).pop()),
            );
          }

          return ResponsiveBody(
            child: ListView(
              padding: const EdgeInsets.all(AppSpacing.screenH),
              children: [
                // --- Actividad + estado ---
                AppCard(
                  tone: AppCardTone.highlighted,
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: const BoxDecoration(
                            color: AppColors.primaryDark,
                            shape: BoxShape.circle),
                        child: const Icon(Icons.eco_outlined,
                            color: Colors.white, size: 20),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(p.activity, style: AppText.h3),
                            const SizedBox(height: 4),
                            PlanningStatusBadge(p.status),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),

                // --- Datos ---
                InfoTableCard(rows: [
                  InfoRowData('Fecha', value: Fmt.date(p.startDate)),
                  if (p.endDate != null)
                    InfoRowData('Finaliza', value: Fmt.date(p.endDate!)),
                  if (p.durationDays != null)
                    InfoRowData('Duración', value: '${p.durationDays} días'),
                  if (p.scheduleFrom != null)
                    InfoRowData('Horario',
                        value: '${p.scheduleFrom} – ${p.scheduleTo ?? ''}'),
                  if (p.lotNames.isNotEmpty)
                    InfoRowData('Lotes', value: p.lotNames.join(', ')),
                  InfoRowData('Enviada por', value: p.createdByName),
                  if (p.respondedAt != null)
                    InfoRowData('Respondida', value: Fmt.date(p.respondedAt!)),
                ]),

                // --- Motivo del rechazo, si aplica ---
                if (p.status == PlanningStatus.rechazada &&
                    p.rejectionReason != null) ...[
                  const SizedBox(height: AppSpacing.lg),
                  AlertBanner(
                    title: 'Rechazaste esta planificación',
                    message: p.rejectionReason,
                  ),
                ],

                // --- Resultados locales pendientes de confirmar ---
                if (_esTecnico && _ctrl.hasPendingResults(p.id)) ...[
                  const SizedBox(height: AppSpacing.lg),
                  const AlertBanner(
                    type: AlertType.warning,
                    title: 'Resultados pendientes de enviar',
                    message:
                        'Están guardados en este teléfono. La actividad se completará cuando el servidor los confirme.',
                  ),
                ],

                // Cada tarjeta reúne el estado, la justificación y la acción del lote.
                if (p.target == PlanningTarget.tecnico &&
                    p.lotNames.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.lg),
                  const SectionTitle('Resultado por lote'),
                  const SizedBox(height: AppSpacing.sm),
                  for (final lot in p.assignedLots) ...[
                    AppCard(
                      padding: const EdgeInsets.all(AppSpacing.md),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                  child: Text(lot.label, style: AppText.h3)),
                              Text(
                                _ctrl.hasPendingResult(p.id, lot.syncId)
                                    ? 'Pendiente de enviar'
                                    : lot.result.label,
                                style: AppText.caption.copyWith(
                                  color:
                                      _ctrl.hasPendingResult(p.id, lot.syncId)
                                          ? AppColors.warningStrong
                                          : null,
                                ),
                              ),
                            ],
                          ),
                          if (lot.justification?.isNotEmpty == true) ...[
                            const SizedBox(height: 6),
                            Text(lot.justification!, style: AppText.bodySm),
                          ],
                          if (_esTecnico &&
                              lot.id != null &&
                              _ctrl.hasPendingResult(p.id, lot.syncId)) ...[
                            const SizedBox(height: AppSpacing.md),
                            SecondaryButton(
                              label: 'Corregir resultado',
                              onPressed: () => _openReport(p, lot),
                            ),
                          ] else if (_esTecnico &&
                              p.status == PlanningStatus.pendiente &&
                              lot.result == LotResult.pendiente &&
                              lot.id != null) ...[
                            const SizedBox(height: AppSpacing.md),
                            SecondaryButton(
                              label: 'Informar resultado',
                              onPressed: () => _openReport(p, lot),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                  ],
                ],

                // --- Documento ---
                const SizedBox(height: AppSpacing.lg),
                const SectionTitle('Documento de instrucciones'),
                const SizedBox(height: AppSpacing.sm),
                DocumentCard(
                  doc: p.doc,
                  onTap: p.doc == null
                      ? null
                      : () => Navigator.of(context)
                          .pushNamed(AppRoutes.documentViewer, arguments: p),
                  onDownload: p.doc == null ||
                          !PdfService.instance.canDownloadInstructions(p)
                      ? null
                      : () => _download(p),
                ),

                // --- Observaciones ---
                const SizedBox(height: AppSpacing.lg),
                const SectionTitle('Observaciones del agrónomo'),
                const SizedBox(height: AppSpacing.sm),
                AppCard(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: Text(
                    p.observations?.isNotEmpty == true
                        ? p.observations!
                        : 'Sin observaciones registradas.',
                    style: p.observations?.isNotEmpty == true
                        ? AppText.bodySm
                        : AppText.bodySm.copyWith(color: AppColors.textHint),
                  ),
                ),

                if (p.target == PlanningTarget.tecnico) ...[
                  const SizedBox(height: AppSpacing.lg),
                  AlertBanner(
                    type: AlertType.info,
                    title: p.status == PlanningStatus.completada
                        ? 'Actividad completada'
                        : 'Actividad autorizada',
                    message: p.status == PlanningStatus.completada
                        ? 'Todos los lotes de esta actividad tienen resultado.'
                        : 'Puedes informar el resultado de cada lote aquí o finalizar su visita en campo.',
                  ),
                ] else if (!p.status.canRespond) ...[
                  const SizedBox(height: AppSpacing.lg),
                  AlertBanner(
                    type: AlertType.info,
                    title: 'Ya respondiste esta planificación',
                    message:
                        'Su estado es "${p.status.label}" y no se puede cambiar desde la app.',
                  ),
                ],
              ],
            ),
          );
        },
      ),
      bottomNavigationBar: ListenableBuilder(
        listenable: _ctrl,
        builder: (context, _) {
          final p = _ctrl.byId(widget.planningId);
          if (p == null || !p.recipientCanRespond) {
            return const SizedBox.shrink();
          }
          return BottomActions(children: [
            Row(
              children: [
                Expanded(
                  child: DestructiveButton(
                    label: 'Rechazar',
                    onPressed: _ctrl.responding
                        ? null
                        : () => Navigator.of(context).pushNamed(
                            AppRoutes.planningReject,
                            arguments: p.id),
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: PrimaryButton(
                    label: 'Aceptar',
                    isLoading: _ctrl.responding,
                    color: AppColors.primaryDark,
                    onPressed: () => _accept(p),
                  ),
                ),
              ],
            ),
          ]);
        },
      ),
    );
  }
}
