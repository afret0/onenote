import 'dart:convert';

class SegRecord {
  const SegRecord({
    required this.table,
    required this.id,
    required this.deleted,
    required this.updatedAt,
    required this.deviceId,
    required this.payload,
  });

  final String table;
  final String id;
  final bool deleted;
  final int updatedAt;
  final String deviceId;
  final Map<String, dynamic> payload;

  String get key => '$table/$id';

  bool winsOver(SegRecord other) {
    if (updatedAt != other.updatedAt) {
      return updatedAt > other.updatedAt;
    }
    return deviceId.compareTo(other.deviceId) > 0;
  }

  Map<String, dynamic> toJson() => {
        'table': table,
        'id': id,
        'deleted': deleted,
        'updatedAt': updatedAt,
        'deviceId': deviceId,
        'payload': payload,
      };

  factory SegRecord.fromJson(Map<String, dynamic> json) => SegRecord(
        table: json['table'] as String,
        id: json['id'] as String,
        deleted: json['deleted'] as bool? ?? false,
        updatedAt: (json['updatedAt'] as num).toInt(),
        deviceId: json['deviceId'] as String,
        payload:
            (json['payload'] as Map?)?.cast<String, dynamic>() ?? const {},
      );
}

class SegHead {
  const SegHead({
    required this.latestSeq,
    this.baselineSeq = 0,
    this.compactAt = 0,
    this.headVer = 0,
  });

  final int latestSeq;
  final int baselineSeq;
  final int compactAt;
  final int headVer;

  Map<String, dynamic> toJson() => {
        'v': 2,
        'latestSeq': latestSeq,
        'baselineSeq': baselineSeq,
        'compactAt': compactAt,
        'headVer': headVer,
      };

  factory SegHead.fromJson(Map<String, dynamic> json) => SegHead(
        latestSeq: (json['latestSeq'] as num).toInt(),
        baselineSeq: (json['baselineSeq'] as num?)?.toInt() ?? 0,
        compactAt: (json['compactAt'] as num?)?.toInt() ?? 0,
        headVer: (json['headVer'] as num?)?.toInt() ?? 0,
      );
}

class SegLayout {
  static const String devicesRoot = 'devices';
  static const String blobsRoot = 'blobs';
  static const String metaTable = 'meta';

  static String blobKey(String id) => '$blobsRoot/$id';

  static String headKey(String deviceId) => '$devicesRoot/$deviceId/head.json';

  static String segmentKey(String deviceId, int seq) =>
      '$devicesRoot/$deviceId/seg-${_pad(seq)}.jsonl';

  static String baselineKey(String deviceId, int seq) =>
      '$devicesRoot/$deviceId/baseline-${_pad(seq)}.json';

  static String deviceRoot(String deviceId) => '$devicesRoot/$deviceId/';

  static String _pad(int seq) => seq.toString().padLeft(12, '0');

  static String encodeHead(SegHead head) => jsonEncode(head.toJson());

  static SegHead decodeHead(String body) =>
      SegHead.fromJson((jsonDecode(body) as Map).cast<String, dynamic>());

  static String encodeSegment(List<SegRecord> records) =>
      '${records.map((r) => jsonEncode(r.toJson())).join('\n')}\n';

  static List<SegRecord> decodeSegment(String body) => body
      .split('\n')
      .where((line) => line.trim().isNotEmpty)
      .map((line) =>
          SegRecord.fromJson((jsonDecode(line) as Map).cast<String, dynamic>()))
      .toList();

  static String encodeBaseline(List<SegRecord> records, int at) => jsonEncode({
        'v': 2,
        'at': at,
        'records': records.map((r) => r.toJson()).toList(),
      });

  static List<SegRecord> decodeBaseline(String body) =>
      ((jsonDecode(body) as Map)['records'] as List)
          .map((r) => SegRecord.fromJson((r as Map).cast<String, dynamic>()))
          .toList();
}

class SyncAbort implements Exception {
  const SyncAbort();
}

String canonicalJson(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((k) => '$k').toList()..sort();
    return '{${keys.map((k) => '${jsonEncode(k)}:${canonicalJson(value[k])}').join(',')}}';
  }
  if (value is List) {
    return '[${value.map(canonicalJson).join(',')}]';
  }
  return jsonEncode(value);
}

Map<String, dynamic> stripVolatilePayload(Map<String, dynamic> payload) =>
    Map<String, dynamic>.from(payload)
      ..remove('deviceId')
      ..remove('deviceName');

bool sameSegPayload(SegRecord a, SegRecord b) =>
    a.table == b.table &&
    a.id == b.id &&
    a.deleted == b.deleted &&
    a.updatedAt == b.updatedAt &&
    canonicalJson(stripVolatilePayload(a.payload)) ==
        canonicalJson(stripVolatilePayload(b.payload));