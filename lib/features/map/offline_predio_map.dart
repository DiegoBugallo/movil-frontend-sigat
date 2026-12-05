import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

class OfflinePredioMap extends StatefulWidget {
  const OfflinePredioMap({super.key});

  @override
  State<OfflinePredioMap> createState() => _OfflinePredioMapState();
}

class _OfflinePredioMapState extends State<OfflinePredioMap> {
  late final Future<String> _style;

  @override
  void initState() {
    super.initState();

    _style = rootBundle.loadString(
      'assets/maps/offline_style.json',
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String>(
      future: _style,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Center(
            child: Text('Error al cargar el mapa'),
          );
        }

        if (!snapshot.hasData) {
          return const ColoredBox(
            color: Color(0xFFEEF1EB),
          );
        }

        return MapLibreMap(
          styleString: snapshot.data!,
          initialCameraPosition: const CameraPosition(
            target: LatLng(7.378, -72.648),
            zoom: 15,
          ),
          myLocationEnabled: false,
          compassEnabled: false,
          rotateGesturesEnabled: false,
          tiltGesturesEnabled: false,
          zoomGesturesEnabled: true,
          scrollGesturesEnabled: true,
          onStyleLoadedCallback: () {
            debugPrint('SIGAT: estilo offline cargado');
          },
        );
      },
    );
  }
}
