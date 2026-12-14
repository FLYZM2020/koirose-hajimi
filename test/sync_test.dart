import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/model/favorite.dart';
import 'package:media_station/model/media_item.dart';
import 'package:media_station/services/favorites_store.dart';
import 'package:media_station/services/sync/sync_client.dart';
import 'package:media_station/services/sync/sync_crypto.dart';
import 'package:media_station/services/sync/sync_manager.dart';
import 'package:media_station/services/sync/sync_merge.dart';
import 'package:rose_ext/rose_ext.dart';

import 'fake_host.dart';

Favorite _fav(
  String key, {
  required String title,
  required int createdAt,
  int? updatedAt,
  int? deletedAt,
}) {
  final parts = key.split(':');
  return Favorite(
    key: key,
    platform: parts[0],
    type: parts[1],
    title: title,
    createdAt: createdAt,
    updatedAt: updatedAt ?? deletedAt ?? createdAt,
    deletedAt: deletedAt,
  );
}

void main() {
  group('M3-03 云同步：合并三规则、加解密往返、v1 向量、信封校验与冲突重试', () {
    test('合并三条规则与边界（含 deletedAt == createdAt 平手与键排序/大小写边界）', () {
      final local = <Favorite>[
        // 规则 1：两个墓碑 -> 较晚的赢（本地 5000 vs 云端 8000 -> 云端 8000 赢）
        _fav('netease:song:1', title: '', createdAt: 1000, deletedAt: 5000),
        // 规则 2a：墓碑严格更新（deletedAt 4000 > createdAt 3000 -> 墓碑赢）
        _fav('netease:song:2', title: '', createdAt: 1000, deletedAt: 4000),
        // 规则 2b：墓碑与记录时间戳相等（deletedAt 3000 == createdAt 3000 -> 记录赢！）
        _fav('netease:song:3', title: '', createdAt: 1000, deletedAt: 3000),
        // 规则 3：两条记录 -> createdAt 较早的赢（忽略 updatedAt）
        _fav('netease:song:4', title: '本地较晚', createdAt: 2000, updatedAt: 9999),
        // 大小写区分：BV1a 与 BV1A 视为不同键并按字典序排序
        _fav('bilibili:video:BV1a', title: '小写', createdAt: 1000),
      ];
      final remote = <Favorite>[
        _fav('netease:song:1', title: '', createdAt: 1000, deletedAt: 8000),
        _fav('netease:song:2', title: '被删记录', createdAt: 3000),
        _fav('netease:song:3', title: '平手记录胜出', createdAt: 3000),
        _fav('netease:song:4', title: '云端较早', createdAt: 1500, updatedAt: 1500),
        _fav('bilibili:video:BV1A', title: '大写', createdAt: 1000),
      ];

      final merged = SyncMerge.merge(local, remote);
      expect(
        merged.map((f) => f.key).toList(),
        <String>[
          'bilibili:video:BV1A',
          'bilibili:video:BV1a',
          'netease:song:1',
          'netease:song:2',
          'netease:song:3',
          'netease:song:4',
        ],
      );

      final byKey = {for (final f in merged) f.key: f};
      expect(byKey['netease:song:1']!.deletedAt, 8000);
      expect(byKey['netease:song:2']!.isDeleted, isTrue);
      expect(byKey['netease:song:2']!.deletedAt, 4000);
      expect(byKey['netease:song:3']!.isDeleted, isFalse);
      expect(byKey['netease:song:3']!.title, '平手记录胜出');
      expect(byKey['netease:song:4']!.title, '云端较早');
      expect(byKey['netease:song:4']!.createdAt, 1500);
    });

    test('v2 信封加解密往返、cached DEK 快速解密与严格信封校验', () async {
      final cryptoHost = FakeCryptoHost();
      final syncCrypto = SyncCrypto(cryptoHost);
      const uid = 'uid_12345';
      const nowMs = 1764892800000;
      final writer = syncCrypto.generateWriterId();
      expect(SyncCrypto.writerRegex.hasMatch(writer), isTrue);

      final records = <Favorite>[
        _fav('netease:song:186016', title: '晴天', createdAt: 1700000000000),
        _fav('netease:song:999', title: '', createdAt: 1000, deletedAt: 1700005000000),
      ];

      // 用 100000 次迭代加速离线测试（仍满足 >= 100000 校验下限）
      final keyMat = await syncCrypto.createKeyMaterial(
        uid: uid,
        passphrase: '我的同步口令-2026!',
        iterations: 100000,
      );
      final envelope = await syncCrypto.encryptEnvelope(
        uid: uid,
        records: records,
        keyMaterial: keyMat,
        writer: writer,
        updatedAt: nowMs,
      );

      // 字段结构与大小校验
      expect(envelope['v'], 2);
      expect(envelope['alg'], 'AES-GCM-256');
      expect(envelope['itemCount'], 1);
      final wrapped = envelope['wrapped'] as Map;
      expect(base64Decode(wrapped['iv'].toString()).length, 12);
      expect(base64Decode(wrapped['ct'].toString()).length, 48);

      // 口令解密往返
      final decByPass = await syncCrypto.decryptWithPassphrase(
        uid: uid,
        envelope: envelope,
        passphrase: '我的同步口令-2026!',
        nowMs: nowMs,
      );
      expect(decByPass.version, 2);
      expect(decByPass.needsReencryptToV2, isFalse);
      expect(decByPass.records.length, 2);
      expect(decByPass.records.first.title, '晴天');
      expect(decByPass.records.last.isDeleted, isTrue);

      // 本机 DEK 缓存直接解密
      final decByDek = await syncCrypto.decryptWithKeyMaterial(
        uid: uid,
        envelope: envelope,
        keyMaterial: decByPass.keyMaterial,
        nowMs: nowMs,
      );
      expect(decByDek.records.first.title, '晴天');

      // 错误口令抛 SyncWrongPassphraseException
      await expectLater(
        () => syncCrypto.decryptWithPassphrase(
          uid: uid,
          envelope: envelope,
          passphrase: '错误口令',
          nowMs: nowMs,
        ),
        throwsA(isA<SyncWrongPassphraseException>()),
      );

      // 信封严格校验：多余键、迭代次数不足、未来时间戳、非法 writer 均拒绝
      final extraKeyEnv = Map<String, Object?>.of(envelope)..['evil'] = 1;
      expect(
        () => SyncCrypto.validateEnvelope(extraKeyEnv, nowMs: nowMs),
        throwsA(isA<SyncEnvelopeFormatException>()),
      );

      final lowIterEnv = Map<String, Object?>.of(envelope)
        ..['kdf'] = {
          'alg': 'PBKDF2-SHA256',
          'iter': 99999,
          'salt': (envelope['kdf'] as Map)['salt'],
        };
      expect(
        () => SyncCrypto.validateEnvelope(lowIterEnv, nowMs: nowMs),
        throwsA(isA<SyncEnvelopeFormatException>()),
      );

      final futureEnv = Map<String, Object?>.of(envelope)
        ..['updatedAt'] = nowMs + 11 * 60 * 1000;
      expect(
        () => SyncCrypto.validateEnvelope(futureEnv, nowMs: nowMs),
        throwsA(isA<SyncEnvelopeFormatException>()),
      );

      final badWriterEnv = Map<String, Object?>.of(envelope)
        ..['writer'] = 'NOT-HEX-16-CHARS';
      expect(
        () => SyncCrypto.validateEnvelope(badWriterEnv, nowMs: nowMs),
        throwsA(isA<SyncEnvelopeFormatException>()),
      );
    });

    test('v1 真实规格旧信封向量解密并标记升级为 v2', () async {
      final cryptoHost = FakeCryptoHost();
      final syncCrypto = SyncCrypto(cryptoHost);
      const uid = 'uid_legacy';
      const passphrase = 'legacy-passphrase';
      const updatedAt = 1764892000000;
      const iter = 100000;

      // 使用固定向量构造一份标准 v1 信封（直接用 KEK 加密，无 wrapped，AAD = "<uid>|1|<updatedAt>"）
      final salt = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
      final iv = Uint8List.fromList(List<int>.generate(12, (i) => 0xA0 + i));
      final kek = await cryptoHost.pbkdf2Sha256(
        utf8.encode(passphrase),
        salt,
        iterations: iter,
        bits: 256,
      );
      final snapshot = SyncMerge.encodeSnapshot(
        <Favorite>[
          _fav('netease:song:42', title: '网页端旧收藏', createdAt: 1700000000000),
        ],
        updatedAt: updatedAt,
      );
      final ct = await cryptoHost.aesGcmEncrypt(
        kek,
        iv,
        utf8.encode(jsonEncode(snapshot)),
        aad: utf8.encode('$uid|1|$updatedAt'),
      );

      final v1Envelope = <String, Object?>{
        'v': 1,
        'alg': 'AES-GCM-256',
        'kdf': {
          'alg': 'PBKDF2-SHA256',
          'iter': iter,
          'salt': base64Encode(salt),
        },
        'iv': base64Encode(iv),
        'ct': base64Encode(ct),
        'updatedAt': updatedAt,
        'itemCount': 1,
        'writer': '0123456789abcdef',
      };

      final decrypted = await syncCrypto.decryptWithPassphrase(
        uid: uid,
        envelope: v1Envelope,
        passphrase: passphrase,
        nowMs: updatedAt + 1000,
      );
      expect(decrypted.version, 1);
      expect(decrypted.needsReencryptToV2, isTrue);
      expect(decrypted.records.length, 1);
      expect(decrypted.records.first.title, '网页端旧收藏');
    });

    test('口令错误绝不修改云端；PUT 409 重试一次成功，连续两次 409 提示并放弃', () async {
      final cryptoHost = FakeCryptoHost();
      final syncCrypto = SyncCrypto(cryptoHost);
      const uid = 'uid_sync_test';
      const nowMs = 1764892800000;

      // 预置一份云端 v2 信封（口令 right-pass）
      final remoteKey = await syncCrypto.createKeyMaterial(
        uid: uid,
        passphrase: 'right-pass',
        iterations: 100000,
      );
      final remoteRecord = _fav(
        'netease:song:200',
        title: '云端曲目',
        createdAt: 1700000000000,
      );
      Map<String, Object?>? cloudEnvelope = await syncCrypto.encryptEnvelope(
        uid: uid,
        records: <Favorite>[remoteRecord],
        keyMaterial: remoteKey,
        writer: 'abcdef0123456789',
        updatedAt: nowMs - 5000,
      );

      var putCalls = 0;
      var failPut409Remaining = 0;
      var deleteCalls = 0;
      var currentRev = 'rev-1';

      final net = FakeNetHost((method, url, headers, body, timeout) async {
        if (method == 'GET') {
          if (headers?['If-None-Match'] == currentRev && cloudEnvelope != null) {
            return NetResponse(status: 304, headers: {'etag': 'W/"$currentRev"'});
          }
          return NetResponse(
            status: 200,
            headers: {'etag': 'W/"$currentRev"'},
            text: jsonEncode({'snapshot': cloudEnvelope}),
          );
        }
        if (method == 'PUT') {
          putCalls++;
          if (failPut409Remaining > 0) {
            failPut409Remaining--;
            return NetResponse(
              status: 409,
              headers: const {},
              text: jsonEncode({'updatedAt': nowMs}),
            );
          }
          cloudEnvelope =
              (jsonDecode(body.toString()) as Map).cast<String, Object?>();
          currentRev = 'rev-${putCalls + 1}';
          return NetResponse(
            status: 200,
            headers: {'etag': '"$currentRev"'},
            text: jsonEncode({'updatedAt': nowMs + 1, 'rev': currentRev}),
          );
        }
        if (method == 'DELETE') {
          deleteCalls++;
          cloudEnvelope = null;
          return NetResponse(status: 200, headers: const {});
        }
        return NetResponse(status: 404, headers: const {});
      });

      final storage = FakeStorageHost();
      final ui = FakeUiHost();
      final settings = FakeRoseSettings();
      final favs = FavoritesStore(
        storage: storage,
        uidProvider: () => uid,
        writeDebounce: Duration.zero,
      );
      favs.add(
        const MediaItem(
          source: MediaSourceId.netease,
          kind: MediaItemKind.song,
          mediaId: '100',
          title: '本地曲目',
          durationSec: 200,
        ),
      );

      final manager = SyncManager(
        storage: storage,
        ui: ui,
        favoritesStore: favs,
        client: SyncClient(net: net),
        crypto: syncCrypto,
        settings: settings,
        kdfIterations: 100000,
        clock: () => DateTime.fromMillisecondsSinceEpoch(nowMs),
      );

      // 1) 口令错误：抛规范提示，绝不发起 PUT
      await expectLater(
        () => manager.previewEnable('wrong-pass'),
        throwsA(
          predicate<Object>(
            (e) =>
                e is SyncWrongPassphraseException &&
                e.toString() == '同步口令不正确，云端数据未被修改',
          ),
        ),
      );
      expect(putCalls, 0);

      // 2) 正确口令预览：云端 1 / 本地 1 / 合并后 2
      final preview = await manager.previewEnable('right-pass');
      expect(preview.previewText, '合并预览：云端 1 / 本地 1 / 合并后 2');

      // 3) 首次上传遭遇 1 次 409 -> 自动拉取合并并重试一次后成功
      failPut409Remaining = 1;
      final ok = await manager.confirmEnable(preview);
      expect(ok, isTrue);
      expect(putCalls, 2);
      expect(manager.enabled, isTrue);
      expect(favs.activeCount, 2);
      // 口令本身不出现在私有存储中，只存 DEK 材料
      final savedKeyJson = jsonEncode(storage.kv['sync.key.$uid']);
      expect(savedKeyJson, isNot(contains('right-pass')));

      // 4) 连续两次 409 -> 放弃本次同步并弹规范提示
      favs.add(
        const MediaItem(
          source: MediaSourceId.netease,
          kind: MediaItemKind.song,
          mediaId: '300',
          title: '新增曲目',
          durationSec: 180,
        ),
      );
      failPut409Remaining = 2;
      final retryFailed = await manager.syncNow(silent: false, forceUpload: true);
      expect(retryFailed, isFalse);
      expect(
        ui.toasts,
        contains('云端快照更新过于频繁，本次同步未完成，请稍后再试'),
      );

      // 5) 清空云端与忘记本机密钥
      await manager.clearCloud();
      expect(deleteCalls, 1);
      await manager.forgetLocalKey();
      expect(manager.enabled, isFalse);
      expect(storage.kv.containsKey('sync.key.$uid'), isFalse);

      manager.dispose();
      favs.dispose();
    });
  });
}
