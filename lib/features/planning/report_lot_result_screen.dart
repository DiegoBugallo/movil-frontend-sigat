import 'package:flutter/material.dart';

import '../../core/widgets/widgets.dart';
import '../../data/app_services.dart';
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
    final plan = _ctrl.byId(widget.args.planningId);
    final lote = plan?.assignedLots
        .where((l) => widget.args.lotId != null
            ? l.id == widget.args.lotId
            : l.name == widget.args.lotName)
        .singleOrNull;
    if (!AppServices.isOnline.value && lote?.syncId != null) {
      final guardado = await _ctrl.queueLotResult(
        widget.args.planningId,
        loteId: lote!.id!,
        syncId: lote.syncId!,
        executed: _isExecuted,
        justification: obs.isEmpty ? null : obs,
      );
      if (!mounted) return;
      if (guardado) {
        AppMessenger.pending(
          'Guardado sin conexión',
          message:
              'La actividad se enviará cuando vuelvas a tener red. El lote sigue pendiente en el servidor.',
        );
        Navigator.of(context).pop();
      } else {
        AppMessenger.error('No se pudo guardar el resultado',
            message: _ctrl.error);
      }
      return;
    }

    final ok = await _ctrl.reportLotResult(
      widget.args.planningId,
      widget.args.lotName,
      executed: _isExecuted,
      justification: obs.isEmpty ? null : obs,
      lotId: widget.args.lotId,
    );

    if (!mounted) return;
    if (ok) {
      AppMessenger.success(
        'Resultado enviado',
        message: 'Se registró "${_result.label}" para ${widget.args.lotName}.',
      );
      Navigator.of(context).pop();
    } else {
      AppMessenger.error('No se pudo informar el resultado',
          message: _ctrl.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _ctrl.byId(widget.args.planningId);

    return ListenableBuilder(
      listenable: Listenable.merge([_obsCtrl]),
      builder: (context, _) => DiscardChangesGuard(
        hasChanges:
            _obsCtrl.text.trim().isNotEmpty || _result != LotResult.ejecutada,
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
                        ? 'Cuando todos los lotes tengan resultado, la actividad pasará a completada.'
                        : 'Explica por qué no se ejecutó para que el agrónomo pueda reprogramar.',
                  ),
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
