import 'dart:convert';
import 'dart:typed_data';

import 'package:rose_ext/rose_ext.dart';

import '../../l10n.dart';
import '../../model/favorite.dart';
import 'sync_merge.dart';

/// 同步口令错误或 GCM 校验失败异常（绝不修改云端数据）。
class SyncWrongPassphraseException implements Exception {
  SyncWrongPassphraseException([String? message])
      : message = message ?? MediaStationL10n.t('同步口令不正确，云端数据未被修改');

  final String message;

  @override
  String toString() => message;
}

/// 云端信封格式校验失败异常。
class SyncEnvelopeFormatException implements Exception {
  const SyncEnvelopeFormatException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 缓存在扩展私有存储 `sync.key.<uid>` 中的本机加密材料（不含口令本身）。
class SyncKeyMaterial {
  const SyncKeyMaterial({
    required this.dek,
    required this.salt,
    required this.iter,
    required this.wrappedIv,
    required this.wrappedCt,
  });

  final Uint8List dek;
  final Uint8List salt;
  final int iter;
  final Uint8List wrappedIv;
  final Uint8List wrappedCt;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'dek': base64Encode(dek),
      'salt': base64Encode(salt),
      'iter': iter,
      'wrapped': <String, Object?>{
        'iv': base64Encode(wrappedIv),
        'ct': base64Encode(wrappedCt),
      },
    };
  }

  static SyncKeyMaterial? fromJson(Map<String, Object?> json) {
    try {
      final dek = base64Decode((json['dek'] ?? '').toString());
      final salt = base64Decode((json['salt'] ?? '').toString());
      final iter = _asInt(json['iter']);
      final wrapped = json['wrapped'];
      if (wrapped is! Map) return null;
      final wrappedIv = base64Decode((wrapped['iv'] ?? '').toString());
      final wrappedCt = base64Decode((wrapped['ct'] ?? '').toString());
      if (dek.length != 32 ||
          salt.length != 32 ||
          iter == null ||
          iter < SyncCrypto.minIterations ||
          wrappedIv.length != 12 ||
          wrappedCt.length != 48) {
        return null;
      }
      return SyncKeyMaterial(
        dek: Uint8List.fromList(dek),
        salt: Uint8List.fromList(salt),
        iter: iter,
        wrappedIv: Uint8List.fromList(wrappedIv),
        wrappedCt: Uint8List.fromList(wrappedCt),
      );
    } catch (_) {
      return null;
    }
  }

  static int? _asInt(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }
}

/// 解密后的云端收藏载荷。
class DecryptedSyncPayload {
  const DecryptedSyncPayload({
    required this.records,
    required this.updatedAt,
    required this.version,
    required this.needsReencryptToV2,
    required this.keyMaterial,
  });

  final List<Favorite> records;
  final int updatedAt;
  final int version;
  final bool needsReencryptToV2;
  final SyncKeyMaterial keyMaterial;
}

/// 云同步端到端加密与信封校验（严格对齐 07-media-station.md §5.10）。
///
/// 全部密码学运算均走 `host.crypto`，支持 v2 完整读写与 v1 旧信封解密并升级至 v2。
class SyncCrypto {
  SyncCrypto(this.crypto);

  static const int defaultIterations = 310000;
  static const int minIterations = 100000;
  static const int maxFutureSkewMs = 10 * 60 * 1000;
  static final RegExp writerRegex = RegExp(r'^[0-9a-f]{16}$');

  static const Set<String> _v2Keys = <String>{
    'v',
    'alg',
    'kdf',
    'wrapped',
    'iv',
    'ct',
    'updatedAt',
    'itemCount',
    'writer',
  };
  static const Set<String> _kdfKeys = <String>{'alg', 'iter', 'salt'};
  static const Set<String> _wrappedKeys = <String>{'iv', 'ct'};

  final CryptoHost crypto;

  /// 随机生成 8 字节并编码为 16 位小写十六进制设备标识 `writer`。
  String generateWriterId() {
    final bytes = crypto.randomBytes(8);
    final buf = StringBuffer();
    for (var i = 0; i < bytes.length; i++) {
      final hex = bytes[i].toRadixString(16);
      if (hex.length < 2) buf.write('0');
      buf.write(hex);
    }
    return buf.toString();
  }

  /// 从口令与新生成的盐/DEK 构造一份 v2 密钥材料。
  Future<SyncKeyMaterial> createKeyMaterial({
    required String uid,
    required String passphrase,
    int iterations = defaultIterations,
  }) async {
    final iter = iterations < minIterations ? minIterations : iterations;
    final salt = crypto.randomBytes(32);
    final kek = await crypto.pbkdf2Sha256(
      utf8.encode(passphrase),
      salt,
      iterations: iter,
      bits: 256,
    );
    final dek = crypto.randomBytes(32);
    final wrappedIv = crypto.randomBytes(12);
    final wrappedCt = await crypto.aesGcmEncrypt(
      kek,
      wrappedIv,
      dek,
      aad: utf8.encode('$uid|2|dek'),
    );
    return SyncKeyMaterial(
      dek: dek,
      salt: salt,
      iter: iter,
      wrappedIv: wrappedIv,
      wrappedCt: wrappedCt,
    );
  }

  /// 使用已缓存或新建的 [SyncKeyMaterial] 加密快照为 v2 信封。
  Future<Map<String, Object?>> encryptEnvelope({
    required String uid,
    required List<Favorite> records,
    required SyncKeyMaterial keyMaterial,
    required String writer,
    required int updatedAt,
  }) async {
    if (!writerRegex.hasMatch(writer)) {
      throw SyncEnvelopeFormatException(MediaStationL10n.t('writer 设备标识格式非法'));
    }
    final snapshot = SyncMerge.encodeSnapshot(records, updatedAt: updatedAt);
    final plaintext = utf8.encode(jsonEncode(snapshot));
    final iv = crypto.randomBytes(12);
    final ct = await crypto.aesGcmEncrypt(
      keyMaterial.dek,
      iv,
      plaintext,
      aad: utf8.encode('$uid|2|$updatedAt'),
    );
    return <String, Object?>{
      'v': 2,
      'alg': 'AES-GCM-256',
      'kdf': <String, Object?>{
        'alg': 'PBKDF2-SHA256',
        'iter': keyMaterial.iter,
        'salt': base64Encode(keyMaterial.salt),
      },
      'wrapped': <String, Object?>{
        'iv': base64Encode(keyMaterial.wrappedIv),
        'ct': base64Encode(keyMaterial.wrappedCt),
      },
      'iv': base64Encode(iv),
      'ct': base64Encode(ct),
      'updatedAt': updatedAt,
      'itemCount': SyncMerge.countActive(records),
      'writer': writer,
    };
  }

  /// 严格校验云端信封的结构、字段集合、迭代次数、时间戳与 writer 格式。
  static void validateEnvelope(
    Map<String, Object?> envelope, {
    required int nowMs,
  }) {
    final v = _asInt(envelope['v']);
    if (v != 1 && v != 2) {
      throw SyncEnvelopeFormatException(
        MediaStationL10n.trf(
          '不支持的信封版本：{v}',
          <String, String>{'v': '$v'},
        ),
      );
    }

    if (v == 2) {
      if (!_sameKeySet(envelope.keys, _v2Keys)) {
        throw SyncEnvelopeFormatException(
          MediaStationL10n.t('v2 信封键集合不符合规格'),
        );
      }
      final writer = (envelope['writer'] ?? '').toString();
      if (!writerRegex.hasMatch(writer)) {
        throw SyncEnvelopeFormatException(MediaStationL10n.t('信封 writer 格式非法'));
      }
    } else {
      final writer = envelope['writer'];
      if (writer != null && !writerRegex.hasMatch(writer.toString())) {
        throw SyncEnvelopeFormatException(MediaStationL10n.t('信封 writer 格式非法'));
      }
    }

    if (envelope['alg'] != 'AES-GCM-256') {
      throw SyncEnvelopeFormatException(MediaStationL10n.t('信封加密算法不受支持'));
    }

    final kdf = envelope['kdf'];
    if (kdf is! Map) {
      throw SyncEnvelopeFormatException(MediaStationL10n.t('信封缺少 kdf 字段'));
    }
    if (v == 2 && !_sameKeySet(kdf.keys.map((Object? k) => '$k'), _kdfKeys)) {
      throw SyncEnvelopeFormatException(MediaStationL10n.t('kdf 键集合不符合规格'));
    }
    if (kdf['alg'] != 'PBKDF2-SHA256') {
      throw SyncEnvelopeFormatException(MediaStationL10n.t('信封 KDF 算法不受支持'));
    }
    final iter = _asInt(kdf['iter']);
    if (iter == null || iter < minIterations) {
      throw SyncEnvelopeFormatException(
        MediaStationL10n.t('KDF 迭代次数低于安全下限 100000'),
      );
    }
    final salt = _decodeBase64Strict(kdf['salt'], expectedLen: 32, name: 'salt');
    if (salt.length != 32) {
      throw SyncEnvelopeFormatException(
        MediaStationL10n.t('salt 长度必须为 32 字节'),
      );
    }

    if (v == 2) {
      final wrapped = envelope['wrapped'];
      if (wrapped is! Map ||
          !_sameKeySet(wrapped.keys.map((Object? k) => '$k'), _wrappedKeys)) {
        throw SyncEnvelopeFormatException(
          MediaStationL10n.t('wrapped 键集合不符合规格'),
        );
      }
      _decodeBase64Strict(wrapped['iv'], expectedLen: 12, name: 'wrapped.iv');
      _decodeBase64Strict(wrapped['ct'], expectedLen: 48, name: 'wrapped.ct');
    }

    _decodeBase64Strict(envelope['iv'], expectedLen: 12, name: 'iv');
    final ct = _decodeBase64Strict(envelope['ct'], name: 'ct');
    if (ct.length < 16) {
      throw SyncEnvelopeFormatException(MediaStationL10n.t('密文长度不足'));
    }

    final updatedAt = _asInt(envelope['updatedAt']);
    if (updatedAt == null || updatedAt < 0) {
      throw SyncEnvelopeFormatException(MediaStationL10n.t('updatedAt 非法'));
    }
    if (updatedAt > nowMs + maxFutureSkewMs) {
      throw SyncEnvelopeFormatException(
        MediaStationL10n.t('信封时间戳超出未来 10 分钟限制'),
      );
    }

    final itemCount = _asInt(envelope['itemCount']);
    if (v == 2 && (itemCount == null || itemCount < 0)) {
      throw SyncEnvelopeFormatException(MediaStationL10n.t('itemCount 非法'));
    }
  }

  /// 使用用户口令解密 v2 或 v1 信封（GCM 验证失败时抛出 [SyncWrongPassphraseException]）。
  Future<DecryptedSyncPayload> decryptWithPassphrase({
    required String uid,
    required Map<String, Object?> envelope,
    required String passphrase,
    required int nowMs,
  }) async {
    validateEnvelope(envelope, nowMs: nowMs);
    final v = _asInt(envelope['v'])!;
    final kdf = envelope['kdf'] as Map;
    final iter = _asInt(kdf['iter'])!;
    final salt = base64Decode(kdf['salt'].toString());
    final iv = base64Decode(envelope['iv'].toString());
    final ct = base64Decode(envelope['ct'].toString());
    final updatedAt = _asInt(envelope['updatedAt'])!;

    final kek = await crypto.pbkdf2Sha256(
      utf8.encode(passphrase),
      salt,
      iterations: iter,
      bits: 256,
    );

    if (v == 1) {
      Uint8List plain;
      try {
        plain = await crypto.aesGcmDecrypt(
          kek,
          iv,
          ct,
          aad: utf8.encode('$uid|1|$updatedAt'),
        );
      } catch (_) {
        throw SyncWrongPassphraseException();
      }
      final records = _parsePlaintextRecords(plain);
      final upgradedKey = await createKeyMaterial(
        uid: uid,
        passphrase: passphrase,
        iterations: defaultIterations,
      );
      return DecryptedSyncPayload(
        records: records,
        updatedAt: updatedAt,
        version: 1,
        needsReencryptToV2: true,
        keyMaterial: upgradedKey,
      );
    }

    // v2：先用 KEK 解包 DEK，再用 DEK 解密快照
    final wrapped = envelope['wrapped'] as Map;
    final wrappedIv = base64Decode(wrapped['iv'].toString());
    final wrappedCt = base64Decode(wrapped['ct'].toString());

    Uint8List dek;
    Uint8List plain;
    try {
      dek = await crypto.aesGcmDecrypt(
        kek,
        wrappedIv,
        wrappedCt,
        aad: utf8.encode('$uid|2|dek'),
      );
      plain = await crypto.aesGcmDecrypt(
        dek,
        iv,
        ct,
        aad: utf8.encode('$uid|2|$updatedAt'),
      );
    } catch (_) {
      throw SyncWrongPassphraseException();
    }

    final records = _parsePlaintextRecords(plain);
    return DecryptedSyncPayload(
      records: records,
      updatedAt: updatedAt,
      version: 2,
      needsReencryptToV2: false,
      keyMaterial: SyncKeyMaterial(
        dek: Uint8List.fromList(dek),
        salt: Uint8List.fromList(salt),
        iter: iter,
        wrappedIv: Uint8List.fromList(wrappedIv),
        wrappedCt: Uint8List.fromList(wrappedCt),
      ),
    );
  }

  /// 使用已缓存的本机 DEK 直接解密 v2 信封（无需口令与 PBKDF2）。
  Future<DecryptedSyncPayload> decryptWithKeyMaterial({
    required String uid,
    required Map<String, Object?> envelope,
    required SyncKeyMaterial keyMaterial,
    required int nowMs,
  }) async {
    validateEnvelope(envelope, nowMs: nowMs);
    final v = _asInt(envelope['v'])!;
    if (v != 2) {
      throw SyncWrongPassphraseException(
        MediaStationL10n.t('检测到旧版加密快照，请重新输入同步口令'),
      );
    }
    final iv = base64Decode(envelope['iv'].toString());
    final ct = base64Decode(envelope['ct'].toString());
    final updatedAt = _asInt(envelope['updatedAt'])!;

    Uint8List plain;
    try {
      plain = await crypto.aesGcmDecrypt(
        keyMaterial.dek,
        iv,
        ct,
        aad: utf8.encode('$uid|2|$updatedAt'),
      );
    } catch (_) {
      throw SyncWrongPassphraseException(
        MediaStationL10n.t('同步口令或密钥已变更，请重新开启同步'),
      );
    }

    return DecryptedSyncPayload(
      records: _parsePlaintextRecords(plain),
      updatedAt: updatedAt,
      version: 2,
      needsReencryptToV2: false,
      keyMaterial: keyMaterial,
    );
  }

  static List<Favorite> _parsePlaintextRecords(Uint8List plain) {
    final decoded = jsonDecode(utf8.decode(plain));
    if (decoded is! Map) {
      throw SyncEnvelopeFormatException(MediaStationL10n.t('解密后的快照格式不正确'));
    }
    final map = <String, Object?>{};
    decoded.forEach((Object? k, Object? v) {
      if (k != null) map[k.toString()] = v;
    });
    return SyncMerge.decodeSnapshot(map);
  }

  static Uint8List _decodeBase64Strict(
    Object? raw, {
    int? expectedLen,
    required String name,
  }) {
    if (raw is! String || raw.isEmpty) {
      throw SyncEnvelopeFormatException(
        MediaStationL10n.trf(
          '字段 {name} 缺失',
          <String, String>{'name': name},
        ),
      );
    }
    try {
      final bytes = base64Decode(raw);
      if (expectedLen != null && bytes.length != expectedLen) {
        throw SyncEnvelopeFormatException(
          MediaStationL10n.trf(
            '字段 {name} 长度必须为 {len} 字节',
            <String, String>{'name': name, 'len': '$expectedLen'},
          ),
        );
      }
      return Uint8List.fromList(bytes);
    } catch (e) {
      if (e is SyncEnvelopeFormatException) rethrow;
      throw SyncEnvelopeFormatException(
        MediaStationL10n.trf(
          '字段 {name} 不是合法的 Base64',
          <String, String>{'name': name},
        ),
      );
    }
  }

  static bool _sameKeySet(Iterable<String> actual, Set<String> expected) {
    final actualSet = actual.toSet();
    if (actualSet.length != expected.length) return false;
    for (final k in expected) {
      if (!actualSet.contains(k)) return false;
    }
    return true;
  }

  static int? _asInt(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }
}
