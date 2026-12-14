import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/l10n.dart';
import 'package:media_station/media_station_plugin.dart';
import 'package:media_station/services/batch_service.dart';
import 'package:media_station/services/favorites_store.dart';
import 'package:media_station/services/history_store.dart';
import 'package:media_station/services/request_service.dart';
import 'package:media_station/services/sync/sync_crypto.dart';
import 'package:media_station/services/sync/sync_manager.dart';
import 'package:media_station/sources/bilibili/bilibili_api.dart';
import 'package:media_station/sources/bilibili/bilibili_source.dart';
import 'package:media_station/sources/link_resolver.dart';
import 'package:media_station/sources/netease/netease_api.dart';
import 'package:media_station/sources/netease/netease_source.dart';
import 'package:media_station/sources/radio_source.dart';
import 'package:media_station/ui/media_station_dialog.dart';
import 'package:rose_ext/rose_ext.dart';

import 'fake_host.dart';

void main() {
  tearDown(() {
    MediaStationL10n.detach();
  });

  group('MediaStationL10n 词表完整性与 manifest.json 校验', () {
    test('zh_TW 与 en_US 键集合一致、占位符一致且 en_US 无残留 CJK', () {
      final tw = MediaStationL10n.zhTwStrings;
      final en = MediaStationL10n.enUsStrings;
      expect(tw.length, greaterThan(150));
      expect(en.keys.toSet(), tw.keys.toSet());

      final placeholderRe = RegExp(r'\{[a-zA-Z0-9_]+\}');
      final cjkRe = RegExp(r'[\u4e00-\u9fff\u3000-\u303f\uff00-\uffef]');

      for (final key in tw.keys) {
        final twVal = tw[key]!;
        final enVal = en[key]!;
        expect(twVal, isNotEmpty, reason: 'zh_TW empty for $key');
        expect(enVal, isNotEmpty, reason: 'en_US empty for $key');
        expect(
          cjkRe.hasMatch(enVal),
          isFalse,
          reason: 'en_US contains CJK for $key: $enVal',
        );

        final keyPh = placeholderRe
            .allMatches(key)
            .map((m) => m.group(0)!)
            .toList()
          ..sort();
        final twPh = placeholderRe
            .allMatches(twVal)
            .map((m) => m.group(0)!)
            .toList()
          ..sort();
        final enPh = placeholderRe
            .allMatches(enVal)
            .map((m) => m.group(0)!)
            .toList()
          ..sort();
        expect(twPh, keyPh, reason: 'zh_TW placeholder mismatch for $key');
        expect(enPh, keyPh, reason: 'en_US placeholder mismatch for $key');
      }
    });

    test('manifest.json 声明 locales 槽位并覆盖全部清单展示文案', () {
      final raw = File('manifest.json').readAsStringSync();
      final decoded = jsonDecode(raw) as Map<String, Object?>;
      final contributes = decoded['contributes'] as Map<String, Object?>;
      final slots = (contributes['slots'] as List).cast<String>();
      expect(slots, contains('locales'));

      final locales = decoded['locales'] as Map<String, Object?>;
      final twMap = (locales['zh_TW'] as Map).cast<String, String>();
      final enMap = (locales['en_US'] as Map).cast<String, String>();

      final requiredStrings = <String>{
        decoded['name'] as String,
        decoded['description'] as String,
        decoded['author'] as String,
        ...(contributes['commands'] as List).cast<String>(),
      };
      for (final rawSetting in decoded['settings'] as List) {
        final s = rawSetting as Map<String, Object?>;
        for (final field in const [
          'section',
          'title',
          'subtitle',
          'unit',
          'buttonLabel',
        ]) {
          final v = s[field];
          if (v is String && v.isNotEmpty) requiredStrings.add(v);
        }
        final opts = s['options'];
        if (opts is List) {
          for (final rawOpt in opts) {
            final opt = rawOpt as Map<String, Object?>;
            final lbl = opt['label'];
            if (lbl is String && lbl.isNotEmpty) requiredStrings.add(lbl);
          }
        }
      }

      for (final text in requiredStrings) {
        expect(twMap.containsKey(text), isTrue, reason: 'manifest zh_TW missing: $text');
        expect(enMap.containsKey(text), isTrue, reason: 'manifest en_US missing: $text');
      }
      expect(twMap['点歌台'], 'Hajimi 點歌台');
      expect(enMap['点歌台'], 'Hajimi Media Station');
    });
  });

  group('MediaStationL10n 翻译、插值与回退行为', () {
    test('未绑定宿主时默认 zh_CN 原样返回；支持 zh_TW/zh_HK/en_US/en_GB 及自定义语言包', () {
      expect(MediaStationL10n.localeCode, 'zh_CN');
      expect(MediaStationL10n.t('点歌台'), '点歌台');
      expect(
        MediaStationL10n.trf('共 {count} 首可随机', <String, String>{'count': '12'}),
        '共 12 首可随机',
      );

      // zh_TW 与区域变体 zh_HK
      expect(MediaStationL10n.t('点歌台', localeOverride: 'zh_TW'), '點歌台');
      expect(MediaStationL10n.t('网络电台', localeOverride: 'zh-hk'), '網路電台');
      expect(
        MediaStationL10n.trf(
          '已点播《{title}》',
          <String, String>{'title': '夜に駆ける'},
          localeOverride: 'zh_TW',
        ),
        '已點播《夜に駆ける》',
      );

      // en_US 与区域变体 en_GB
      expect(MediaStationL10n.t('点歌台', localeOverride: 'en_US'), 'Media Station');
      expect(MediaStationL10n.t('网络电台', localeOverride: 'en-GB'), 'Internet Radio');
      expect(
        MediaStationL10n.trf(
          '共 {count} 首可随机',
          <String, String>{'count': '7'},
          localeOverride: 'en_US',
        ),
        '7 tracks available for shuffle',
      );
      expect(
        MediaStationL10n.trf(
          '第 {page} / {total} 页',
          <String, String>{'page': '2', 'total': '5'},
          localeOverride: 'en_US',
        ),
        'Page 2 / 5',
      );

      // 预插值模式匹配回退
      expect(MediaStationL10n.t('共 8 首可随机', localeOverride: 'en_US'), '8 tracks available for shuffle');
      expect(MediaStationL10n.t('已登录：测试UP', localeOverride: 'en_US'), 'Signed in: 测试UP');

      // 第三方语言包回退至 host.i18n.tr
      final i18n = FakeI18nHost(initialLocale: 'ja_JP');
      i18n.overrides['ja_JP'] = {'点歌台': 'メディアステーション'};
      MediaStationL10n.attach(i18n);
      expect(MediaStationL10n.t('点歌台'), 'メディアステーション');
    });

    test('服务层文案（电台、批量、云同步、无版权异常）随语言切换生效', () {
      MediaStationL10n.setLocaleOverride('en_US');

      expect(
        RadioSource.buildTitle('Listen.moe', 3600),
        'Listen.moe - Radio - 60 min',
      );
      expect(
        BatchService.buildTaskTitle(
          collectionTitle: 'Chill Mix',
          selectedCount: 4,
          allPlayableSelected: false,
        ),
        'Chill Mix · 4 selected',
      );
      expect(
        const BatchTaskState(
          collectionKey: 'k',
          title: 'Chill Mix',
          total: 4,
          sent: 2,
          skipped: 0,
          phase: BatchPhase.running,
        ).headlineText,
        'Requesting "Chill Mix"',
      );
      expect(
        const NoCopyrightTrackException('Song X').toString(),
        '"Song X" is unavailable due to copyright and was skipped',
      );

      final fakeKey = SyncKeyMaterial(
        dek: FakeCryptoHost().randomBytes(32),
        salt: FakeCryptoHost().randomBytes(32),
        iter: SyncCrypto.minIterations,
        wrappedIv: FakeCryptoHost().randomBytes(12),
        wrappedCt: FakeCryptoHost().randomBytes(48),
      );
      final preview = SyncEnablePreview(
        uid: 'u1',
        hasRemote: true,
        remoteCount: 3,
        localCount: 2,
        mergedCount: 4,
        mergedRecords: const [],
        keyMaterial: fakeKey,
        needsReencryptToV2: false,
      );
      expect(
        preview.previewText,
        'Merge preview: Cloud 3 / Local 2 / Merged 4',
      );

      MediaStationL10n.setLocaleOverride('zh_TW');
      expect(
        RadioSource.buildTitle('Listen.moe', 3600),
        'Listen.moe - 電台 - 60 分鐘',
      );
      expect(
        preview.previewText,
        '合併預覽：雲端 3 / 本機 2 / 合併後 4',
      );
    });
  });

  group('MediaStationPlugin 激活、语言包注册与响应式切换', () {
    test('注册 zh_CN/zh_TW/en_US 语言包并在语言切换时刷新命令与动态设置副标题', () async {
      final host = FakeRoseHost();
      final ctx = FakeRoseContext(host: host);
      final plugin = MediaStationPlugin();
      plugin.activate(ctx);

      // 1. 贡献三个语言包到 Slots.locales
      final localePacks = (ctx.slots.added[Slots.locales.name] ?? const [])
          .cast<LocalePackContribution>();
      expect(
        localePacks.map((p) => p.localeCode).toSet(),
        {'zh_CN', 'zh_TW', 'en_US'},
      );
      final enPack = localePacks.firstWhere((p) => p.localeCode == 'en_US');
      expect(enPack.strings['点歌台'], 'Media Station');
      expect(enPack.strings.containsKey('关闭'), isFalse);

      // 初始 zh_CN 动态设置副标题与命令
      expect(ctx.settings.descriptions['biliAccount']?.subtitle, '未登录（最高 480P）');
      expect(ctx.settings.descriptions['shuffleRange']?.subtitle, '共 0 首可随机');
      expect(
        ctx.settings.descriptions['syncEnabled']?.subtitle,
        '未开启 · 本机密钥保存在应用数据目录',
      );

      // 2. 切换为 en_US -> 监听 changes 自动刷新动态设置与命令标题
      host.i18n.setLocale('en_US');
      await Future<void>.delayed(Duration.zero);

      expect(
        ctx.settings.descriptions['biliAccount']?.subtitle,
        'Not signed in (max 480P)',
      );
      expect(ctx.settings.descriptions['biliAccount']?.buttonLabel, 'Sign In');
      expect(
        ctx.settings.descriptions['shuffleRange']?.subtitle,
        '0 tracks available for shuffle',
      );
      expect(ctx.settings.descriptions['shuffleRange']?.buttonLabel, 'Select');
      expect(
        ctx.settings.descriptions['syncEnabled']?.subtitle,
        'Disabled · Local key stored in app data directory',
      );
      expect(ctx.settings.descriptions['syncEnabled']?.buttonLabel, 'Enable');

      final enCmds = (ctx.slots.added[Slots.paletteCommands.name] ?? const [])
          .cast<RoseCommand>();
      final clipEn = enCmds.firstWhere((c) => c.id == 'request_clipboard');
      expect(clipEn.title, 'Request link from clipboard');
      expect(clipEn.subtitle, 'Media Station');
      final loopEn = enCmds.firstWhere((c) => c.id == 'toggle_loop');
      expect(loopEn.title, 'Single Repeat');

      // 空剪贴板提示跟随 en_US
      host.ui.clipboardText = '';
      final netease = NeteaseSource(
        api: NeteaseApi(net: host.net, crypto: host.crypto),
      );
      final bilibili = BilibiliSource(
        api: BilibiliApi(net: host.net, crypto: host.crypto),
      );
      final resolver = LinkResolver(
        net: host.net,
        media: host.media,
        netease: netease,
        bilibili: bilibili,
      );
      final reqSvc = RequestService(
        host: host,
        netease: netease,
        bilibili: bilibili,
        historyStore: HistoryStore(storage: host.storage),
      );
      await MediaStationPlugin.requestClipboardLink(
        host: host,
        resolver: resolver,
        requestService: reqSvc,
      );
      expect(host.ui.toasts.last, 'No playable link found in clipboard');

      // 3. 切换为 zh_TW -> 全部切换为繁体中文
      host.i18n.setLocale('zh_TW');
      await Future<void>.delayed(Duration.zero);

      expect(
        ctx.settings.descriptions['biliAccount']?.subtitle,
        '未登入（最高 480P）',
      );
      expect(
        ctx.settings.descriptions['shuffleRange']?.subtitle,
        '共 0 首可隨機',
      );
      final twCmds = (ctx.slots.added[Slots.paletteCommands.name] ?? const [])
          .cast<RoseCommand>();
      final clipTw = twCmds.firstWhere((c) => c.id == 'request_clipboard');
      expect(clipTw.title, '點播剪貼簿裡的連結');
      expect(clipTw.subtitle, '點歌台');

      reqSvc.dispose();
      ctx.disposeAll();
      expect(MediaStationL10n.localeCode, 'zh_CN');
    });

    testWidgets('MediaStationDialog 在切换语言时响应式重绘全部页签与控件', (tester) async {
      final host = FakeRoseHost();
      final ctx = FakeRoseContext(host: host);
      MediaStationL10n.attach(host.i18n);
      final sub = host.i18n.changes.listen(MediaStationL10n.updateLocale);

      final netease = NeteaseSource(
        api: NeteaseApi(net: host.net, crypto: host.crypto),
      );
      final bilibili = BilibiliSource(
        api: BilibiliApi(net: host.net, crypto: host.crypto),
      );
      final resolver = LinkResolver(
        net: host.net,
        media: host.media,
        netease: netease,
        bilibili: bilibili,
      );
      final history = HistoryStore(storage: host.storage);
      final favorites = FavoritesStore(
        storage: host.storage,
        uidProvider: () => 'u1',
        writeDebounce: Duration.zero,
      );
      final reqSvc = RequestService(
        host: host,
        netease: netease,
        bilibili: bilibili,
        historyStore: history,
      );
      final batch = BatchService(
        host: host,
        netease: netease,
        bilibili: bilibili,
        requestService: reqSvc,
        historyStore: history,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MediaStationDialog(
              ctx: ctx,
              netease: netease,
              bilibili: bilibili,
              linkResolver: resolver,
              requestService: reqSvc,
              batchService: batch,
              historyStore: history,
              favoritesStore: favorites,
            ),
          ),
        ),
      );

      // 默认 zh_CN
      expect(find.text('搜索'), findsOneWidget);
      expect(find.text('收藏'), findsOneWidget);
      expect(find.text('链接'), findsOneWidget);
      expect(find.text('网易云'), findsOneWidget);

      // 切换 en_US
      host.i18n.setLocale('en_US');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Search'), findsOneWidget);
      expect(find.text('Favorites'), findsOneWidget);
      expect(find.text('Link'), findsOneWidget);
      expect(find.text('NetEase'), findsOneWidget);
      expect(find.text('Playlist'), findsOneWidget);

      // 切换 zh_TW
      host.i18n.setLocale('zh_TW');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('搜尋'), findsOneWidget);
      expect(find.text('收藏'), findsOneWidget);
      expect(find.text('連結'), findsOneWidget);
      expect(find.text('網易雲'), findsOneWidget);
      expect(find.text('歌單'), findsOneWidget);

      sub.cancel();
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      await tester.pump();
      batch.dispose();
      reqSvc.dispose();
      favorites.dispose();
      history.dispose();
    });
  });
}
