import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

import '../api/secure_store.dart';
import 'pending_store.dart';

/// Base local compartida. Cada modificación de un documento es una transacción.
class OfflineDatabase {
  OfflineDatabase({Future<String> Function()? path, SecureStore? secure})
      : _path = path ?? _appPath,
        _secure = secure ?? SecureStore();

  /// Base efímera para pruebas de repositorios sin plugins de plataforma.
  OfflineDatabase.memory()
      : _path = null,
        _secure = null;

  static final shared = OfflineDatabase();
  static const pending = 'sigat.pendientes.v1';
  static const lotSummaries = 'sigat.resumen_lote.v1';
  static const visitDetails = 'sigat.detalle_visita.v1';
  static const planningDetails = 'sigat.detalle_planificacion.v1';
  static const species = 'sigat.catalogo.especie_mosca.v1';
  static const lastSync = 'sigat.sync.ultima';
  // Solo se importa; el paquete nunca se consulta por esta clave sin dueño.
  static const _legacyPackage = 'sigat.paquete.v1.';
  static const _migrated = 'migration.shared_preferences.v1';
  static final _openingPaths = <String, Completer<void>>{};

  final Future<String> Function()? _path;
  final SecureStore? _secure;
  Future<Database>? _opening;
  Database? _memory;

  static Future<String> _appPath() async {
    final dir = await getApplicationSupportDirectory();
    return '${dir.path}${Platform.pathSeparator}sigat-offline.db';
  }

  Future<Database> _database() async {
    if (_path != null) return _opening ??= _open();
    return _memory ??= _openMemory();
  }

  static Database _openMemory() {
    final db = sqlite3.openInMemory();
    try {
      _initSchema(db);
      return db;
    } catch (_) {
      db.close();
      rethrow;
    }
  }

  static void _initSchema(Database db) {
    db.execute('PRAGMA temp_store = MEMORY');
    db.execute('CREATE TABLE IF NOT EXISTS offline '
        '(id TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL)');
  }

  Future<Database> _open() async {
    try {
      final path = await _path!();
      // La app accede a la base desde el isolate principal. Evita que dos
      // instancias comprueben al mismo tiempo que aún no existe el archivo.
      while (_openingPaths[path] != null) {
        await _openingPaths[path]!.future;
      }
      final opening = _openingPaths[path] = Completer<void>();
      try {
        return await _openFile(path);
      } finally {
        _openingPaths.remove(path);
        opening.complete();
      }
    } catch (error) {
      _opening = null;
      if (error is OfflineKeyMissing) rethrow;
      // Los detalles de SQLite pueden incluir SQL o datos; no se exponen.
      throw StateError('No se pudo abrir el almacenamiento local cifrado. '
          'Los datos anteriores se conservan.');
    }
  }

  Future<Database> _openFile(String path) async {
    Database? db;
    try {
      final key = await _secure!.offlineKey(create: !await File(path).exists());
      db = sqlite3.open(path);
      db.execute("PRAGMA cipher = 'chacha20'");
      if (db.select('PRAGMA cipher').firstOrNull?.values.first != 'chacha20') {
        throw StateError('No está disponible SQLite cifrado.');
      }
      // PRAGMA no admite parámetros; solo se interpola hexadecimal validado.
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(key)) {
        throw StateError('La clave local no está disponible.');
      }
      db.execute("PRAGMA key = '$key'");
      // Comprueba la clave antes de escribir.
      db.select('SELECT name FROM sqlite_master');
      db.execute('PRAGMA synchronous = FULL');
      _initSchema(db);
      await _importLegacy(db);
      return db;
    } catch (_) {
      db?.close();
      rethrow;
    }
  }

  static String _destination(String key, String value) {
    if (key != pending) return key;
    // Conserva exactamente el texto original de una cola inválida sin
    // bloquear la cola operativa ni los otros documentos de la migración.
    try {
      SqlitePendingStore.decode(value);
      return key;
    } on FormatException {
      return 'quarantine.$pending';
    } on TypeError {
      return 'quarantine.$pending';
    }
  }

  Future<void> _importLegacy(Database db) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final manifest = _transaction(db, () {
      final previous = _read(db, _migrated);
      if (previous != null) {
        return Map<String, String>.from(jsonDecode(previous) as Map);
      }
      final imported = <String, String>{};
      for (final key in prefs.getKeys()) {
        if (!const {pending, lotSummaries, visitDetails, lastSync, species}
                .contains(key) &&
            !key.startsWith(_legacyPackage) &&
            !key.startsWith('$pending.danado.')) {
          continue;
        }
        final value = prefs.getString(key)!;
        _write(db, _destination(key, value), value);
        imported[key] = _fingerprint(value);
      }
      _write(db, _migrated, jsonEncode(imported));
      return imported;
    });
    // Si la limpieza se interrumpió, elimina solo las versiones ya importadas.
    // Nunca toca un valor nuevo o cambiado (p. ej. después de volver a una versión anterior).
    for (final entry in manifest.entries) {
      final value = prefs.getString(entry.key);
      if (value == null || _fingerprint(value) != entry.value) continue;
      if (!await prefs.remove(entry.key)) {
        throw StateError('No se pudieron limpiar los datos heredados.');
      }
    }
  }

  static String _fingerprint(String value) =>
      sha256.convert(utf8.encode(value)).toString();

  Future<String?> read(String id) async => _read(await _database(), id);

  Future<void> update(String id, String? Function(String?) change) =>
      edit(id, (previous) => (change(previous), null));

  /// Lee, compara y aplica el resultado dentro de la misma transacción.
  Future<T> edit<T>(String id, (String?, T) Function(String?) change) async {
    final db = await _database();
    return _transaction(db, () {
      final previous = _read(db, id);
      final (next, result) = change(previous);
      if (next != previous) _write(db, id, next);
      return result;
    });
  }

  Future<void> close() async {
    _memory?.close();
    _memory = null;
    final db = await _opening;
    db?.close();
    _opening = null;
  }

  static String? _read(Database db, String id) => db.select(
          'SELECT value FROM offline WHERE id = ?', [id]).firstOrNull?['value']
      as String?;

  static void _write(Database db, String id, String? value) {
    if (value == null) {
      db.execute('DELETE FROM offline WHERE id = ?', [id]);
    } else {
      db.execute(
          'INSERT INTO offline (id, value) VALUES (?, ?) '
          'ON CONFLICT(id) DO UPDATE SET value = excluded.value',
          [id, value]);
    }
  }

  static T _transaction<T>(Database db, T Function() action) {
    db.execute('BEGIN IMMEDIATE');
    try {
      final result = action();
      db.execute('COMMIT');
      return result;
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }
}
