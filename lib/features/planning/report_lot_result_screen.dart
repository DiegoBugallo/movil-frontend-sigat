import 'package:flutter/material.dart';

import '../../core/widgets/widgets.dart';
import '../../data/models/planning.dart';
import '../../shared/shared.dart';
import 'planning_inbox_controller.dart';

class ReportLotResultArgs {
  const ReportLotResultArgs({
    required this.planningId,
    required this.lotName,
    this.lotId,
  });
  final String planningId;
  final String lotName;
  final String? lotId;
}

/// Pantalla para que el TÉCNICO informe el resultado de su actividad en un lote
/// (ejecutada / no_ejecutada con justificación obligatoria).
class ReportLotResultScreen extends StatefulWidget {
  const ReportLotResultScreen({super.key, required this.args});
  final ReportLotResultArgs args;

  @override
  State<ReportLotResultScreen> createState() => _ReportLotResultScreenState();
}

class _ReportLotResultScreenState extends State<ReportLotResultScreen> {
  final _formKey = GlobalKey<FormState>();
  final _obsCtrl = TextEditingController();
  final _ctrl = PlanningInboxController.instance;

  LotResult _result = LotResult.ejecutada;
  late LotResult _initialResult;
  late String _initialObs;

  @override
  void initState() {
    super.initState();
    final lot = _loteActual(_ctrl.byId(widget.args.planningId));
    if (lot != null && lot.result != LotResult.pendiente) {
      _result = lot.result;
      final obs = lot.justification;
      if (obs != null && obs.isNotEmpty) _obsCtrl.text = obs;
    }
    _initialResult = _result;
    _initialObs = _obsCtrl.text;
  }

  PlanningLot? _loteActual(Planning? plan) {
    if (plan == null) return null;
    final lotId = widget.args.lotId;
    if (lotId != null && lotId.isNotEmpty) {
      for (final lote in plan.assignedLots) {
        if (lote.id == lotId) return lote;
      }
    }
    for (final lote in plan.assignedLots) {
      if (lote.label == widget.args.lotName ||
          lote.name == widget.args.lotName) {
        return lote;
      }
    }
    return null;
  }

  @override
  void dispose() {
    _obsCtrl.dispose();
    super.dispose();
  }

  bool get _isExecuted => _result == LotResult.ejecutada;

  String? _validateObs(String? v) {
    if (_isExecuted) return null;
    final texto = v?.trim() ?? '';
    if (texto.isEmpty) {
      return 'La justificación es obligatoria si el lote no se ejecutó.';
    }
    if (texto.length < 5) {
      return 'Explica un poco más: al menos 5 caracteres.';
    }
    return null;
  }

  Future<void> _send() async {
    FocusScope.of(context).unfocus();
    if (!_formKey.currentState!.validate()) return;
    if (_ctrl.responding) return;

    final obs = _obsCtrl.text.trim();
    final ok = await _ctrl.reportLotResult(
      widget.args.planningId,
      widget.args.lotName,
      executed: _isExecuted,
      justification: obs.isEmpty ? null : obs,
      lotId: widget.args.lotId,
    );

    if (!mounted) return;
    if (ok) {
      if (_ctrl.lastResultQueuedOffline) {
        AppMessenger.pending(
          'Guardado localmente · se enviará al reconectar',
          message:
              'Se registró "${_result.label}" para ${widget.args.lotName} en este teléfono.',
        );
      } else {
        AppMessenger.success(
          'Resultado enviado',
          message:
              'Se registró "${_result.label}" para ${widget.args.lotName}.',
        );
      }
      Navigator.of(context).pop();
    } else {
      AppMessenger.error('No se pudo informar el resultado',
          message: _ctrl.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _ctrl.byId(widget.args.planningId);
    final lote = _loteActual(p);
    final pendiente =
        _ctrl.hasPendingResult(widget.args.planningId, lote?.syncId);

    return ListenableBuilder(
      listenable: Listenable.merge([_obsCtrl]),
      builder: (context, _) => DiscardChangesGuard(
        hasChanges: _obsCtrl.text.trim() != _initialObs.trim() ||
            _result != _initialResult,
        message:
            'Los datos ingresados se perderán y el lote seguirá pendiente.',
        child: Scaffold(
          backgroundColor: AppColors.surface,
          appBar: const SimpleAppBar(title: 'Informar resultado'),
          body: ResponsiveBody(
            child: Form(
              key: _formKey,
              child: ListView(
                padding: const EdgeInsets.all(AppSpacing.screenH),
                children: [
                  AlertBanner(
                    type: _isExecuted ? AlertType.info : AlertType.warning,
                    title: _isExecuted
                        ? 'Un lote se resuelve una sola vez'
                        : 'Justificación obligatoria',
                    message: _isExecuted
                        ? (pendiente
                            ? 'Se reemplazará el resultado guardado en este teléfono. El servidor confirma el cambio al sincronizar.'
                            : 'Cuando todos los lotes tengan resultado, la actividad pasará a completada.')
                        : 'Explica por qué no se ejecutó para que el agrónomo pueda reprogramar.',
                  ),
                  if (pendiente) ...[
                    const SizedBox(height: AppSpacing.md),
                    const AlertBanner(
                      type: AlertType.warning,
                      title: 'Guardado en este teléfono',
                      message:
                          'Este resultado aún no lo confirma el servidor. Puedes corregirlo antes de sincronizar.',
                    ),
                  ],
                  if (p != null) ...[
                    const SizedBox(height: AppSpacing.lg),
                    const SectionTitle('Resumen de asignación'),
                    const SizedBox(height: AppSpacing.sm),
                    InfoTableCard(rows: [
                      InfoRowData('Actividad', value: p.activity),
                      InfoRowData('Lote', value: widget.args.lotName),
                      InfoRowData('Fecha', value: Fmt.date(p.startDate)),
                      InfoRowData('Estado',
                          trailing: PlanningStatusBadge(p.status)),
                    ]),
                  ],
                  const SizedBox(height: AppSpacing.lg),
                  AppDropdownField<LotResult>(
                    label: 'Resultado en el lote',
                    value: _result,
                    items: const [LotResult.ejecutada, LotResult.noEjecutada],
                    itemLabel: (r) => r.label,
                    onChanged: (r) {
                      if (_ctrl.responding) return;
                      setState(() => _result = r);
                    },
                  ),
                  const SizedBox(height: AppSpacing.md),
                  AppTextField(
                    label: _isExecuted
                        ? 'Observaciones (opcional)'
                        : 'Justificación *',
                    controller: _obsCtrl,
                    hint: _isExecuted
                        ? 'Notas sobre la ejecución (opcional)'
                        : 'Ej: Lote inundado, vía bloqueada, productor ausente...',
                    maxLines: 4,
                    enabled: !_ctrl.responding,
                    validator: _validateObs,
                    helper: _isExecuted
                        ? 'Puedes dejarlo vacío si todo transcurrió con normalidad.'
                        : 'Obligatorio cuando el lote no se ejecutó.',
                  ),
                ],
              ),
            ),
          ),
          bottomNavigationBar: ListenableBuilder(
            listenable: _ctrl,
            builder: (context, _) => BottomActions(children: [
              PrimaryButton(
                label: _ctrl.responding ? 'Enviando...' : 'Enviar resultado',
                isLoading: _ctrl.responding,
                color: AppColors.primaryDark,
                onPressed: _ctrl.responding ? null : _send,
              ),
              SecondaryButton(
                label: 'Cancelar',
                onPressed:
                    _ctrl.responding ? null : () => Navigator.of(context).pop(),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
