import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vigilancia_durazno/data/local/offline_database.dart';
import 'package:vigilancia_durazno/data/local/pending_store.dart';

import 'support/offline_database_de_prueba.dart';

/// La cola de pendientes sobrevive a cerrar la app (SQLite cifrado).
void main() {
  PendingRecord registro(String id, {String owner = '5'}) => PendingRecord(
        id: id,
        ownerId: owner,
        kind: PendingKind.lectura,
        label: 'ICA-001 · 2 moscas',
        observedAt: DateTime(2026, 10, 29, 8),
        payload: {'id': id, 'trap_id': '1'},
        lotId: '10',
      );

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('lo guardado se lee desde otra instancia (como al reabrir la app)',
      () async {
    final (db, file) = await baseOfflineDePrueba();
    await SqlitePendingStore(database: db).put(registro('a'));
    final revision = (await SqlitePendingStore(database: db).forOwner('5'))
        .single
        .toJson()['revision'];
    await db.close();
    final reopened = OfflineDatabase(path: () async => file.path);
    addTearDown(reopened.close);
    final leidos = await SqlitePendingStore(database: reopened).forOwner('5');
    expect(leidos.single.toJson()['revision'], revision);
    expect(leidos.single.id, 'a');
    expect(leidos.single.kind, PendingKind.lectura);
    expect(leidos.single.payload['trap_id'], '1');
  });

  test('reemplaza por id y solo se quita explícitamente', () async {
    final (db, _) = await baseOfflineDePrueba();
    final s = SqlitePendingStore(database: db);
    await s.put(registro('a'));
    await s.put(registro('a').withError('Sin conexión.'));
    expect((await s.forOwner('5')).single.lastError, 'Sin conexión.');
    await s.remove('a');
    expect(await s.forOwner('5'), isEmpty);
  });

  for (final persistente in [false, true]) {
    group(persistente ? 'SQLite cifrado' : 'Memoria', () {
      late PendingStore cola;
      late PendingStore sincronizacion;

      setUp(() async {
        if (persistente) {
          final (db, file) = await baseOfflineDePrueba();
          final other = OfflineDatabase(path: () async => file.path);
          addTearDown(other.close);
          cola = SqlitePendingStore(database: db);
          sincronizacion = SqlitePendingStore(database: other);
        } else {
          cola = sincronizacion = InMemoryPendingStore();
        }
      });

      test('una respuesta vieja no toca una captura nueva con el mismo id',
          () async {
        await cola.put(registro('a'));
        final vieja = (await sincronizacion.forOwner('5')).single;
        await cola.put(registro('a'));

        expect(await sincronizacion.applySyncResult(vieja, error: 'Tardío'),
            isFalse);
        expect(await sincronizacion.applySyncResult(vieja), isFalse);
        final nueva = (await cola.forOwner('5')).single;
        expect(nueva.id, 'a');
        expect(nueva.lastError, isNull);
        expect(nueva.lastAttemptAt, isNull);
      });

      test('la captura vigente recibe el error y se quita al confirmarse',
          () async {
        await cola.put(registro('a'));
        final vigente = (await sincronizacion.forOwner('5')).single;
        expect(await sincronizacion.applySyncResult(vigente, error: 'Revisar'),
            isTrue);
        final conError = (await cola.forOwner('5')).single;
        expect(conError.lastError, 'Revisar');
        expect(conError.lastAttemptAt, isNotNull);
        expect(conError.payload, vigente.payload);
        expect(await sincronizacion.applySyncResult(vigente), isTrue);
        expect(await sincronizacion.applySyncResult(vigente, error: 'Tardío'),
            isFalse);
        expect(await cola.forOwner('5'), isEmpty);
      });

      test('una escritura concurrente no pierde capturas de otra operación',
          () async {
        await cola.put(registro('a'));
        final captura = (await sincronizacion.forOwner('5')).single;
        final respuesta =
            sincronizacion.applySyncResult(captura, error: 'Revisar');
        final guardado = cola.put(registro('b'));
        expect(await respuesta, isTrue);
        await guardado;
        final pendientes = {for (final p in await cola.forOwner('5')) p.id: p};
        expect(pendientes.keys, unorderedEquals(['a', 'b']));
        expect(pendientes['a']?.lastError, 'Revisar');
        expect(pendientes['b']?.lastError, isNull);
      });
    });
  }

  test('un valor dañado no bloquea la app y se conserva aparte', () async {
    SharedPreferences.setMockInitialValues(
        {'sigat.pendientes.v1': '{no es json'});
    final (db, _) = await baseOfflineDePrueba();
    expect(await SqlitePendingStore(database: db).forOwner('5'), isEmpty);
    expect(await db.read('quarantine.sigat.pendientes.v1'), '{no es json');
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.getKeys(), isEmpty);
  });
}
