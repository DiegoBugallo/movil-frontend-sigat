import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:maplibre_gl/maplibre_gl.dart';

import '../../app/shell_nav.dart';
import '../../core/widgets/widgets.dart';
import '../../data/app_services.dart';
import '../../data/models/mapa_predio.dart';
import '../../data/models/trap.dart';
import '../../shared/widgets/map_overlays.dart';
import 'recorrido_mapa.dart';

/// Color institucional en el formato `#RRGGBB` que entiende MapLibre.
String _hexMapColor(Color color) =>
    '#${color.toARGB32().toRadixString(16).padLeft(8, '0').substring(2)}';

class OfflinePredioMap extends StatefulWidget {
  const OfflinePredioMap({
    super.key,
    required this.mapa,
    required this.onFeatureTap,
    required this.selection,
    this.activeTraps = const [],
    this.trapStates = const {},
    this.routeTarget,
    this.onRouteStatus,
  });

  final MapaPredio mapa;
  final void Function(
    String layer,
    Map<String, dynamic> properties,
    String? id,
    LatLng coordinates,
  ) onFeatureTap;
  final ({String layer, String? id})? selection;
  final List<Trap> activeTraps;
  final Map<String, TrapVisitState> trapStates;
  final LatLng? routeTarget;
  final void Function(int? meters, String? status)? onRouteStatus;

  @override
  State<OfflinePredioMap> createState() => _OfflinePredioMapState();
}

class _OfflinePredioMapState extends State<OfflinePredioMap>
    with WidgetsBindingObserver {
  static const _layerNames = {
    'predio': 'Predio',
    'lotes': 'Lotes',
    'celdas': 'Celdas',
    'trampas': 'Trampas',
  };

  static const _baseAsset = 'assets/maps/base.geojson';
  static const _selectionSource = 'seleccion';
  static const _guidanceSource = 'guia-en-campo';
  static const _gpsChannel = EventChannel('sigat/map_gps_updates');
  static const _selectionAreaPulse = 'seleccion-area-negra';
  static const _selectionTrapPulse = 'seleccion-trampa-negra';
  static const _locationChannel = MethodChannel('sigat/map_location');
  static const _webStyleUrl = 'https://tiles.openfreemap.org/styles/liberty';

  late final Future<({String style, bool hasBase})> _style;
  late final LatLngBounds? _bounds;
  late ColeccionGeo _trampas;
  MapLibreMapController? _controller;
  final _hiddenLayers = <String>{};
  bool _ready = false;
  int _tapSequence = 0;
  bool _requestingLocation = false;
  bool _showMyLocation = false;
  bool _gpsAuthorized = false;
  bool _centerOnFix = false;
  LatLng? _lastFix;
  String? _gpsStatus;
  StreamSubscription<dynamic>? _gpsSubscription;
  Timer? _gpsExpiry;
  Timer? _gpsWaiting;
  bool _gpsStopping = false;
  bool _initialCameraSet = false;
  bool _preferWeb = true;
  bool _loadingWebStyle = false;
  bool _loadWebWhenReady = false;
  bool _reduceMotion = false;
  bool _appActive = true;
  Timer? _selectionPulse;
  int _selectionRevision = 0;
  String? _webStyle;
  Timer? _webStyleTimeout;

  bool get _supportsLocation =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  bool get _supportsMapLibre =>
      kIsWeb ||
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;
  bool get _mapTabVisible => ShellNav.tab.value == AppTab.mapa;
  ColeccionGeo _calcularTrampas() => enriquecerTrampasGeoJson(
        widget.mapa.trampas,
        widget.activeTraps,
        widget.trapStates,
      );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ShellNav.tab.addListener(_onTabChanged);
    AppServices.isOnline.addListener(_onNetworkChanged);
    _trampas = _calcularTrampas();
    final mapa = widget.mapa;
    final collections = {
      'predio': ColeccionGeo([mapa.predio]),
      'lotes': mapa.lotes,
      'celdas': mapa.celdas,
      'trampas': _trampas,
    };
    _bounds = _findBounds(collections.values);
    _style = _loadStyle(collections);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _gpsExpiry?.cancel();
    _gpsWaiting?.cancel();
    _gpsSubscription?.cancel();
    _selectionPulse?.cancel();
    ShellNav.tab.removeListener(_onTabChanged);
    AppServices.isOnline.removeListener(_onNetworkChanged);
    _webStyleTimeout?.cancel();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (reduceMotion != _reduceMotion) {
      _reduceMotion = reduceMotion;
      if (_ready) _syncSelection();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appActive = state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    _syncGpsSubscription();
    if (_ready) _syncSelection();
    if (_appActive) _maybeLoadWebBackground();
  }

  void _onTabChanged() {
    setState(() {});
    _syncGpsSubscription();
    if (_ready) _syncSelection();
    if (_mapTabVisible) _maybeLoadWebBackground();
  }

  void _onNetworkChanged() {
    if (AppServices.isOnline.value) {
      _maybeLoadWebBackground();
    } else if (_webStyle != null) {
      _useLocalBackground();
    }
  }

  void _useLocalBackground() {
    _webStyleTimeout?.cancel();
    if (_webStyle == null) return;
    _selectionPulse?.cancel();
    setState(() {
      _webStyle = null;
      _ready = false;
    });
  }

  void _toggleBackground() {
    if (_webStyle != null || _loadingWebStyle && _preferWeb) {
      setState(() => _preferWeb = false);
      _useLocalBackground();
      return;
    }
    setState(() => _preferWeb = true);
    if (!AppServices.isOnline.value) {
      _mapMessage('El fondo web se activará cuando vuelva la conexión.');
      return;
    }
    _maybeLoadWebBackground();
  }

  Future<void> _maybeLoadWebBackground() async {
    if (!_preferWeb ||
        _loadingWebStyle ||
        _webStyle != null ||
        !_mapTabVisible ||
        !_appActive ||
        !AppServices.isOnline.value) {
      return;
    }
    if (!_ready) {
      _loadWebWhenReady = true;
      return;
    }
    _loadWebWhenReady = false;
    setState(() => _loadingWebStyle = true);
    try {
      final response = await http
          .get(Uri.parse(_webStyleUrl))
          .timeout(const Duration(seconds: 12));
      if (response.statusCode != 200) throw const FormatException();
      final web =
          jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      final local = jsonDecode((await _style).style) as Map<String, dynamic>;
      final webSources = web['sources'] as Map<String, dynamic>;
      final localSources = local['sources'] as Map<String, dynamic>;
      for (final layer in [
        ..._layerNames.keys,
        _selectionSource,
        _guidanceSource,
      ]) {
        webSources[layer] = layer == 'trampas'
            ? {'type': 'geojson', 'data': _trampas.toGeoJson()}
            : localSources[layer];
      }
      (web['layers'] as List).addAll(
        (local['layers'] as List).where(
          (layer) =>
              _layerNames.containsKey(layer['source']) ||
              layer['source'] == _selectionSource ||
              layer['source'] == _guidanceSource,
        ),
      );
      if (!mounted ||
          !_preferWeb ||
          !_mapTabVisible ||
          !_appActive ||
          !AppServices.isOnline.value) {
        return;
      }
      _selectionPulse?.cancel();
      setState(() {
        _webStyle = jsonEncode(web);
        _ready = false;
      });
      _webStyleTimeout = Timer(const Duration(seconds: 15), () {
        if (!mounted || _webStyle == null || _ready) return;
        _useLocalBackground();
        if (_mapTabVisible) {
          _mapMessage(
              'El fondo web tardó en cargar. Se restauró el fondo local.');
        }
      });
    } catch (_) {
      if (mounted && _mapTabVisible) {
        _mapMessage(
            'No se pudo cargar el fondo web. El fondo local sigue disponible.');
      }
    } finally {
      if (mounted) setState(() => _loadingWebStyle = false);
    }
  }

  void _mapMessage(String message) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _locate() {
    _showMyLocation = true;
    _centerOnFix = true;
    if (_lastFix == null && _gpsWaiting == null) _stopGps();
    _requestGps();
  }

  Future<void> _requestGps() async {
    if (!_supportsLocation || _requestingLocation || !_mapTabVisible) return;
    _requestingLocation = true;
    try {
      final status = await _locationChannel.invokeMethod<String>(
        'requestForegroundLocation',
      );
      if (!mounted || !_mapTabVisible) return;
      _gpsAuthorized = status == 'available';
      _gpsStatus = switch (status) {
        'available' => null,
        'disabled' => 'Activa la ubicación del teléfono y toca Mi ubicación.',
        'approximate' => 'Permite la ubicación precisa de SIGAT en Ajustes.',
        'denied' => 'Permite el acceso a la ubicación de SIGAT en Ajustes.',
        _ => 'El GPS del teléfono no está disponible.',
      };
      _syncGpsSubscription();
      await _updateGuidance();
      if (mounted && widget.routeTarget == null && _lastFix == null) {
        _mapMessage(_gpsStatus ?? 'Buscando señal GPS…');
      }
    } on PlatformException {
      if (mounted && _mapTabVisible) {
        _gpsStatus =
            'No se pudo iniciar el GPS. Toca Mi ubicación para reintentar.';
        _notifyRouteStatus();
        if (widget.routeTarget == null) _mapMessage(_gpsStatus!);
      }
    } finally {
      _requestingLocation = false;
    }
  }

  void _syncGpsSubscription() {
    final wantsGps = _appActive &&
        _mapTabVisible &&
        _gpsAuthorized &&
        (_showMyLocation || widget.routeTarget != null);
    if (!wantsGps) {
      _stopGps();
      _lastFix = null;
      _updateGuidance();
      return;
    }
    if (_gpsStopping || _gpsSubscription != null) return;
    _gpsWaiting = Timer(const Duration(seconds: 25), () {
      _gpsWaiting = null;
      _gpsStatus = _lastFix == null
          ? 'Aún no hay señal GPS. Acércate a un lugar abierto.'
          : 'Última posición reciente · esperando una actualización.';
      _updateGuidance();
      if (mounted && _mapTabVisible && widget.routeTarget == null) {
        _mapMessage(_gpsStatus!);
      }
    });
    _gpsSubscription = _gpsChannel.receiveBroadcastStream().listen(
          _onGpsEvent,
          onError: (Object error) {
            _lastFix = null;
            _gpsExpiry?.cancel();
            _gpsWaiting?.cancel();
            _gpsWaiting = null;
            _gpsStatus =
                error is PlatformException && error.code == 'gps_permission'
                    ? 'Permite la ubicación precisa de SIGAT en Ajustes.'
                    : 'GPS no disponible. Toca Mi ubicación para reintentar.';
            _updateGuidance();
            if (mounted && _mapTabVisible && widget.routeTarget == null) {
              _mapMessage(_gpsStatus!);
            }
          },
          onDone: () => _gpsSubscription = null,
        );
  }

  Future<void> _stopGps() async {
    _gpsExpiry?.cancel();
    _gpsWaiting?.cancel();
    _gpsWaiting = null;
    final subscription = _gpsSubscription;
    if (subscription == null) return;
    _gpsSubscription = null;
    _gpsStopping = true;
    try {
      await subscription.cancel();
    } finally {
      _gpsStopping = false;
      if (mounted && _appActive && _mapTabVisible && _gpsAuthorized) {
        _syncGpsSubscription();
      }
    }
  }

  void _onGpsEvent(dynamic event) {
    if (!mounted || !_appActive || !_mapTabVisible || event is! Map) return;
    final fix = puntoGeoJson([event['lng'], event['lat']]);
    _gpsExpiry?.cancel();
    _lastFix = fix;
    if (fix == null) {
      _gpsStatus = event['status'] == 'disabled'
          ? 'Activa la ubicación del teléfono para continuar.'
          : null;
    } else {
      final cached = event['cached'] == true;
      final accuracy = event['accuracy'];
      if (!cached) {
        _gpsWaiting?.cancel();
        _gpsWaiting = null;
      }
      _gpsStatus = cached
          ? 'Última posición reciente · esperando GPS en vivo.'
          : accuracy is num && accuracy > 50
              ? 'Precisión del teléfono: ±${accuracy.round()} m.'
              : null;
      if (cached && widget.routeTarget == null && _centerOnFix) {
        _mapMessage(_gpsStatus!);
      }
      final age = event['ageMs'] is num ? (event['ageMs'] as num).toInt() : 0;
      final remaining = math.max(0, (cached ? 60000 : 20000) - age);
      _gpsExpiry = Timer(Duration(milliseconds: remaining), () {
        _lastFix = null;
        _gpsStatus = 'Se perdió la señal GPS. Esperando una posición nueva…';
        _updateGuidance();
        if (mounted && _mapTabVisible && widget.routeTarget == null) {
          _mapMessage(_gpsStatus!);
        }
      });
    }
    _updateGuidance();
  }

  void _notifyRouteStatus() {
    final target = widget.routeTarget;
    if (target == null) return;
    final fix = _lastFix;
    final meters = fix == null ? null : distanciaRectaMetros(fix, target);
    final status = _gpsStatus;
    // El destino también puede cambiar durante la reconstrucción del padre.
    scheduleMicrotask(() {
      if (mounted && widget.routeTarget == target) {
        widget.onRouteStatus?.call(meters, status);
      }
    });
  }

  Future<void> _updateGuidance() async {
    _notifyRouteStatus();
    final controller = _controller;
    if (!_ready || controller == null) return;
    final fix = _lastFix;
    final target = widget.routeTarget;
    try {
      await controller.setGeoJsonSource(
        _guidanceSource,
        guiaGeoJson(fix, target),
      );
    } on PlatformException catch (error) {
      if (!mounted || !_ready || error.code == 'STYLE_NOT_READY') return;
      return;
    } on MissingPluginException {
      return;
    }
    if (!mounted ||
        !_ready ||
        !_centerOnFix ||
        fix == null ||
        _lastFix != fix ||
        widget.routeTarget != target ||
        !_mapTabVisible) {
      return;
    }
    _centerOnFix = false;
    if (target == null || distanciaRectaMetros(fix, target) < 10) {
      await _animateCameraSafe(CameraUpdate.newLatLng(fix));
    } else {
      await _animateCameraSafe(
        CameraUpdate.newLatLngBounds(
          LatLngBounds(
            southwest: LatLng(
              math.min(fix.latitude, target.latitude),
              math.min(fix.longitude, target.longitude),
            ),
            northeast: LatLng(
              math.max(fix.latitude, target.latitude),
              math.max(fix.longitude, target.longitude),
            ),
          ),
          left: 24,
          right: 66,
          top: 125,
          bottom: 150,
        ),
      );
    }
  }

  Future<({String style, bool hasBase})> _loadStyle(
      Map<String, ColeccionGeo> collections) async {
    final base = await rootBundle.loadString('assets/maps/offline_style.json');
    final style = jsonDecode(base) as Map<String, dynamic>;
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final hasBase = manifest.listAssets().contains(_baseAsset);
    style['sources'] = {
      if (hasBase)
        'cartografia': {
          'type': 'geojson',
          'data': jsonDecode(await rootBundle.loadString(_baseAsset)),
          'attribution':
              '<a href="https://www.openstreetmap.org/copyright">© OpenStreetMap contributors</a>',
        },
      for (final entry in collections.entries)
        entry.key: {'type': 'geojson', 'data': entry.value.toGeoJson()},
      _selectionSource: {
        'type': 'geojson',
        'data': const ColeccionGeo([]).toGeoJson(),
      },
      _guidanceSource: {'type': 'geojson', 'data': guiaGeoJson(null, null)},
    };
    (style['layers'] as List).addAll([
      if (hasBase) ...[
        {
          'id': 'cobertura-del-suelo',
          'source': 'cartografia',
          'type': 'fill',
          'filter': [
            '==',
            ['geometry-type'],
            'Polygon',
          ],
          'paint': {
            'fill-color': [
              'match',
              ['get', 'clase'],
              'agua',
              '#9EBDFF',
              'bosque',
              '#C6E1AD',
              'cultivo',
              '#D8E8C8',
              '#EEE3D1',
            ],
          },
        },
        {
          'id': 'contorno-de-vias',
          'source': 'cartografia',
          'type': 'line',
          'filter': [
            '==',
            ['get', 'clase'],
            'vía',
          ],
          'layout': {'line-cap': 'round', 'line-join': 'round'},
          'paint': {
            'line-color': '#CFCDCA',
            'line-width': [
              'interpolate',
              ['linear'],
              ['zoom'],
              12,
              1.0,
              15,
              4.0,
              20,
              15.0,
            ],
          },
        },
        {
          'id': 'vias-y-cauces',
          'source': 'cartografia',
          'type': 'line',
          'filter': [
            '==',
            ['geometry-type'],
            'LineString',
          ],
          'layout': {'line-cap': 'round', 'line-join': 'round'},
          'paint': {
            'line-color': [
              'match',
              ['get', 'clase'],
              'agua',
              '#A0C8F0',
              'curva',
              '#A18C71',
              '#FFFFFF',
            ],
            'line-width': [
              'interpolate',
              ['linear'],
              ['zoom'],
              12,
              0.5,
              15,
              2.3,
              20,
              12.5,
            ],
          },
        },
      ],
      _layer('predio', 'fill', {
        'fill-color': '#BCD4AD',
        'fill-opacity': hasBase ? 0.27 : 0.68,
        'fill-outline-color': '#375943',
      }),
      _layer('lotes', 'fill', {
        'fill-color': '#3A8D6B',
        'fill-opacity': 0.28,
        'fill-outline-color': '#265844',
      }),
      _layer('celdas', 'line', {
        'line-color': '#526762',
        'line-width': 1.1,
        'line-dasharray': [2, 2],
      }),
      _layer('trampas', 'circle', {
        'circle-color': [
          'match',
          ['get', 'visit_state'],
          'registrada',
          _hexMapColor(AppColors.primary),
          'pendiente',
          _hexMapColor(AppColors.warningStrong),
          'justificada',
          _hexMapColor(AppColors.info),
          _hexMapColor(AppColors.error),
        ],
        'circle-radius': 7,
        'circle-stroke-color': '#FFFFFF',
        'circle-stroke-width': 2,
      }),
      _selectionLayer(_selectionAreaPulse, 'line', 'Polygon', {
        'line-color': '#171717',
        'line-width': 6,
      }),
      _selectionLayer('seleccion-area-blanca', 'line', 'Polygon', {
        'line-color': '#FFFFFF',
        'line-width': 2.5,
      }),
      _selectionLayer(_selectionTrapPulse, 'circle', 'Point', {
        'circle-color': '#171717',
        'circle-radius': 13,
      }),
      _selectionLayer('seleccion-trampa-blanca', 'circle', 'Point', {
        'circle-color': '#1765C1',
        'circle-radius': 9,
        'circle-stroke-color': '#FFFFFF',
        'circle-stroke-width': 2.5,
      }),
      {
        'id': 'recorrido-en-campo',
        'source': _guidanceSource,
        'type': 'line',
        'filter': [
          '==',
          ['get', 'tipo'],
          'recorrido',
        ],
        'layout': {'line-cap': 'round'},
        'paint': {
          'line-color': '#1456A5',
          'line-width': 4,
          'line-dasharray': [2, 1],
        },
      },
      {
        'id': 'posicion-y-destino',
        'source': _guidanceSource,
        'type': 'circle',
        'filter': [
          '==',
          ['geometry-type'],
          'Point',
        ],
        'paint': {
          'circle-color': [
            'match',
            ['get', 'tipo'],
            'destino',
            '#7A3090',
            '#1976D2',
          ],
          'circle-radius': [
            'match',
            ['get', 'tipo'],
            'destino',
            5,
            8,
          ],
          'circle-stroke-color': '#FFFFFF',
          'circle-stroke-width': 2,
        },
      },
    ]);
    return (style: jsonEncode(style), hasBase: hasBase);
  }

  Map<String, dynamic> _selectionLayer(
    String id,
    String type,
    String geometryType,
    Map<String, dynamic> paint,
  ) =>
      {
        'id': id,
        'source': _selectionSource,
        'type': type,
        'filter': [
          '==',
          ['geometry-type'],
          geometryType,
        ],
        'paint': paint,
        if (type == 'line')
          'layout': {'line-cap': 'round', 'line-join': 'round'},
      };

  Map<String, dynamic> _layer(
    String id,
    String type,
    Map<String, dynamic> paint,
  ) =>
      {'id': id, 'source': id, 'type': type, 'paint': paint};

  LatLngBounds? _findBounds(Iterable<ColeccionGeo> collections) {
    var west = double.infinity;
    var south = double.infinity;
    var east = -double.infinity;
    var north = -double.infinity;

    void visitCoordinates(Object? value) {
      if (value is! List) return;
      if (value.length >= 2 && value[0] is num && value[1] is num) {
        final lng = (value[0] as num).toDouble();
        final lat = (value[1] as num).toDouble();
        if (!lng.isFinite ||
            !lat.isFinite ||
            lng.abs() > 180 ||
            lat.abs() > 90) {
          return;
        }
        west = math.min(west, lng);
        east = math.max(east, lng);
        south = math.min(south, lat);
        north = math.max(north, lat);
        return;
      }
      for (final child in value) {
        visitCoordinates(child);
      }
    }

    void visitGeometry(Object? geometry) {
      if (geometry is! Map) return;
      visitCoordinates(geometry['coordinates']);
      final children = geometry['geometries'];
      if (children is List) {
        for (final child in children) {
          visitGeometry(child);
        }
      }
    }

    for (final collection in collections) {
      for (final feature in collection.features) {
        visitGeometry(feature.geometry);
      }
    }
    if (!west.isFinite) return null;
    return LatLngBounds(
      southwest: LatLng(south, west),
      northeast: LatLng(north, east),
    );
  }

  @override
  void didUpdateWidget(covariant OfflinePredioMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_ready &&
        (!listEquals(oldWidget.activeTraps, widget.activeTraps) ||
            !mapEquals(oldWidget.trapStates, widget.trapStates))) {
      _trampas = _calcularTrampas();
      _syncTraps();
    }
    if (_ready && oldWidget.selection != widget.selection) {
      _syncSelection(
        centerTrap: oldWidget.routeTarget == widget.routeTarget &&
            widget.routeTarget == null,
      );
    }
    if (oldWidget.routeTarget != widget.routeTarget) {
      _centerOnFix = widget.routeTarget != null;
      _gpsStatus = null;
      _syncGpsSubscription();
      if (widget.routeTarget != null) _requestGps();
      _updateGuidance();
    }
  }

  Future<void> _syncTraps() async {
    final controller = _controller;
    if (controller == null || !_ready) return;
    try {
      await controller.setGeoJsonSource('trampas', _trampas.toGeoJson());
    } on PlatformException {
      // El estilo puede estar recargando (p. ej. cambio de fondo web/local).
    } on MissingPluginException {
      // Plataforma sin soporte nativo de MapLibre.
    }
  }

  FeatureGeo? _selectedFeature() {
    final selection = widget.selection;
    if (selection == null || _hiddenLayers.contains(selection.layer)) {
      return null;
    }
    if (selection.layer == 'predio') return widget.mapa.predio;
    if (selection.id == null) return null;
    final isTrap = selection.layer == 'trampas';
    final items = isTrap ? _trampas : widget.mapa.lotes;
    final key = isTrap ? 'tram_id' : 'lote_id';
    return items.features
        .where((item) =>
            (item.properties[key] ?? item.id)?.toString() == selection.id)
        .firstOrNull;
  }

  Future<void> _syncSelection({bool centerTrap = false}) async {
    _selectionPulse?.cancel();
    final revision = ++_selectionRevision;
    final controller = _controller;
    if (controller == null || !_ready) return;
    final feature = _selectedFeature();
    final isTrap = widget.selection?.layer == 'trampas';
    final pulseLayer = isTrap ? _selectionTrapPulse : _selectionAreaPulse;
    await controller.setGeoJsonSource(
      _selectionSource,
      ColeccionGeo([if (feature != null) feature]).toGeoJson(),
    );
    if (!mounted ||
        !_ready ||
        revision != _selectionRevision ||
        feature == null) {
      return;
    }
    await controller.setLayerVisibility(pulseLayer, true);
    if (!mounted || !_ready || revision != _selectionRevision) return;

    if (_mapTabVisible && _appActive && !_reduceMotion) {
      var visible = true;
      _selectionPulse =
          Timer.periodic(const Duration(milliseconds: 650), (timer) {
        if (!mounted ||
            !_ready ||
            !_mapTabVisible ||
            !_appActive ||
            revision != _selectionRevision) {
          timer.cancel();
          return;
        }
        visible = !visible;
        controller.setLayerVisibility(pulseLayer, visible);
      });
    }

    final coordinates = feature.geometry?['coordinates'];
    if (centerTrap &&
        isTrap &&
        coordinates is List &&
        coordinates.length >= 2 &&
        coordinates[0] is num &&
        coordinates[1] is num) {
      await _animateCameraSafe(CameraUpdate.newLatLng(LatLng(
        (coordinates[1] as num).toDouble(),
        (coordinates[0] as num).toDouble(),
      )));
    }
  }

  Future<void> _onStyleLoaded() async {
    if (!mounted) return;
    final controller = _controller;
    if (controller == null) return;
    final bounds = _bounds;
    final firstStyle = !_initialCameraSet;
    if (firstStyle && bounds != null && bounds.southwest != bounds.northeast) {
      await _moveCameraSafe(
        CameraUpdate.newLatLngBounds(
          bounds,
          left: 24,
          right: 66,
          top: 108,
          bottom: 110,
        ),
      );
    }
    if (!mounted) return;
    for (final layer in _hiddenLayers.toList()) {
      if (!mounted) return;
      await controller.setLayerVisibility(layer, false);
    }
    if (!mounted) return;
    _initialCameraSet = true;
    _webStyleTimeout?.cancel();
    setState(() => _ready = true);
    await _syncTraps();
    if (mounted) {
      await _syncSelection(
          centerTrap: firstStyle && widget.routeTarget == null);
    }
    if (mounted) await _updateGuidance();
    if (mounted && (firstStyle || _loadWebWhenReady)) _maybeLoadWebBackground();
  }

  Future<void> _onMapTap(math.Point<double> point, LatLng coordinates) async {
    if (!_ready) return;
    final controller = _controller;
    if (controller == null) return;
    final tap = ++_tapSequence;

    if (!_hiddenLayers.contains('trampas')) {
      final traps = await controller.queryRenderedFeaturesInRect(
        Rect.fromCenter(
            center: Offset(point.x, point.y), width: 22, height: 22),
        const ['trampas'],
        null,
      );
      if (!mounted || tap != _tapSequence) return;
      if (traps.isNotEmpty) {
        _notifyFeature('trampas', traps.first, 'tram_id', coordinates);
        return;
      }
    }

    for (final layer in ['lotes', 'predio']) {
      if (_hiddenLayers.contains(layer)) continue;
      final features = await controller.queryRenderedFeatures(
        point,
        [layer],
        null,
      );
      if (!mounted || tap != _tapSequence) return;
      if (features.isNotEmpty) {
        _notifyFeature(
          layer,
          features.first,
          layer == 'lotes' ? 'lote_id' : 'pred_id',
          coordinates,
        );
        return;
      }
    }
  }

  void _notifyFeature(
    String layer,
    Object? feature,
    String key,
    LatLng coordinates,
  ) {
    if (feature is! Map) return;
    final raw = feature['properties'];
    final properties =
        raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    widget.onFeatureTap(
      layer,
      properties,
      (properties[key] ?? feature['id'])?.toString(),
      coordinates,
    );
  }

  void _showLayers() {
    showModalBottomSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        child: StatefulBuilder(
          builder: (context, setSheetState) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final entry in _layerNames.entries)
                SwitchListTile(
                  title: Text(entry.value),
                  value: !_hiddenLayers.contains(entry.key),
                  onChanged: (visible) async {
                    if (visible) {
                      _hiddenLayers.remove(entry.key);
                    } else {
                      _hiddenLayers.add(entry.key);
                    }
                    setSheetState(() {});
                    await _controller?.setLayerVisibility(entry.key, visible);
                    if (mounted && widget.selection?.layer == entry.key) {
                      await _syncSelection();
                    }
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _fallbackView(String message) {
    return ColoredBox(
      color: const Color(0xFFF8F4F0),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: MapFloatingCard(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SoftIconCircle(icon: Icons.map_outlined),
                const SizedBox(height: 10),
                const Text('Mapa no disponible', style: AppText.h3),
                const SizedBox(height: 4),
                Text(message,
                    textAlign: TextAlign.center, style: AppText.secondary),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _animateCameraSafe(CameraUpdate update) async {
    try {
      await _controller?.animateCamera(update);
    } on PlatformException {
      // Ignora si el controlador no está listo o la vista nativa falló.
    } on MissingPluginException {
      // Plataforma sin soporte nativo de MapLibre.
    }
  }

  Future<void> _moveCameraSafe(CameraUpdate update) async {
    try {
      await _controller?.moveCamera(update);
    } on PlatformException {
      // El estilo puede estar recargando cuando llega la cámara inicial.
    } on MissingPluginException {
      // Plataforma sin soporte nativo de MapLibre.
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_supportsMapLibre) {
      return _fallbackView(
        'Este dispositivo no cuenta con visor cartográfico WebGL/MapLibre. '
        'Puedes continuar la inspección desde la lista de trampas o escaneando el código.',
      );
    }
    return FutureBuilder<({String style, bool hasBase})>(
      future: _style,
      builder: (context, snapshot) {
        if (snapshot.hasError || (snapshot.hasData && _bounds == null)) {
          return const Center(
            child: Text(
                'El paquete no contiene geometrías que se puedan mostrar.'),
          );
        }
        if (!snapshot.hasData) {
          return const ColoredBox(color: Color(0xFFF8F4F0));
        }

        final bounds = _bounds!;
        final center = LatLng(
          (bounds.southwest.latitude + bounds.northeast.latitude) / 2,
          (bounds.southwest.longitude + bounds.northeast.longitude) / 2,
        );
        late final Widget mapView;
        try {
          mapView = MapLibreMap(
            styleString: _webStyle ?? snapshot.data!.style,
            initialCameraPosition: CameraPosition(target: center, zoom: 15),
            compassEnabled: false,
            rotateGesturesEnabled: false,
            tiltGesturesEnabled: false,
            onMapCreated: (controller) => _controller = controller,
            onStyleLoadedCallback: _onStyleLoaded,
            onMapClick: _onMapTap,
            featureTapsTriggersMapClick: true,
          );
        } catch (_) {
          return _fallbackView(
            'No se pudo iniciar el visor cartográfico (WebGL no disponible). '
            'Puedes continuar la inspección escaneando o ingresando el código ICA.',
          );
        }
        return Stack(
          fit: StackFit.expand,
          children: [
            mapView,
            if (snapshot.data!.hasBase && _webStyle == null)
              Positioned(
                left: 12,
                top: 116,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: const Color(0xFFF5F3EB),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                      child: Text('© OpenStreetMap',
                          style: TextStyle(fontSize: 10)),
                    ),
                  ),
                ),
              ),
            if (_ready)
              Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: MapControls(
                    onZoomIn: () => _animateCameraSafe(CameraUpdate.zoomIn()),
                    onZoomOut: () => _animateCameraSafe(CameraUpdate.zoomOut()),
                    onLayers: _showLayers,
                    onBackground: _toggleBackground,
                    webBackground:
                        _webStyle != null || _loadingWebStyle && _preferWeb,
                    onLocate: _supportsLocation ? _locate : null,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
