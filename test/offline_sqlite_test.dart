import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:vigilancia_durazno/data/api/secure_store.dart';
import 'package:vigilancia_durazno/data/local/lot_summary_cache.dart';
import 'package:vigilancia_durazno/data/local/offline_database.dart';
import 'package:vigilancia_durazno/data/local/pending_store.dart';
import 'package:vigilancia_durazno/data/local/visit_detail_cache.dart';

import 'support/offline_database_de_prueba.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const cola = 'sigat.pendientes.v1';
  const lotes = 'sigat.resumen_lote.v1';
  const visitas = 'sigat.detalle_visita.v1';

  PendingRecord registro(String id, {String dueno = '5'}) => PendingRecord(
        id: id,
        ownerId: dueno,
        kind: PendingKind.lectura,
        label: 'Lectura aún no enviada',
        observedAt: DateTime.utc(2026, 11, 1),
        payload: {'trampa': 'T-1'},
        lastError: 'Sin conexión',
        lastAttemptAt: DateTime.utc(2026, 11, 2),
      );

  test('migra la cola sin perder datos ni mostrar registros de otra cuenta',
      () async {
    final original = registro('a');
    SharedPreferences.setMockInitialValues({
      cola: jsonEncode([original.toJson(), registro('b', dueno: '6').toJson()]),
    });
    final (db, _) = await baseOfflineDePrueba();
    final store = SqlitePendingStore(database: db);
    expect((await store.forOwner('5')).single.toJson(), original.toJson());
    expect((await store.forOwner('6')).single.id, 'b');
    expect(await store.forOwner('7'), isEmpty);
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.containsKey(cola), isFalse);
  });

  test('las escrituras concurrentes no pierden pendientes', () async {
    SharedPreferences.setMockInitialValues({});
    final (db, _) = await baseOfflineDePrueba();
    final store = SqlitePendingStore(database: db);
    await Future.wait([store.put(registro('a')), store.put(registro('b'))]);
    expect((await store.forOwner('5')).map((r) => r.id).toSet(), {'a', 'b'});
    await expectLater(store.put(registro('a', dueno: '6')), throwsStateError);
    expect((await store.forOwner('5')).map((r) => r.id).toSet(), {'a', 'b'});
    expect(await store.forOwner('6'), isEmpty);
  });

  test('migra ambas cachés con fecha y separación por cuenta', () async {
    final fecha = DateTime.utc(2026, 11, 1);
    String valor(String dato) => jsonEncode({
          '5|1': {
            'guardado_en': fecha.toIso8601String(),
            'datos': {'dato': dato},
          },
        });
    SharedPreferences.setMockInitialValues(
        {lotes: valor('lote'), visitas: valor('visita')});
    final (db, _) = await baseOfflineDePrueba();
    final lotCache = LotSummaryCache(database: db);
    final visitCache = VisitDetailCache(database: db);
    final lote = (await lotCache.read('5', '1'))!;
    final visita = (await visitCache.read('5', '1'))!;
    expect(lote.datos['dato'], 'lote');
    expect(visita.datos['dato'], 'visita');
    expect(lote.guardadoEn.toUtc(), fecha);
    expect(visita.guardadoEn.toUtc(), fecha);
    expect(await lotCache.read('6', '1'), isNull);
    expect(await visitCache.read('6', '1'), isNull);
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.getKeys(), isEmpty);
  });

  test('una cola dañada se conserva cifrada y no bloquea cachés ni escrituras',
      () async {
    const raw = '  {cola dañada ñ 🪤\n';
    final cached = jsonEncode({
      '5|1': {
        'guardado_en': DateTime.utc(2026, 11, 1).toIso8601String(),
        'datos': {'mtd': 0.8},
      },
    });
    SharedPreferences.setMockInitialValues({cola: raw, lotes: cached});
    final (db, file) = await baseOfflineDePrueba();
    final store = SqlitePendingStore(database: db);
    final cache = LotSummaryCache(database: db);
    expect((await cache.read('5', '1'))?.datos, {'mtd': 0.8});
    expect(await store.forOwner('5'), isEmpty);
    await store.put(registro('nuevo'));
    expect((await store.forOwner('5')).single.id, 'nuevo');
    await db.close();

    final nueva = OfflineDatabase(path: () async => file.path);
    addTearDown(nueva.close);
    expect(
        utf8.encode((await nueva.read('quarantine.$cola'))!), utf8.encode(raw));
    final bytes = await file.readAsBytes();
    expect(utf8.decode(bytes, allowMalformed: true), isNot(contains(raw)));
    final sinClave = sqlite3.open(file.path);
    try {
      expect(() => sinClave.select('SELECT name FROM sqlite_master'),
          throwsA(isA<SqliteException>()));
    } finally {
      sinClave.close();
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.getKeys(), isEmpty);
  });

  test('un fallo de migración revierte la importación y no limpia el origen',
      () async {
    final oldQueue = jsonEncode([registro('a').toJson()]);
    SharedPreferences.setMockInitialValues({cola: oldQueue, lotes: true});
    final (db, _) = await baseOfflineDePrueba();
    final store = SqlitePendingStore(database: db);
    await expectLater(store.forOwner('5'), throwsStateError);
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.getString(cola), oldQueue);
    expect(prefs.getBool(lotes), isTrue);

    // Otra instantánea válida permite comprobar que no quedó una fila parcial.
    SharedPreferences.setMockInitialValues({lotes: '{}'});
    expect(await store.forOwner('5'), isEmpty);
  });

  test('no limpia un valor legado distinto del que se importó', () async {
    final (db, file) = await baseOfflineDePrueba();
    final first = jsonEncode([registro('a').toJson()]);
    SharedPreferences.setMockInitialValues({cola: first});
    final store = SqlitePendingStore(database: db);
    expect((await store.forOwner('5')).single.id, 'a');
    await db.close();

    final later = jsonEncode([registro('b').toJson()]);
    SharedPreferences.setMockInitialValues({cola: later});
    final reopened = OfflineDatabase(path: () async => file.path);
    addTearDown(reopened.close);
    expect(
        (await SqlitePendingStore(database: reopened).forOwner('5')).single.id,
        'a');
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.getString(cola), later);
  });

  test('dos instancias comparten una sola primera apertura para crear la clave',
      () async {
    SharedPreferences.setMockInitialValues({});
    final (_, file) = await baseOfflineDePrueba();
    final secure = _CuentaCreaciones();
    final a = OfflineDatabase(path: () async => file.path, secure: secure);
    final b = OfflineDatabase(path: () async => file.path, secure: secure);
    addTearDown(a.close);
    addTearDown(b.close);
    final uno = SqlitePendingStore(database: a);
    final dos = SqlitePendingStore(database: b);
    await Future.wait([uno.put(registro('a')), dos.put(registro('b'))]);
    expect(secure.creaciones, 1);
    expect((await uno.forOwner('5')).map((r) => r.id).toSet(), {'a', 'b'});
    expect((await dos.forOwner('5')).map((r) => r.id).toSet(), {'a', 'b'});
  });

  test('el archivo no abre sin clave y la cola se conserva al reabrir',
      () async {
    final (db, file) = await baseOfflineDePrueba();
    final original = registro('a');
    final legacy = jsonEncode([original.toJson()]);
    SharedPreferences.setMockInitialValues({cola: legacy});
    final store = SqlitePendingStore(database: db);
    await store.put(registro('b'));
    await store.remove('a');
    await SecureStore().clearTokens();
    await db.close();

    final sinClave = sqlite3.open(file.path);
    try {
      expect(() => sinClave.select('SELECT name FROM sqlite_master'),
          throwsA(isA<SqliteException>()));
    } finally {
      sinClave.close();
    }
    final bytes = await file.readAsBytes();
    expect(ascii.decode(bytes.take(16).toList(), allowInvalid: true),
        isNot('SQLite format 3\u0000'));

    // Simula reinicio con un valor antiguo que no se alcanzó a limpiar.
    final prefs = await SharedPreferences.getInstance();
    expect(await prefs.setString(cola, legacy), isTrue);
    final reopened = OfflineDatabase(path: () async => file.path);
    addTearDown(reopened.close);
    expect(
        (await SqlitePendingStore(database: reopened).forOwner('5')).single.id,
        'b');
    await prefs.reload();
    expect(prefs.containsKey(cola), isFalse);
  });

  test('Android usa la clave nativa para migrar y reabrir incluso tras logout',
      () async {
    final (db, file) = await baseOfflineDePrueba();
    final legacy = jsonEncode([registro('a').toJson()]);
    SharedPreferences.setMockInitialValues({cola: legacy});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final random = Random.secure();
    final key = List.generate(32, (_) => random.nextInt(256))
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    final creates = <bool>[];
    const channel = MethodChannel('sigat/offline_key');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'getOfflineKey');
      creates.add(call.arguments as bool);
      return key;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    expect(
        (await SqlitePendingStore(database: db).forOwner('5')).single.id, 'a');
    expect((await SharedPreferences.getInstance()).containsKey(cola), isFalse);
    await SecureStore().clearTokens();
    await db.close();
    final reopened = OfflineDatabase(path: () async => file.path);
    addTearDown(reopened.close);
    expect(
        (await SqlitePendingStore(database: reopened).forOwner('5')).single.id,
        'a');
    expect(creates, [true, false]);
  });

  test('Android no inicia la migración sin almacenamiento durable de clave',
      () async {
    final (db, file) = await baseOfflineDePrueba();
    final legacy = jsonEncode([registro('a').toJson()]);
    SharedPreferences.setMockInitialValues({cola: legacy});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    await expectLater(
        SqlitePendingStore(database: db).forOwner('5'), throwsStateError);
    expect(await file.exists(), isFalse);
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.getKeys(), {cola});
    expect(prefs.getString(cola), legacy);
  });

  test('iOS: una copia restaurada sin clave se conserva y no admite escrituras',
      () async {
    final (db, file) = await baseOfflineDePrueba();
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    SharedPreferences.setMockInitialValues({});
    await SqlitePendingStore(database: db).put(registro('a'));
    await db.close();
    final restored = await file.copy('${file.path}.restored');
    final bytes = await file.readAsBytes();

    FlutterSecureStorage.setMockInitialValues({});
    final legacy = jsonEncode([registro('b').toJson()]);
    SharedPreferences.setMockInitialValues({cola: legacy});
    final reopened = OfflineDatabase(path: () async => restored.path);
    addTearDown(reopened.close);
    final store = SqlitePendingStore(database: reopened);
    final missingKey = throwsA(isA<StateError>().having(
      (error) => error.message,
      'mensaje',
      'Falta la clave de la base local. Los datos se conservan sin cambios; '
          'no se puede usar el almacenamiento sin conexión en este dispositivo.',
    ));
    await expectLater(store.forOwner('5'), missingKey);
    await expectLater(store.put(registro('nuevo')), missingKey);
    expect(await restored.readAsBytes(), bytes);
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.getKeys(), {cola});
    expect(prefs.getString(cola), legacy);
  });
}

class _CuentaCreaciones extends SecureStore {
  int creaciones = 0;

  @override
  Future<String> offlineKey({required bool create}) async {
    if (create) {
      creaciones++;
      // Amplía la ventana entre comprobar que no hay archivo y crear la clave.
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return super.offlineKey(create: create);
  }
}
