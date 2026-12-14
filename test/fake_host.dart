import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as dart_crypto;
import 'package:cryptography/cryptography.dart' as cg;
import 'package:flutter/widgets.dart';
import 'package:rose_ext/rose_ext.dart';

typedef NetHandler = Future<NetResponse> Function(
  String method,
  Uri url,
  Map<String, String>? headers,
  Object? body,
  Duration? timeout,
);

/// 供 `extensions/media_station/test/` 复用的离线假 `RoseHost` 套件。
final class FakeCryptoHost implements CryptoHost {
  FakeCryptoHost({Random? random}) : _random = random ?? Random(42);

  final Random _random;

  @override
  Uint8List randomBytes(int length) {
    final out = Uint8List(length);
    for (var i = 0; i < length; i++) {
      out[i] = _random.nextInt(256);
    }
    return out;
  }

  @override
  String md5Hex(List<int> data) => dart_crypto.md5.convert(data).toString();

  @override
  String sha256Hex(List<int> data) =>
      dart_crypto.sha256.convert(data).toString();

  @override
  Uint8List hmacSha256(List<int> key, List<int> data) =>
      Uint8List.fromList(dart_crypto.Hmac(dart_crypto.sha256, key).convert(data).bytes);

  @override
  Future<Uint8List> pbkdf2Sha256(
    List<int> password,
    List<int> salt, {
    required int iterations,
    required int bits,
  }) async {
    final algo = cg.Pbkdf2(
      macAlgorithm: cg.Hmac.sha256(),
      iterations: iterations,
      bits: bits,
    );
    final key = await algo.deriveKey(
      secretKey: cg.SecretKey(password),
      nonce: salt,
    );
    return Uint8List.fromList(await key.extractBytes());
  }

  @override
  Future<Uint8List> aesGcmEncrypt(
    List<int> key,
    List<int> nonce,
    List<int> plaintext, {
    List<int>? aad,
  }) async {
    final algo = key.length == 16
        ? cg.AesGcm.with128bits()
        : (key.length == 24
            ? cg.AesGcm.with192bits()
            : cg.AesGcm.with256bits());
    final box = await algo.encrypt(
      plaintext,
      secretKey: cg.SecretKey(key),
      nonce: nonce,
      aad: aad ?? const <int>[],
    );
    final out = Uint8List(box.cipherText.length + box.mac.bytes.length);
    out.setRange(0, box.cipherText.length, box.cipherText);
    out.setRange(box.cipherText.length, out.length, box.mac.bytes);
    return out;
  }

  @override
  Future<Uint8List> aesGcmDecrypt(
    List<int> key,
    List<int> nonce,
    List<int> ciphertextWithTag, {
    List<int>? aad,
  }) async {
    final algo = key.length == 16
        ? cg.AesGcm.with128bits()
        : (key.length == 24
            ? cg.AesGcm.with192bits()
            : cg.AesGcm.with256bits());
    final split = ciphertextWithTag.length - 16;
    final box = cg.SecretBox(
      ciphertextWithTag.sublist(0, split),
      nonce: nonce,
      mac: cg.Mac(ciphertextWithTag.sublist(split)),
    );
    final plain = await algo.decrypt(
      box,
      secretKey: cg.SecretKey(key),
      aad: aad ?? const <int>[],
    );
    return Uint8List.fromList(plain);
  }

  @override
  Future<Uint8List> aesCbcEncrypt(
    List<int> key,
    List<int> iv,
    List<int> plaintext,
  ) async {
    final algo = key.length == 16
        ? cg.AesCbc.with128bits(macAlgorithm: cg.MacAlgorithm.empty)
        : (key.length == 24
            ? cg.AesCbc.with192bits(macAlgorithm: cg.MacAlgorithm.empty)
            : cg.AesCbc.with256bits(macAlgorithm: cg.MacAlgorithm.empty));
    final box = await algo.encrypt(
      plaintext,
      secretKey: cg.SecretKey(key),
      nonce: iv,
    );
    return Uint8List.fromList(box.cipherText);
  }

  @override
  Future<Uint8List> aesCbcDecrypt(
    List<int> key,
    List<int> iv,
    List<int> ciphertext,
  ) async {
    final algo = key.length == 16
        ? cg.AesCbc.with128bits(macAlgorithm: cg.MacAlgorithm.empty)
        : (key.length == 24
            ? cg.AesCbc.with192bits(macAlgorithm: cg.MacAlgorithm.empty)
            : cg.AesCbc.with256bits(macAlgorithm: cg.MacAlgorithm.empty));
    final box = cg.SecretBox(ciphertext, nonce: iv, mac: cg.Mac.empty);
    final plain = await algo.decrypt(box, secretKey: cg.SecretKey(key));
    return Uint8List.fromList(plain);
  }

  @override
  Future<bool> ed25519Verify(
    List<int> publicKey,
    List<int> message,
    List<int> signature,
  ) async {
    return cg.Ed25519().verify(
      message,
      signature: cg.Signature(
        signature,
        publicKey: cg.SimplePublicKey(publicKey, type: cg.KeyPairType.ed25519),
      ),
    );
  }

  @override
  String modPowHex(String baseHex, String exponentHex, String modulusHex) {
    final b = BigInt.parse(baseHex, radix: 16);
    final e = BigInt.parse(exponentHex, radix: 16);
    final m = BigInt.parse(modulusHex, radix: 16);
    final r = b.modPow(e, m);
    var hex = r.toRadixString(16);
    if (hex.length.isOdd) hex = '0$hex';
    return hex;
  }
}

final class RecordedNetCall {
  const RecordedNetCall({
    required this.method,
    required this.url,
    required this.headers,
    required this.body,
    required this.timeout,
  });

  final String method;
  final Uri url;
  final Map<String, String>? headers;
  final Object? body;
  final Duration? timeout;
}

final class FakeNetHost implements NetHost {
  FakeNetHost(this._handler);

  final NetHandler _handler;
  final List<RecordedNetCall> calls = [];

  Future<NetResponse> _dispatch(
    String method,
    Uri url,
    Map<String, String>? headers,
    Object? body,
    Duration? timeout,
  ) {
    calls.add(
      RecordedNetCall(
        method: method,
        url: url,
        headers: headers,
        body: body,
        timeout: timeout,
      ),
    );
    return _handler(method, url, headers, body, timeout);
  }

  @override
  Future<NetResponse> get(
    Uri url, {
    Map<String, String>? headers,
    NetResponseType type = NetResponseType.text,
    Duration? timeout,
  }) =>
      _dispatch('GET', url, headers, null, timeout);

  @override
  Future<NetResponse> post(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    NetResponseType type = NetResponseType.text,
    Duration? timeout,
  }) =>
      _dispatch('POST', url, headers, body, timeout);

  @override
  Future<NetResponse> head(
    Uri url, {
    Map<String, String>? headers,
    Duration? timeout,
  }) =>
      _dispatch('HEAD', url, headers, null, timeout);

  @override
  Future<NetResponse> put(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    NetResponseType type = NetResponseType.text,
    Duration? timeout,
  }) =>
      _dispatch('PUT', url, headers, body, timeout);

  @override
  Future<NetResponse> delete(
    Uri url, {
    Map<String, String>? headers,
    NetResponseType type = NetResponseType.text,
    Duration? timeout,
  }) =>
      _dispatch('DELETE', url, headers, null, timeout);
}

final class FakeStorageHost implements StorageHost {
  final Map<String, Object?> kv = {};
  final Map<String, Uint8List> files = {};
  final StreamController<String> _changes = StreamController<String>.broadcast();

  @override
  T? get<T>(String key) => kv[key] as T?;

  @override
  Future<void> set(String key, Object? value) async {
    if (value == null) {
      kv.remove(key);
    } else {
      kv[key] = value;
    }
    _changes.add(key);
  }

  @override
  Future<void> remove(String key) async {
    kv.remove(key);
    _changes.add(key);
  }

  @override
  List<String> get keys => List<String>.unmodifiable(kv.keys);

  @override
  Stream<String> get changes => _changes.stream;

  @override
  Future<Uint8List?> readFile(String path) async => files[path];

  @override
  Future<void> writeFile(String path, List<int> bytes) async {
    files[path] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> deleteFile(String path) async {
    files.remove(path);
  }

  @override
  Future<int> usageBytes() async => 0;
}

final class FakeMediaHost implements MediaHost {
  RoseMedia? currentValue;
  List<RoseQueueItem> queueValue = const [];
  ({bool allowed, String? reason}) canRequestValue = (allowed: true, reason: null);
  bool canSeekValue = false;
  final List<MediaRequest> requested = [];
  final List<int> seekAbsoluteCalls = [];
  final StreamController<RoseMedia?> _changes = StreamController<RoseMedia?>.broadcast();
  Future<MediaProbe> Function(Uri url)? onProbe;
  Future<void> Function(MediaRequest r)? onRequest;
  Duration? batchDelayOverride;
  Duration? lastBatchInterval;
  Future<void> Function(int index)? onBeforeBatchItem;

  @override
  RoseMedia? get current => currentValue;

  @override
  List<RoseQueueItem> get queue => queueValue;

  @override
  Stream<RoseMedia?> get currentChanges => _changes.stream;

  @override
  ({bool allowed, String? reason}) get canRequest => canRequestValue;

  @override
  bool get canSeek => canSeekValue;

  @override
  Future<void> request(MediaRequest r) async {
    if (onRequest != null) {
      await onRequest!(r);
    }
    requested.add(r);
  }

  @override
  Future<void> requestBilibili(String bvidOrAid, {int page = 1}) async {
    throw UnsupportedError('点歌台禁止调用官方 Bilibili 解析');
  }

  @override
  Future<void> requestYoutube(String videoId) async {
    throw UnsupportedError('点歌台禁止调用官方 YouTube 解析');
  }

  @override
  Future<String?> requestLink(String url) async {
    throw UnsupportedError('点歌台禁止调用官方链接解析');
  }

  @override
  Future<MediaProbe> probe(Uri url) async {
    if (onProbe != null) return onProbe!(url);
    return const MediaProbe(isMedia: false);
  }

  @override
  MediaBatchHandle requestBatch(
    int total,
    Future<MediaRequest?> Function(int index) resolve, {
    Duration interval = const Duration(seconds: 2),
  }) {
    lastBatchInterval = interval;
    final handle = _FakeBatchHandle(
      total: total,
      resolve: resolve,
      interval: batchDelayOverride ?? interval,
      onSend: request,
      onBeforeItem: onBeforeBatchItem,
    );
    handle.start();
    return handle;
  }

  @override
  Future<void> seekRelative(int deltaSec) async {}

  @override
  Future<void> seekAbsolute(int positionSec) async {
    seekAbsoluteCalls.add(positionSec);
  }

  @override
  Future<void> cutCurrent() async {}

  @override
  Future<void> removeFromQueue(String queueKey) async {}

  @override
  Future<void> refreshQueue() async {}
}

final class _FakeBatchHandle implements MediaBatchHandle {
  _FakeBatchHandle({
    required this.total,
    required this.resolve,
    required this.interval,
    required this.onSend,
    this.onBeforeItem,
  });

  @override
  final int total;
  final Future<MediaRequest?> Function(int index) resolve;
  final Duration interval;
  final Future<void> Function(MediaRequest r) onSend;
  final Future<void> Function(int index)? onBeforeItem;

  final StreamController<int> _progress = StreamController<int>.broadcast();
  final Completer<void> _done = Completer<void>();
  int _sent = 0;
  bool _cancelled = false;

  @override
  int get sent => _sent;

  @override
  Stream<int> get progress => _progress.stream;

  @override
  Future<void> get done => _done.future;

  @override
  void cancel() {
    _cancelled = true;
  }

  @override
  void dispose() {
    _cancelled = true;
  }

  Future<void> start() async {
    try {
      for (var i = 0; i < total; i++) {
        if (_cancelled) break;
        if (onBeforeItem != null) {
          await onBeforeItem!(i);
        }
        if (_cancelled) break;
        if (i > 0 && interval > Duration.zero) {
          await Future<void>.delayed(interval);
        }
        if (_cancelled) break;
        final req = await resolve(i);
        if (_cancelled) break;
        if (req != null) {
          await onSend(req);
          _sent++;
          if (!_progress.isClosed) _progress.add(_sent);
        }
      }
      if (!_done.isCompleted) _done.complete();
    } catch (e, s) {
      if (!_done.isCompleted) _done.completeError(e, s);
    } finally {
      await _progress.close();
    }
  }
}

final class FakeMessageHost implements MessageHost {
  final List<String> publicMessages = [];

  @override
  Future<String> sendPublic(String text) async {
    publicMessages.add(text);
    return 'pub_${publicMessages.length}';
  }

  @override
  Future<void> sendPrivate(String peerUid, String text) async {}

  @override
  List<RoseMessageRef> recentPublic({int limit = 50}) => const [];

  @override
  List<RoseMessageRef> recentPrivate(String peerUid, {int limit = 50}) => const [];
}

final class FakeUiHost implements UiHost {
  final List<String> toasts = [];
  String? clipboardText;
  Uri? lastOpenedUrl;

  @override
  void toast(String message) => toasts.add(message);

  @override
  Future<bool> confirm(
    BuildContext context, {
    required String title,
    required String message,
    String confirmLabel = '确定',
    bool destructive = false,
  }) async =>
      true;

  @override
  Future<T?> showModal<T>(
    BuildContext context, {
    required String title,
    required WidgetBuilder builder,
    double maxDialogWidth = 560,
  }) async =>
      null;

  @override
  Future<T?> showPanel<T>(
    BuildContext context, {
    required String title,
    required WidgetBuilder builder,
  }) async =>
      null;

  @override
  Future<void> openUrl(Uri url) async {
    lastOpenedUrl = url;
  }

  @override
  Future<void> copyText(String text) async {
    clipboardText = text;
  }

  @override
  Future<String?> readClipboardText() async => clipboardText;

  @override
  Future<void> notify({required String title, required String body}) async {}

  @override
  void openProfile(String uid) {}

  @override
  void openPrivateChat(String uid) {}

  @override
  void insertMention(String uid) {}
}

final class FakeRoomHost implements RoomHost {
  RoseRoom? currentRoom = const RoseRoom(id: 'r1', name: '蔷薇花园');
  String phase = 'connected';
  final StreamController<RoseRoom?> _changes = StreamController<RoseRoom?>.broadcast();

  void emitRoom(RoseRoom? room) {
    currentRoom = room;
    _changes.add(room);
  }

  @override
  RoseRoom? get current => currentRoom;

  @override
  List<RoseUser> get members => const [];

  @override
  String get connectionPhase => phase;

  @override
  Stream<RoseRoom?> get changes => _changes.stream;
}

final class FakeUserHost implements UserHost {
  RoseUser? selfUser = const RoseUser(
    uid: 'u1001',
    name: '测试用户',
    avatarUrl: '',
    color: 'FFB1C2',
  );

  @override
  RoseUser? get self => selfUser;

  @override
  RoseUser? byUid(String uid) => uid == selfUser?.uid ? selfUser : null;

  @override
  bool isOnline(String uid) => uid == selfUser?.uid;

  @override
  List<RoseUser> search(String query, {int limit = 20}) => [
        if (selfUser case final u? when u.name.contains(query) || u.uid == query) u,
      ];

  @override
  Future<RoseUserProfile?> profile(String uid) async =>
      byUid(uid) == null ? null : RoseUserProfile(user: byUid(uid)!);

  @override
  Stream<String> get presenceChanges => const Stream.empty();
}

final class FakeWireHost implements WireHost {
  @override
  void send(String frame) {}
}

final class FakeRoseSettings implements RoseSettings {
  FakeRoseSettings([Map<String, Object?>? initial]) {
    if (initial != null) values.addAll(initial);
  }

  final Map<String, Object?> values = {};
  final Map<String, ({String? subtitle, String? buttonLabel})> descriptions = {};
  final StreamController<String> _changes = StreamController<String>.broadcast();

  @override
  T get<T>(String key) => values[key] as T;

  @override
  Future<void> set(String key, Object? value) async {
    values[key] = value;
    _changes.add(key);
  }

  @override
  Future<void> reset() async {
    values.clear();
  }

  @override
  Stream<String> get changes => _changes.stream;

  @override
  Map<String, Object?> export() => Map<String, Object?>.of(values);

  @override
  Future<void> import(Map<String, Object?> incoming) async {
    values.addAll(incoming);
  }

  @override
  void describe(String key, {String? subtitle, String? buttonLabel}) {
    descriptions[key] = (subtitle: subtitle, buttonLabel: buttonLabel);
  }
}

final class FakeRoseHost implements RoseHost {
  @override
  PrefsHost get prefs => throw StateError("未配置测试偏好");
  FakeRoseHost({
    FakeNetHost? net,
    FakeCryptoHost? crypto,
    FakeStorageHost? storage,
    FakeMediaHost? media,
    FakeMessageHost? message,
    FakeUiHost? ui,
    FakeRoomHost? room,
    FakeUserHost? user,
  })  : net = net ??
            FakeNetHost(
              (_, __, ___, ____, _____) async =>
                  NetResponse(status: 404, headers: const {}),
            ),
        crypto = crypto ?? FakeCryptoHost(),
        storage = storage ?? FakeStorageHost(),
        media = media ?? FakeMediaHost(),
        message = message ?? FakeMessageHost(),
        ui = ui ?? FakeUiHost(),
        room = room ?? FakeRoomHost(),
        user = user ?? FakeUserHost(),
        wire = FakeWireHost(),
        i18n = FakeI18nHost();

  @override
  final FakeNetHost net;
  @override
  final FakeCryptoHost crypto;
  @override
  final FakeStorageHost storage;
  @override
  final FakeMediaHost media;
  @override
  final FakeMessageHost message;
  @override
  final FakeUiHost ui;
  @override
  final FakeRoomHost room;
  @override
  final FakeUserHost user;
  @override
  final FakeWireHost wire;
  @override
  final FakeI18nHost i18n;
  @override
  final PrivacyHost privacy = FakePrivacyHost();

  @override
  final HookCatalog hooks = const FakeHookCatalog();

  @override
  final DeviceHost device = const FakeDeviceHost();

  @override
  final SystemHost system = FakeSystemHost();
}

final class FakePrivacyHost implements PrivacyHost {
  @override
  bool allowPublicTranslationFallback = false;

  @override
  Stream<bool> get allowPublicTranslationFallbackChanges =>
      const Stream<bool>.empty();
}

final class FakeI18nHost implements I18nHost {
  FakeI18nHost({String initialLocale = 'zh_CN'})
      : currentLocale = initialLocale;

  String currentLocale;
  final StreamController<String> _changes = StreamController<String>.broadcast();
  final Map<String, Map<String, String>> overrides = {};

  void setLocale(String code) {
    if (currentLocale == code) return;
    currentLocale = code;
    if (!_changes.isClosed) {
      _changes.add(code);
    }
  }

  @override
  String get localeCode => currentLocale;

  @override
  Stream<String> get changes => _changes.stream;

  @override
  String tr(String key, [Map<String, String>? params]) {
    var out = overrides[currentLocale]?[key] ?? key;
    if (params != null && params.isNotEmpty) {
      params.forEach((k, v) {
        out = out.replaceAll('{$k}', v);
      });
    }
    return out;
  }
}

final class FakeRosePipelines implements RosePipelines {
  final List<RoseEvent? Function(RoseEvent)> eventHandlers = [];
  final List<FutureOr<OutgoingMessage?> Function(OutgoingMessage)>
      messageSendHandlers = [];

  @override
  Disposable wireIn(
    List<String> prefixes,
    String? Function(String frame) handler, {
    int order = 0,
  }) =>
      Disposable.empty;

  @override
  Disposable wireOut(
    List<String> prefixes,
    String? Function(String frame) handler, {
    int order = 0,
  }) =>
      Disposable.empty;

  @override
  Disposable event(
    List<String> types,
    RoseEvent? Function(RoseEvent e) handler, {
    int order = 0,
  }) {
    eventHandlers.add(handler);
    return Disposable.from(() => eventHandlers.remove(handler));
  }

  @override
  Disposable messageSend(
    FutureOr<OutgoingMessage?> Function(OutgoingMessage m) handler, {
    int order = 0,
  }) {
    messageSendHandlers.add(handler);
    return Disposable.from(() => messageSendHandlers.remove(handler));
  }

  @override
  Disposable messageParse(
    RoseMessageContent? Function(RoseMessageContent c) handler, {
    int order = 0,
  }) =>
      Disposable.empty;

  @override
  Disposable notification(
    RoseNotification? Function(RoseNotification n) handler, {
    int order = 0,
  }) =>
      Disposable.empty;
}

final class FakeRoseSlots implements RoseSlots {
  final Map<String, List<Object>> added = {};
  final Map<String, SlotReplaceBuilder> replaced = {};

  @override
  Disposable add<T extends Object>(
    SlotKey<T> key,
    T contribution, {
    int order = 0,
  }) {
    added.putIfAbsent(key.name, () => []).add(contribution);
    return Disposable.from(() => added[key.name]?.remove(contribution));
  }

  @override
  Disposable wrap(
    String slotName,
    SlotWrapBuilder builder, {
    int order = 0,
  }) =>
      Disposable.empty;

  @override
  Disposable replace(
    String slotName,
    SlotReplaceBuilder builder, {
    int order = 0,
  }) {
    replaced[slotName] = builder;
    return Disposable.from(() => replaced.remove(slotName));
  }
}

final class FakeRoseContext implements RoseContext {
  FakeRoseContext({
    required this.host,
    FakeRoseSettings? settings,
    PluginManifest? manifest,
  })  : settings = settings ?? FakeRoseSettings(),
        manifest = manifest ??
            const PluginManifest(
              id: 'imw.media-station',
              name: '点歌台',
              version: '1.1.0',
              api: '^1.0.0',
            );

  @override
  final PluginManifest manifest;
  @override
  final FakeRoseHost host;
  @override
  final FakeRosePipelines pipelines = FakeRosePipelines();
  @override
  final FakeRoseSlots slots = FakeRoseSlots();
  @override
  final FakeRoseSettings settings;

  final List<Disposable> _owned = [];
  final List<String> logs = [];

  @override
  T own<T extends Disposable>(T resource) {
    _owned.add(resource);
    return resource;
  }

  @override
  Disposable every(Duration period, void Function() tick) {
    final timer = Timer.periodic(period, (_) => tick());
    return own(Disposable.from(timer.cancel));
  }

  @override
  Disposable listen<T>(Stream<T> stream, void Function(T) onData) {
    final sub = stream.listen(onData);
    return own(Disposable.from(sub.cancel));
  }

  @override
  void log(String message, {RoseLogLevel level = RoseLogLevel.info}) {
    logs.add(message);
  }

  /// 登记过的中间件，按钩子名分组，供测试直接调用。
  final Map<String, List<Function>> hooks = {};

  @override
  Disposable hook<I, O>(Hook<I, O> hook, Middleware<I, O> middleware, {int order = 0}) {
    final list = hooks.putIfAbsent(hook.name, () => []);
    list.add(middleware);
    return own(Disposable.from(() => list.remove(middleware)));
  }

  @override
  Disposable tune<T>(Hook<void, T> t, T value, {int order = 0}) =>
      hook<void, T>(t, (_, __) => value, order: order);

  @override
  void invalidate(Hook<Object?, Object?> hook, [Iterable<Object> keys = const []]) {}

  @override
  RoseAssets get assets => throw StateError('测试环境没有扩展资源');

  void disposeAll() {
    for (final d in _owned.reversed) {
      d.dispose();
    }
    _owned.clear();
  }
}

final class FakeHookCatalog implements HookCatalog {
  const FakeHookCatalog();

  @override
  bool supports(Hook<Object?, Object?> hook) => false;

  @override
  HookSpec? specOf(String name) => null;

  @override
  Iterable<HookSpec> get all => const [];
}

final class FakeDeviceHost implements DeviceHost {
  const FakeDeviceHost();

  @override
  String get platform => 'android';
  @override
  String get osVersion => '14';
  @override
  int? get androidSdk => 34;
  @override
  String get manufacturer => '';
  @override
  String get brand => '';
  @override
  String get model => '';
  @override
  String? get romName => null;
  @override
  String? get romVersion => null;
  @override
  String get appVersion => '1.2.0';
}

final class FakeSystemHost implements SystemHost {
  @override
  Future<void> haptic(Haptic haptic) async {}

  @override
  Future<void> share({String? text, Uri? url, RoseAsset? file}) async {}

  @override
  Disposable keepAwake() => Disposable.empty;

  @override
  Future<bool> get launchAtLogin async => false;

  @override
  Future<bool> setLaunchAtLogin(bool enabled) async => false;
}
