import 'dart:convert';

import '../models/mapa_predio.dart';
import '../models/paquete_campo.dart';
import 'offline_database.dart';
import 'record_owner.dart';

/// Paquete de campo guardado en el teléfono, con la versión y el hash con que se descargó.
class PaqueteLocal {
  const PaqueteLocal({
    required this.version,
    required this.hash,
    required this.etag,
    required this.guardadoEn,
    required this.contenido,
  });

  final int version;
  final String hash;

  /// Valor de `ETag` para `If-None-Match` (con comillas).
  final String etag;
  final DateTime guardadoEn;

  /// Respuesta de `/paquete-campo/contenido` tal como llegó, sin interpretar.
  final Map<String, dynamic> contenido;

  /// Capas del predio (predio, lotes, celdas y trampas) para MapLibre.
  MapaPredio get mapa =>
      MapaPredio.fromJson(Map<String, dynamic>.from(contenido['mapa'] as Map));

  /// ¿Esta copia sigue siendo la versión vigente que informa el servidor?
  bool coincide(PaqueteCampo info) =>
      info.vigente && info.version == version && info.hash == hash;
}

/// Un paquete por cuenta y predio. Nunca se lee la copia heredada sin dueño.
class PaqueteCampoStore {
  PaqueteCampoStore({OfflineDatabase? database})
      : _db = database ?? OfflineDatabase.shared;

  final OfflineDatabase _db;

  String _clave(String owner, String predioId) => 'paquete.v2.$owner.$predioId';

  Future<PaqueteLocal?> leer(String predioId, {String? owner}) async {
    final dueno = RecordOwner.paraLectura(owner);
    if (dueno == RecordOwner.ninguno) return null;
    final texto = await _db.read(_clave(dueno, predioId));
    if (texto == null || RecordOwner.paraLectura(dueno) != dueno) return null;
    try {
      final j = jsonDecode(texto) as Map<String, dynamic>;
      return PaqueteLocal(
        version: j['version'] as int,
        hash: j['hash'] as String,
        etag: j['etag'] as String,
        guardadoEn: DateTime.parse(j['guardado_en'] as String),
        contenido: Map<String, dynamic>.from(j['contenido'] as Map),
      );
    } catch (_) {
      // Una copia inválida no se usa y se reemplaza con la siguiente descarga.
      return null;
    }
  }

  Future<void> guardar(String predioId, PaqueteLocal paquete,
      {String? owner}) async {
    final dueno = _dueno(owner);
    await _db.update(_clave(dueno, predioId), (_) {
      RecordOwner.exigirMismoUsuario(dueno);
      return jsonEncode({
        'version': paquete.version,
        'hash': paquete.hash,
        'etag': paquete.etag,
        'guardado_en': paquete.guardadoEn.toIso8601String(),
        'contenido': paquete.contenido,
      });
    });
  }

  /// Una comprobación tardía solo puede invalidar la copia que leyó.
  Future<bool> borrarSiEs(String predioId, PaqueteLocal copia,
      {String? owner}) async {
    final dueno = _dueno(owner);
    var borrada = false;
    await _db.update(_clave(dueno, predioId), (texto) {
      RecordOwner.exigirMismoUsuario(dueno);
      if (texto == null) return null;
      final guardado = jsonDecode(texto);
      if (guardado is Map &&
          guardado['version'] == copia.version &&
          guardado['hash'] == copia.hash &&
          guardado['guardado_en'] == copia.guardadoEn.toIso8601String()) {
        borrada = true;
        return null;
      }
      return texto;
    });
    return borrada;
  }

  String _dueno(String? owner) => owner == null
      ? RecordOwner.requerido()
      : RecordOwner.exigirMismoUsuario(owner);
}
