import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:maplibre_gl/maplibre_gl.dart' show LatLng;

import '../../app/routes.dart';
import '../../app/shell_nav.dart';
import '../../core/widgets/widgets.dart';
import '../../data/app_services.dart';
import '../../data/models/mapa_predio.dart';
import '../../data/models/trap.dart';
import '../../data/repositories/field_repositories.dart';
import '../traps/trap_flow.dart';
import '../visit/visit_controller.dart';
import '../../shared/shared.dart';
import 'offline_predio_map.dart';
import 'recorrido_mapa.dart';

/// S04 — Mapa del predio (pestaña "Mapa").
/// Fondo cartográfico local con MapLibre; conserva el flujo de inspección.
class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> with WidgetsBindingObserver {
  final _visit = VisitController.instance;

  String? _checkedPredio;
  String? _checkedLot;
  EstadoMapaLocal _estado = EstadoMapaLocal.sinDescargar;
  Timer? _vigenciaTimer;
  bool _foreground = true;
  MapaPredio? _mapa;
  ({
    String layer,
    String? id,
    Map<String, dynamic> properties,
    LatLng? point
  })? _selection;
  ({String layer, String? id, LatLng point, String label})? _recorrido;
  int? _metrosRecorrido;
  String? _estadoGps;

  bool get _puedeUsarGps =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  bool _checking = false;
  bool _comprobacionPendiente = false;
  int _request = 0;
  bool _downloading = false;
  double _progress = 0;
  String? _downloadError;

  bool get _mapaVisible => _foreground && ShellNav.tab.value == AppTab.mapa;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    _foreground = binding.lifecycleState == null ||
        binding.lifecycleState == AppLifecycleState.resumed;
    binding.addObserver(this);
    _visit.addListener(_onVisitChanged);
    AppServices.session.addListener(_onSessionChanged);
    AppServices.isOnline.addListener(_onConnectivityChanged);
    ShellNav.tab.addListener(_onMapVisibilityChanged);
    _onVisitChanged();
    _onMapVisibilityChanged();
  }

  @override
  void dispose() {
    _vigenciaTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _visit.removeListener(_onVisitChanged);
    AppServices.session.removeListener(_onSessionChanged);
    AppServices.isOnline.removeListener(_onConnectivityChanged);
    ShellNav.tab.removeListener(_onMapVisibilityChanged);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _onMapVisibilityChanged();
  }

  void _onMapVisibilityChanged() {
    _vigenciaTimer?.cancel();
    if (!_mapaVisible) return;
    _comprobarMapa();
    _vigenciaTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (_mapa != null && AppServices.isOnline.value) _comprobarMapa();
    });
  }

  void _onConnectivityChanged() {
    if (!_mapaVisible) return;
    setState(() {});
    if (AppServices.isOnline.value) _comprobarMapa(repetirSiOcupado: true);
  }

  void _onSessionChanged() => _onVisitChanged(force: true);

  void _onVisitChanged({bool force = false}) {
    final lot = _visit.activeLot;
    final predio = lot?.predioId;
    final samePredio = !force && predio == _checkedPredio;
    final changedLot = lot?.id != _checkedLot;
    if (!samePredio) {
      ++_request;
      setState(() {
        _checkedPredio = predio;
        _checkedLot = lot?.id;
        _estado = EstadoMapaLocal.sinDescargar;
        _mapa = null;
        _selection = null;
        _recorrido = null;
        _checking = false;
        _comprobacionPendiente = false;
        _downloading = false;
        _downloadError = null;
      });
    } else {
      setState(() {
        _checkedLot = lot?.id;
        if (changedLot) {
          _selection = null;
          _recorrido = null;
        }
      });
    }
    if (!samePredio || changedLot) _comprobarMapa(repetirSiOcupado: true);
  }

  Future<void> _comprobarMapa({bool repetirSiOcupado = false}) async {
    final predio = _checkedPredio;
    if (!_mapaVisible || predio == null) return;
    if (_checking || _downloading) {
      if (repetirSiOcupado) _comprobacionPendiente = true;
      return;
    }
    _comprobacionPendiente = false;
    final request = ++_request;
    setState(() => _checking = true);

    try {
      final maps = AppServices.maps;
      final estado = await maps.estadoMapa(predio);
      if (!_isCurrent(request)) return;
      final mapa = estado == EstadoMapaLocal.disponible
          ? _mapa ?? await maps.getMapaLocal(predio)
          : null;
      if (!_isCurrent(request)) return;
      final actualizar = estado == EstadoMapaLocal.desactualizado;
      setState(() {
        // Una vez descartada la copia, una comprobación posterior puede
        // encontrar solo que falta. Conserva el aviso hasta actualizarla.
        if (estado != EstadoMapaLocal.sinDescargar ||
            _estado != EstadoMapaLocal.desactualizado) {
          _estado = estado;
        }
        _mapa = mapa;
        if (mapa == null) {
          _selection = null;
          _recorrido = null;
        }
        if (actualizar) _downloadError = null;
      });
      if (actualizar && _visit.focusedTrap != null) _visit.focusTrap(null);
    } catch (_) {
      if (_isCurrent(request) && _mapa == null) {
        setState(() => _downloadError = 'No se pudo leer el mapa guardado.');
      }
    } finally {
      if (_isCurrent(request)) {
        setState(() => _checking = false);
        if (_comprobacionPendiente) _comprobarMapa();
      }
    }
  }

  bool _isCurrent(int request) => mounted && _request == request;

  Future<void> _download() async {
    final predio = _visit.activeLot?.predioId;
    if (predio == null || _checking || _downloading) return;
    final request = ++_request;
    setState(() {
      _downloading = true;
      _progress = 0;
      _downloadError = null;
    });
    try {
      final maps = AppServices.maps;
      await maps.downloadMap(predio, onProgress: (progress) {
        if (_isCurrent(request)) setState(() => _progress = progress);
      });
      final mapa = await maps.getMapaLocal(predio);
      if (!_isCurrent(request)) return;
      setState(() {
        _mapa = mapa;
        if (mapa == null) {
          _downloadError = 'No se encontró el mapa guardado. Intenta de nuevo.';
        } else {
          _estado = EstadoMapaLocal.disponible;
        }
      });
    } catch (error) {
      if (_isCurrent(request)) {
        setState(() => _downloadError = error.toString());
      }
    } finally {
      if (_isCurrent(request)) {
        setState(() => _downloading = false);
        if (_comprobacionPendiente) _comprobarMapa();
      }
    }
  }

  void _selectFeature(
    String layer,
    Map<String, dynamic> properties,
    String? id, [
    LatLng? coordinates,
  ]) {
    if (layer == 'trampas' && id != null) {
      for (final trap in _visit.activeTraps) {
        if (trap.lotId == _visit.activeLot?.id && trap.id == id) {
          setState(() => _selection = null);
          _visit.focusTrap(trap);
          return;
        }
      }
    }
    _visit.focusTrap(null);
    setState(
      () => _selection = (
        layer: layer,
        id: id,
        properties: properties,
        point: coordinates,
      ),
    );
  }

  void _selectPredio() {
    final predio = _mapa!.predio;
    _selectFeature('predio', predio.properties, predio.id?.toString());
  }

  void _iniciarRecorrido(String layer, String? id, LatLng point, String label) {
    setState(() {
      _recorrido = (layer: layer, id: id, point: point, label: label);
      _metrosRecorrido = null;
      _estadoGps = null;
    });
  }

  void _actualizarRecorrido(int? metros, String? estado) {
    if (_recorrido == null ||
        (_metrosRecorrido == metros && _estadoGps == estado)) {
      return;
    }
    setState(() {
      _metrosRecorrido = metros;
      _estadoGps = estado;
    });
  }

  LatLng? _puntoTrampa(String? id) {
    if (id == null) return null;
    final feature = _mapa?.trampas.features
        .where(
          (item) => (item.properties['tram_id'] ?? item.id)?.toString() == id,
        )
        .firstOrNull;
    return puntoGeoJson(feature?.geometry?['coordinates']);
  }

  Widget _recorridoCard(String label) {
    final metros = _metrosRecorrido;
    return MapFloatingCard(
      padding: const EdgeInsets.only(left: 14, top: 6, bottom: 6, right: 4),
      child: Row(
        children: [
          const Icon(Icons.directions_walk),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Recorrido a $label', style: AppText.h3),
                Text(
                  metros == null
                      ? _estadoGps ?? 'Buscando señal GPS…'
                      : 'Aprox. $metros m en línea recta',
                  style: AppText.caption,
                ),
                if (metros != null && _estadoGps != null)
                  Text(_estadoGps!, style: AppText.micro),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Finalizar recorrido',
            onPressed: () => setState(() => _recorrido = null),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }

  Widget _featureSheet(MapaPredio map) {
    final selection = _selection!;
    final properties = selection.properties;
    final activeLot = _visit.activeLot!;
    final List<InfoRowData> rows;
    final String title;
    VoidCallback? onDetail;
    String? detailLabel;
    LatLng? routeTarget;
    switch (selection.layer) {
      case 'predio':
        title = (properties['pred_nombre'] ??
                properties['nombre'] ??
                activeLot.predioName)
            .toString();
        rows = [
          if (properties['pred_codigo'] case final code?)
            InfoRowData('Código', value: code.toString()),
          if (activeLot.municipality.isNotEmpty)
            InfoRowData('Municipio', value: activeLot.municipality),
          InfoRowData('Lotes visibles', value: '${map.lotes.features.length}'),
          InfoRowData('Trampas visibles',
              value: '${map.trampas.features.length}'),
        ];
      case 'lotes':
        final code = properties['lote_codigo']?.toString();
        final isActive = selection.id == activeLot.id;
        final description = properties['lote_descripcion']?.toString();
        final area = properties['lote_area'];
        final count = map.trampas.features
            .where((trap) =>
                selection.id != null &&
                trap.properties['lote_id']?.toString() == selection.id)
            .length;
        title = isActive
            ? activeLot.name
            : description ?? 'Lote ${code ?? ''}'.trim();
        rows = [
          if (code != null) InfoRowData('Código', value: code),
          if (area is num)
            InfoRowData('Área', value: '${area.toStringAsFixed(2)} ha'),
          if (isActive && activeLot.crop.isNotEmpty)
            InfoRowData('Cultivo', value: activeLot.crop),
          InfoRowData('Trampas visibles', value: '$count'),
        ];
        onDetail = _selectPredio;
        detailLabel = 'Ver predio';
        final geometry = map.lotes.features
            .where(
              (item) =>
                  (item.properties['lote_id'] ?? item.id)?.toString() ==
                  selection.id,
            )
            .firstOrNull
            ?.geometry;
        routeTarget = selection.point ?? puntoDelLimite(geometry);
      default:
        title = properties['tram_codigo']?.toString() ?? 'Trampa';
        routeTarget = _puntoTrampa(selection.id);
        final lotId = properties['lote_id']?.toString();
        final lot = map.lotes.features
            .where((item) =>
                (item.properties['lote_id'] ?? item.id)?.toString() == lotId)
            .firstOrNull;
        rows = [
          if ((properties['tipo'] ?? properties['tipo_trampa'])
              case final type?)
            InfoRowData('Tipo', value: type.toString()),
          if (lot != null)
            InfoRowData('Lote',
                value: (lot.properties['lote_descripcion'] ??
                        lot.properties['lote_codigo'] ??
                        lotId)
                    .toString()),
        ];
        if (lot != null) {
          onDetail = () => _selectFeature('lotes', lot.properties, lotId);
          detailLabel = 'Ver lote';
        }
    }
    return MapFloatingCard(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: AppText.h3)),
              IconButton(
                tooltip: 'Cerrar ficha',
                onPressed: () => setState(() => _selection = null),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          if (rows.isNotEmpty) InfoTableCard(rows: rows),
          if (_puedeUsarGps && routeTarget != null) ...[
            const SizedBox(height: 14),
            SecondaryButton(
              label: 'Realizar recorrido',
              icon: Icons.directions_walk,
              onPressed: () => _iniciarRecorrido(
                selection.layer,
                selection.id,
                routeTarget!,
                title,
              ),
            ),
          ],
          if (onDetail != null)
            TextButton(onPressed: onDetail, child: Text(detailLabel!)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lot = _visit.activeLot;
    final focused = _visit.focusedTrap;
    final selected = _selection;
    final recorrido = _recorrido;
    final mostrarTrampa = focused != null &&
        (recorrido?.layer != 'trampas' || recorrido?.id != focused.id);
    final mostrarFicha = selected != null &&
        (recorrido?.layer != selected.layer || recorrido?.id != selected.id);
    final puntoTrampa = focused == null
        ? null
        : _puntoTrampa(focused.id) ?? puntoGeoJson([focused.lng, focused.lat]);

    return Stack(
      fit: StackFit.expand,
      children: [
        if (_mapa case final mapa?)
          Positioned.fill(
            child: OfflinePredioMap(
              key: ObjectKey(mapa),
              mapa: mapa,
              activeTraps: _visit.activeTraps,
              trapStates: {
                for (final trap in _visit.activeTraps)
                  trap.id: _visit.stateOf(trap),
              },
              onFeatureTap: _selectFeature,
              routeTarget: recorrido?.point,
              onRouteStatus: _actualizarRecorrido,
              selection: focused == null
                  ? (selected == null
                      ? null
                      : (layer: selected.layer, id: selected.id))
                  : (layer: 'trampas', id: focused.id),
            ),
          )
        else
          const ColoredBox(color: Color(0xFFF8F4F0)),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                MapTopBar(
                  title: 'Mapa del predio',
                  subtitle: lot == null
                      ? 'Sin lote activo'
                      : '${lot.predioName} · ${lot.name}',
                  onBack: () => ShellNav.tab.value = AppTab.inicio,
                  onList: lot == null
                      ? null
                      : () => ShellNav.tab.value = AppTab.trampas,
                ),
                const SizedBox(height: 8),
                ValueListenableBuilder<bool>(
                  valueListenable: AppServices.isOnline,
                  builder: (_, online, __) => online
                      ? const SizedBox.shrink()
                      : const Padding(
                          padding: EdgeInsets.only(top: 8),
                          child: MapOfflineBanner()),
                ),
                if (lot != null &&
                    _mapa != null &&
                    _visit.activeTraps.isNotEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: MapLegend(
                        items: [
                          LegendItem('Registrada', AppColors.primary),
                          LegendItem('Pendiente', AppColors.warningStrong),
                          LegendItem('Justificada', AppColors.info),
                        ],
                      ),
                    ),
                  ),
                Expanded(child: _middle(lot != null)),
                if (lot != null && _mapa != null) ...[
                  if (mostrarTrampa) ...[
                    TrapMapSheet(
                      trap: focused,
                      lotName: lot.name,
                      headline: _visit.nextTrap?.id == focused.id
                          ? 'Siguiente trampa del recorrido'
                          : null,
                      onClose: () => _visit.focusTrap(null),
                      onRoute: _puedeUsarGps && puntoTrampa != null
                          ? () => _iniciarRecorrido(
                                'trampas',
                                focused.id,
                                puntoTrampa,
                                focused.label,
                              )
                          : null,
                      // Al llegar a la trampa se escanea (o se usa "Ingresar código ICA").
                      actionLabel:
                          _visit.stateOf(focused) == TrapVisitState.pendiente
                              ? 'Llegué · Escanear trampa'
                              : 'Ver trampa',
                      onViewTrap: () => _visit.stateOf(focused) ==
                              TrapVisitState.pendiente
                          ? Navigator.of(context).pushNamed(AppRoutes.scanTrap)
                          : _openTrap(focused),
                    ),
                    const SizedBox(height: 10),
                  ] else if (mostrarFicha) ...[
                    _featureSheet(_mapa!),
                    const SizedBox(height: 10),
                  ] else if (recorrido != null) ...[
                    _recorridoCard(recorrido.label),
                    const SizedBox(height: 10),
                  ],
                  MapActionBar(
                    onScan: () =>
                        Navigator.of(context).pushNamed(AppRoutes.scanTrap),
                    onEnterCode: () =>
                        Navigator.of(context).pushNamed(AppRoutes.identifyTrap),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _middle(bool hasLot) {
    if (!hasLot) {
      return Center(
        child: MapFloatingCard(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SoftIconCircle(icon: Icons.location_on_outlined),
              const SizedBox(height: 10),
              const Text('Sin inspección activa', style: AppText.h3),
              const SizedBox(height: 4),
              const Text('Selecciona un lote asignado e inicia la inspección.',
                  textAlign: TextAlign.center, style: AppText.secondary),
              const SizedBox(height: 14),
              SecondaryButton(
                label: 'Ver lotes asignados',
                onPressed: () =>
                    Navigator.of(context).pushNamed(AppRoutes.lots),
              ),
            ],
          ),
        ),
      );
    }
    if (_checking && _mapa == null) {
      return const AppLoader();
    }
    if (_mapa == null) {
      return Center(
        child: SingleChildScrollView(
          child: MapDownloadCard(
            onDownload: _download,
            downloading: _downloading,
            progress: _progress,
            error: _downloadError,
            requiereActualizacion: _estado == EstadoMapaLocal.desactualizado,
            online: AppServices.isOnline.value,
          ),
        ),
      );
    }
    return const SizedBox.shrink();
  }

  Future<void> _openTrap(Trap trap) async {
    final lookup = await AppServices.traps
        .findByCode(trap.icaCode, activeLotId: _visit.activeLot?.id);
    if (!mounted || lookup == null) return;
    openTrapIdentified(context, lookup);
  }
}
