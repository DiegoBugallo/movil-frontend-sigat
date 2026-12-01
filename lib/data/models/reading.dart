import 'dart:typed_data';

import 'photo_file.dart';

enum TrapCondition {
  buenEstado('En buen estado'),
  danada('Dañada'),
  caida('Caída'),
  sinAtrayente('Sin atrayente'),
  noEncontrada('No encontrada');

  const TrapCondition(this.label);
  final String label;

  int get dbCondId => this == buenEstado ? 1 : 2;
  bool get wasRead => this != noEncontrada;
}

/// Especie de mosca del catálogo oficial (`sigat.especie_mosca` / `GET /catalogos/especie_mosca`).
class FlySpecies {
  const FlySpecies({
    required this.id,
    required this.name,
    this.code,
    this.type = 'especie',
  });

  final int id;
  final String name;
  final int? code;
  final String type;

  bool get isNoCapture => type == 'sin_captura';
  bool get isFlyTaxon => type == 'especie' || type == 'genero_sin_especie';

  factory FlySpecies.fromApi(Map<String, dynamic> j) => FlySpecies(
        id: (j['id'] as num).toInt(),
        name: j['descripcion'] as String,
        code: (j['codigo'] as num?)?.toInt(),
        type: (j['atributos'] as Map?)?['espm_tipo'] as String? ?? 'especie',
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'descripcion': name,
        'codigo': code,
        'atributos': {'espm_tipo': type},
      };

  /// Opción por defecto cuando el diagnóstico queda pendiente o sin especificar (RN-015).
  static const unspecified = FlySpecies(
    id: 0,
    name: 'Sin especificar / Pendiente',
    type: 'pendiente',
  );

  /// Valores oficiales sembrados en `bd/sql/02_catalogos_basicos.sql` (respaldo sin red).
  static const List<FlySpecies> defaults = [
    FlySpecies(id: 1, name: 'Ceratitis capitata', code: 1, type: 'especie'),
    FlySpecies(
        id: 2, name: 'Anastrepha sp.', code: 56, type: 'genero_sin_especie'),
    FlySpecies(id: 3, name: 'No captura', code: 51, type: 'sin_captura'),
    FlySpecies(id: 4, name: 'No Tephritidae', code: 54, type: 'no_tephritidae'),
  ];

  @override
  bool operator ==(Object other) => other is FlySpecies && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// Fotografía de evidencia asociada a una lectura.
class Evidence {
  const Evidence({
    required this.id,
    required this.observation,
    required this.localPath,
    required this.mimeType,
    required this.sizeBytes,
    required this.capturedAt,
    this.bytes,
    this.readingId,
    this.trapId,
    this.lotId,
    this.userId,
    this.remoteRef,
    this.uploadStatus = UploadStatus.local,
    this.lat,
    this.lng,
  });

  final String id;
  final String observation;
  final String localPath;
  final String mimeType;
  final int sizeBytes;
  final DateTime capturedAt;
  final Uint8List? bytes;
  final String? readingId;
  final String? trapId;
  final String? lotId;
  final String? userId;
  final String? remoteRef;
  final UploadStatus uploadStatus;
  final double? lat;
  final double? lng;

  /// Crea una evidencia a partir de una foto ya validada.
  factory Evidence.fromPhoto(PhotoFile photo,
          {required String id, required String observation}) =>
      Evidence(
        id: id,
        observation: observation,
        localPath: photo.path,
        mimeType: photo.mimeType,
        sizeBytes: photo.sizeBytes,
        capturedAt: photo.pickedAt,
        bytes: photo.bytes,
      );

  /// Completa la relación con la lectura en el momento de guardar.
  Evidence attachTo(
          {required String readingId,
          required String trapId,
          required String lotId,
          String? userId}) =>
      Evidence(
        id: id,
        observation: observation,
        localPath: localPath,
        mimeType: mimeType,
        sizeBytes: sizeBytes,
        capturedAt: capturedAt,
        bytes: bytes,
        readingId: readingId,
        trapId: trapId,
        lotId: lotId,
        userId: userId,
        remoteRef: remoteRef,
        uploadStatus: uploadStatus,
        lat: lat,
        lng: lng,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'reading_id': readingId,
        'trap_id': trapId,
        'lot_id': lotId,
        'user_id': userId,
        'observation': observation,
        'local_path': localPath,
        'remote_ref': remoteRef,
        'mime_type': mimeType,
        'size_bytes': sizeBytes,
        'captured_at': capturedAt.toIso8601String(),
        'upload_status': uploadStatus.name,
        'lat': lat,
        'lng': lng,
      };

  factory Evidence.fromJson(Map<String, dynamic> j) => Evidence(
        id: j['id'] as String,
        observation: j['observation'] as String? ?? '',
        localPath: j['local_path'] as String? ?? '',
        mimeType: j['mime_type'] as String? ?? 'image/jpeg',
        sizeBytes: (j['size_bytes'] as num?)?.toInt() ?? 0,
        capturedAt: DateTime.parse(j['captured_at'] as String),
        readingId: j['reading_id'] as String?,
        trapId: j['trap_id'] as String?,
        lotId: j['lot_id'] as String?,
        userId: j['user_id'] as String?,
        remoteRef: j['remote_ref'] as String?,
        uploadStatus: UploadStatus.values.firstWhere(
            (s) => s.name == j['upload_status'],
            orElse: () => UploadStatus.local),
        lat: (j['lat'] as num?)?.toDouble(),
        lng: (j['lng'] as num?)?.toDouble(),
      );
}

/// Lectura de una trampa. Se guarda local primero y luego se sincroniza.
class Reading {
  const Reading({
    required this.id,
    required this.trapId,
    required this.trapLabel,
    required this.lotId,
    required this.observedAt,
    required this.specimens,
    required this.condition,
    this.speciesId,
    this.speciesName,
    this.visitId,
    this.bodyChangeDate,
    this.attractantChangeDate,
    this.observations,
    this.evidence = const [],
    this.synced = false,
  });

  final String id;
  final String trapId;
  final String trapLabel;
  final String lotId;
  final DateTime observedAt;
  final int specimens;
  final TrapCondition condition;
  final int? speciesId;
  final String? speciesName;
  final String? visitId;
  final DateTime? bodyChangeDate;
  final DateTime? attractantChangeDate;
  final String? observations;
  final List<Evidence> evidence;
  final bool synced;

  Reading copyWith({String? visitId}) => Reading(
        id: id,
        trapId: trapId,
        trapLabel: trapLabel,
        lotId: lotId,
        observedAt: observedAt,
        specimens: specimens,
        condition: condition,
        speciesId: speciesId,
        speciesName: speciesName,
        visitId: visitId ?? this.visitId,
        bodyChangeDate: bodyChangeDate,
        attractantChangeDate: attractantChangeDate,
        observations: observations,
        evidence: evidence,
        synced: synced,
      );

  bool get puedeDesglosarEspecie =>
      condition.wasRead && (speciesId ?? 0) > 0 && specimens > 0;

  bool get tieneEspecie => speciesId != null || speciesName != null;

  /// Datos de `lectura_trampa` dentro del sobre de sincronización por lote.
  Map<String, dynamic> toSyncDatos() => {
        'visi_id': visitId,
        'tram_id': int.parse(trapId),
        'lect_leida': condition.wasRead,
        'lect_especimenes': condition.wasRead ? specimens : null,
        'lect_justificacion':
            condition.wasRead ? null : (observations ?? 'Trampa no leída'),
        // El backend recibe el desglose por especie (`lect_especies`) y recalcula
        // `lect_especimenes` como la suma de los conteos (RF-012, Sprint 4).
        if (puedeDesglosarEspecie)
          'lect_especies': [
            {'espm_id': speciesId, 'lect_conteo': specimens}
          ],
        'cond_id': condition.dbCondId,
        'lect_fecha_cambio_cuerpo': _soloFecha(bodyChangeDate),
        'lect_fecha_cambio_atrayente': _soloFecha(attractantChangeDate),
        'lect_observaciones': observations,
      };

  Map<String, dynamic> toJson() => {
        'id': id,
        'trap_id': trapId,
        'trap_label': trapLabel,
        'lot_id': lotId,
        'observed_at': observedAt.toIso8601String(),
        'specimens': specimens,
        'condition': condition.name,
        if (speciesId != null) 'species_id': speciesId,
        if (speciesName != null) 'species_name': speciesName,
        'visit_id': visitId,
        'body_change_date': bodyChangeDate?.toIso8601String(),
        'attractant_change_date': attractantChangeDate?.toIso8601String(),
        'observations': observations,
        'evidence': evidence.map((e) => e.toJson()).toList(),
      };

  factory Reading.fromJson(Map<String, dynamic> j) {
    DateTime? fecha(dynamic v) =>
        v == null ? null : DateTime.parse(v as String);
    return Reading(
      id: j['id'] as String,
      trapId: j['trap_id'] as String,
      trapLabel: j['trap_label'] as String? ?? '',
      lotId: j['lot_id'] as String,
      observedAt: DateTime.parse(j['observed_at'] as String),
      specimens: (j['specimens'] as num?)?.toInt() ?? 0,
      condition: TrapCondition.values.firstWhere(
          (c) => c.name == j['condition'],
          orElse: () => TrapCondition.buenEstado),
      speciesId: (j['species_id'] as num?)?.toInt(),
      speciesName: j['species_name'] as String?,
      visitId: j['visit_id'] as String?,
      bodyChangeDate: fecha(j['body_change_date']),
      attractantChangeDate: fecha(j['attractant_change_date']),
      observations: j['observations'] as String?,
      evidence: [
        for (final e in (j['evidence'] as List? ?? const []))
          Evidence.fromJson(Map<String, dynamic>.from(e as Map)),
      ],
    );
  }
}

String? _soloFecha(DateTime? v) => v?.toIso8601String().substring(0, 10);
