import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vigilancia_durazno/data/app_services.dart';

import 'support/backend_de_prueba.dart';

/// GeoJSON del paquete de campo: se guarda al descargar y queda disponible sin red.
void main() {
  late BackendDePrueba prueba;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    prueba = BackendDePrueba()..conectarApp();
    prueba.paquetes['1'] =
        BackendDePrueba.paqueteDePrueba(version: 1, hash: 'a' * 64);
    AppServices.isOnline.value = true;
  });

  tearDown(() => AppServices.session.value = null);

  Future<void> iniciarSesion() async {
    final clave = prueba.crearCuenta(
        usuario: 'tec.a', nombre: 'Ana Pérez', rol: 'tecnico', id: 11);
    AppServices.session.value = await AppServices.auth
        .login(username: 'tec.a', password: clave, remember: false);
  }

  test('GeoJSON disponible sin red tras descargar', () async {
    await iniciarSesion();
    await AppServices.maps.downloadMap('1');

    prueba.sinRed = true;
    final mapa = await AppServices.maps.getMapaLocal('1');

    expect(mapa, isNotNull);
    expect(mapa!.predio.properties['nombre'], 'Predio de prueba');
    expect(mapa.lotes.features.single.properties['lote_id'], 'L-01');
    expect(mapa.lotes.features.single.geometry!['type'], 'Polygon');
    expect(mapa.trampas.features.single.properties['tram_codigo'], 'ICA-001');
    expect(mapa.celdas.features, isEmpty);
    final lotes = mapa.lotes.toGeoJson();
    expect(lotes['type'], 'FeatureCollection');
    final lote = (lotes['features'] as List).single as Map;
    expect(lote['type'], 'Feature');
    expect(lote['id'], 'L-01');
    expect(lote['geometry'], mapa.lotes.features.single.geometry);
    expect(lote['properties'], mapa.lotes.features.single.properties);
    expect(mapa.trampas.toGeoJson()['features'], hasLength(1));
    expect(mapa.celdas.toGeoJson()['features'], isEmpty);
  });

  test('sin paquete descargado no hay GeoJSON', () async {
    expect(await AppServices.maps.getMapaLocal('1'), isNull);
  });

  test('un mapa con forma inválida no se guarda', () async {
    await iniciarSesion();
    prueba.paquetes['1']!['mapa'] = {'lotes': 'no es una colección'};

    await expectLater(
        AppServices.maps.downloadMap('1'), throwsA(isA<TypeError>()));
    expect(await AppServices.maps.getMapaLocal('1'), isNull);
  });
}
