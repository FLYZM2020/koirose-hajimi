import 'package:flutter/widgets.dart';
import 'package:rose_ext/rose_ext.dart';

import 'l10n.dart';
import 'services/batch_service.dart';
import 'services/favorites_store.dart';
import 'services/history_store.dart';
import 'services/input_trigger.dart';
import 'services/loop_controller.dart';
import 'services/request_service.dart';
import 'services/shuffle_controller.dart';
import 'services/sync/sync_client.dart';
import 'services/sync/sync_crypto.dart';
import 'services/sync/sync_manager.dart';
import 'sources/bilibili/bilibili_api.dart';
import 'sources/bilibili/bilibili_source.dart';
import 'sources/bilibili/login.dart';
import 'sources/bilibili/stream_picker.dart';
import 'sources/link_resolver.dart';
import 'sources/netease/lyric_merge.dart';
import 'sources/netease/netease_api.dart';
import 'sources/netease/netease_source.dart';
import 'sources/qq/qq_auth.dart';
import 'sources/qq/qq_source.dart';
import 'sources/radio_source.dart';
import 'ui/bilibili_login_dialog.dart';
import 'ui/media_station_dialog.dart';
import 'ui/netease_login_dialog.dart';
import 'ui/qq_login_dialog.dart';
import 'ui/shuffle_range_dialog.dart';
import 'ui/sync_setup_dialog.dart';

/// 点歌台第三方扩展入口实现。
class MediaStationPlugin implements RosePlugin {
  static const String homepageUrl =
      'https://github.com/jingming295/IIROSE-MEDIA-WEB';

  @override
  PluginManifest get manifest => const PluginManifest(
        id: 'imw.media-station',
        name: '点歌台',
        version: '1.4.10',
        api: '^1.0.0',
      );

  @override
  void activate(RoseContext ctx) {
    MediaStationL10n.attach(ctx.host.i18n);

    // 向宿主贡献三语语言包（清单、命令、设置与界面文案）
    ctx.slots.add(
      Slots.locales,
      LocalePackContribution(
        localeCode: 'zh_CN',
        strings: MediaStationL10n.buildHostPackZhCn(),
      ),
    );
    ctx.slots.add(
      Slots.locales,
      LocalePackContribution(
        localeCode: 'zh_TW',
        strings: MediaStationL10n.buildHostPackZhTw(),
      ),
    );
    ctx.slots.add(
      Slots.locales,
      LocalePackContribution(
        localeCode: 'en_US',
        strings: MediaStationL10n.buildHostPackEnUs(),
      ),
    );

    final neteaseAuth = NeteaseAuthStore(
      storage: ctx.host.storage,
      ui: ctx.host.ui,
      settings: ctx.settings,
    )..load();

    final neteaseApi = NeteaseApi(
      net: ctx.host.net,
      crypto: ctx.host.crypto,
      cookieProvider: neteaseAuth.cookieHeader,
    );
    final netease = NeteaseSource(
      api: neteaseApi,
      lyricOptionProvider: () =>
          _readStringSetting(ctx.settings, 'lyricOption', LyricOption.both),
    );

    final biliAuth = BilibiliAuthStore(
      storage: ctx.host.storage,
      net: ctx.host.net,
      ui: ctx.host.ui,
      settings: ctx.settings,
    )..load();

    final biliApi = BilibiliApi(
      net: ctx.host.net,
      crypto: ctx.host.crypto,
      cookieProvider: biliAuth.cookieHeader,
    );
    final bilibili = BilibiliSource(
      api: biliApi,
      videoQnProvider: () => _readIntSetting(ctx.settings, 'biliQn', 112),
      streamFormatProvider: () => _readStringSetting(
        ctx.settings,
        'biliStreamFormat',
        BiliStreamFormat.dash,
      ),
      liveQnProvider: () => _readIntSetting(ctx.settings, 'biliLiveQn', 10000),
      liveDurationSecProvider: () =>
          _readIntSetting(ctx.settings, 'liveDurationSec', 43200),
    );

    final qqAuth = QqAuthStore(
      storage: ctx.host.storage,
      net: ctx.host.net,
      ui: ctx.host.ui,
      settings: ctx.settings,
    )..load();
    final qq = QqMusicSource(
      net: ctx.host.net,
      storage: ctx.host.storage,
      authStore: qqAuth,
      mvAudioProvider: () => ctx.host.device.platform == 'android' &&
          _readBoolSetting(ctx.settings, 'qqMvAsMusic', true),
      qualityProvider: () =>
          _readStringSetting(ctx.settings, 'qqQuality', '320'),
      includeLyricsProvider: () =>
          _readBoolSetting(ctx.settings, 'qqLyrics', true),
    );

    final radioSource = RadioSource(
      durationSecProvider: () =>
          _readIntSetting(ctx.settings, 'radioDurationSec', 43200),
    );

    final linkResolver = LinkResolver(
      net: ctx.host.net,
      media: ctx.host.media,
      netease: netease,
      bilibili: bilibili,
      qq: qq,
    );

    final historyStore = HistoryStore(storage: ctx.host.storage)..load();
    final favoritesStore = FavoritesStore(
      storage: ctx.host.storage,
      uidProvider: () {
        try {
          return ctx.host.user.self?.uid ?? 'unknown';
        } catch (_) {
          return 'unknown';
        }
      },
    )..load();
    final requestService = RequestService(
      host: ctx.host,
      netease: netease,
      bilibili: bilibili,
      qq: qq,
      historyStore: historyStore,
      announceModeProvider: () =>
          _readStringSetting(ctx.settings, 'announceMode', AnnounceMode.card),
    );
    final batchService = BatchService(
      host: ctx.host,
      netease: netease,
      bilibili: bilibili,
      qq: qq,
      requestService: requestService,
      historyStore: historyStore,
      intervalSecProvider: () =>
          _readIntSetting(ctx.settings, 'batchIntervalSec', 2),
      announceModeProvider: () =>
          _readStringSetting(ctx.settings, 'announceMode', AnnounceMode.card),
    );

    Disposable? loopCmdReg;
    Disposable? shuffleCmdReg;
    final staticCmdRegs = <Disposable>[];
    final loopController = LoopController(
      host: ctx.host,
      lastSelfRequestProvider: () => requestService.lastSelfRequest,
      settings: ctx.settings,
    );
    final shuffleController = ShuffleController(
      host: ctx.host,
      favoritesStore: favoritesStore,
      netease: netease,
      bilibili: bilibili,
      qq: qq,
      requestService: requestService,
      historyStore: historyStore,
      settings: ctx.settings,
    )..loadSelection();

    // 单曲循环与收藏随机互斥（§5.9）
    loopController.onEnabled = () {
      if (shuffleController.enabled) {
        shuffleController.setEnabled(false, showToast: false);
      }
    };
    shuffleController.onEnabled = () {
      if (loopController.enabled) {
        loopController.setEnabled(false, showToast: false);
      }
    };

    void registerLoopCommand(bool enabled) {
      loopCmdReg?.dispose();
      loopCmdReg = ctx.slots.add(
        Slots.paletteCommands,
        RoseCommand(
          id: 'toggle_loop',
          title: enabled
              ? MediaStationL10n.t('关闭单曲循环')
              : MediaStationL10n.t('单曲循环'),
          subtitle: MediaStationL10n.t('点歌台'),
          icon: RoseIcons.musicNote,
          run: (RoseCommandContext _) async {
            await loopController.setEnabled(!loopController.enabled);
          },
        ),
      );
    }

    void registerShuffleCommand(bool enabled) {
      shuffleCmdReg?.dispose();
      shuffleCmdReg = ctx.slots.add(
        Slots.paletteCommands,
        RoseCommand(
          id: 'toggle_shuffle',
          title: enabled
              ? MediaStationL10n.t('关闭收藏随机')
              : MediaStationL10n.t('收藏随机'),
          subtitle: MediaStationL10n.t('点歌台'),
          icon: RoseIcons.star,
          run: (RoseCommandContext _) async {
            await shuffleController.setEnabled(!shuffleController.enabled);
          },
        ),
      );
    }

    loopController.onStateChanged = registerLoopCommand;
    shuffleController.onStateChanged = registerShuffleCommand;

    void onFavoritesChanged() {
      shuffleController.syncRangeDescription();
    }

    favoritesStore.addListener(onFavoritesChanged);

    final initialLoop = _readBoolSetting(ctx.settings, 'loop', false);
    final initialShuffle = _readBoolSetting(ctx.settings, 'shuffle', false);
    if (initialLoop) {
      loopController.setEnabled(true, syncSetting: false, showToast: false);
    } else if (initialShuffle) {
      shuffleController.setEnabled(true, syncSetting: false, showToast: false);
    }
    registerLoopCommand(loopController.enabled);
    registerShuffleCommand(shuffleController.enabled);

    ctx.every(const Duration(seconds: 1), () {
      loopController.tick();
      shuffleController.tick();
    });

    ctx.listen(ctx.settings.changes, (String key) {
      if (key == 'loop') {
        final next = _readBoolSetting(ctx.settings, 'loop', false);
        loopController.setEnabled(next, syncSetting: false);
      } else if (key == 'shuffle') {
        final next = _readBoolSetting(ctx.settings, 'shuffle', false);
        shuffleController.setEnabled(next, syncSetting: false);
      }
    });

    try {
      ctx.pipelines.event(
        const <String>[
          RoseEventTypes.roomEntered,
          RoseEventTypes.connectionPhase,
        ],
        (RoseEvent e) {
          if (e.type == RoseEventTypes.roomEntered) {
            final roomId = (e.data['roomId'] ?? e.data['id'] ?? '').toString();
            loopController.handleRoomEntered(roomId);
            shuffleController.handleRoomEntered(roomId);
          } else if (e.type == RoseEventTypes.connectionPhase) {
            final phase = (e.data['phase'] ?? '').toString();
            loopController.handleConnectionPhase(phase);
            shuffleController.handleConnectionPhase(phase);
          }
          return e;
        },
      );
    } catch (_) {
      // 低版本权限集合未授予 room.read 时跳过事件管线注册。
    }

    final syncClient = SyncClient(
      net: ctx.host.net,
      serverUrlProvider: () => _readStringSetting(
        ctx.settings,
        'syncServer',
        SyncClient.defaultServerUrl,
      ),
    );
    final syncManager = SyncManager(
      storage: ctx.host.storage,
      ui: ctx.host.ui,
      favoritesStore: favoritesStore,
      client: syncClient,
      crypto: SyncCrypto(ctx.host.crypto),
      settings: ctx.settings,
    )..load();
    favoritesStore.onLocalMutated = () {
      syncManager.scheduleUploadOnLocalChange();
    };

    final inputTrigger = InputTriggerService(
      host: ctx.host,
      resolver: linkResolver,
      requestService: requestService,
      modeProvider: () => _readStringSetting(
        ctx.settings,
        'inputTrigger',
        InputTriggerMode.off,
      ),
      onSelfCut: () {
        loopController.notifySelfCut();
        shuffleController.notifySelfCut();
      },
    );

    try {
      ctx.pipelines.messageSend(inputTrigger.handleOutgoing);
    } catch (_) {
      // 低版本权限集合未授予 message.intercept 时跳过输入触发管线注册。
    }

    void disposeStaticCommands() {
      for (var i = 0; i < staticCmdRegs.length; i++) {
        staticCmdRegs[i].dispose();
      }
      staticCmdRegs.clear();
    }

    void registerStaticCommands() {
      disposeStaticCommands();

      // 2. 命令面板：点播剪贴板里的链接
      staticCmdRegs.add(
        ctx.slots.add(
          Slots.paletteCommands,
          RoseCommand(
            id: 'request_clipboard',
            title: MediaStationL10n.t('点播剪贴板里的链接'),
            subtitle: MediaStationL10n.t('点歌台'),
            icon: RoseIcons.link,
            run: (RoseCommandContext c) async {
              await requestClipboardLink(
                host: ctx.host,
                resolver: linkResolver,
                requestService: requestService,
              );
            },
          ),
        ),
      );

      // 3. 设置页“项目主页”动作命令
      staticCmdRegs.add(
        ctx.slots.add(
          Slots.paletteCommands,
          RoseCommand(
            id: 'open_homepage',
            title: MediaStationL10n.t('打开点歌台项目主页'),
            icon: RoseIcons.info,
            when: (RoseCommandContext _) => false,
            run: (RoseCommandContext _) async {
              await ctx.host.ui.openUrl(Uri.parse(homepageUrl));
            },
          ),
        ),
      );

      staticCmdRegs.add(
        ctx.slots.add(
          Slots.paletteCommands,
          RoseCommand(
            id: 'netease_account',
            title: '网易云音乐账号',
            icon: RoseIcons.settings,
            when: (RoseCommandContext _) => false,
            run: (RoseCommandContext c) async {
              if (neteaseAuth.isLoggedIn) {
                final ok = await ctx.host.ui.confirm(
                  c.context,
                  title: '退出网易云音乐账号',
                  message: '退出后将清除本机保存的网易云音乐登录凭据。',
                  confirmLabel: MediaStationL10n.t('退出登录'),
                  destructive: true,
                );
                if (ok) await neteaseAuth.logout();
                return;
              }
              await ctx.host.ui.showModal<void>(
                c.context,
                title: '登录网易云音乐',
                builder: (BuildContext _) => NeteaseLoginDialog(authStore: neteaseAuth, api: neteaseApi),
              );
            },
          ),
        ),
      );

      // 4. 设置页“哔哩哔哩账号”动作命令（登录 / 退出登录）
      staticCmdRegs.add(
        ctx.slots.add(
          Slots.paletteCommands,
          RoseCommand(
            id: 'bili_account',
            title: MediaStationL10n.t('哔哩哔哩账号'),
            icon: RoseIcons.settings,
            when: (RoseCommandContext _) => false,
            run: (RoseCommandContext c) async {
              if (biliAuth.isLoggedIn) {
                final ok = await ctx.host.ui.confirm(
                  c.context,
                  title: MediaStationL10n.t('退出哔哩哔哩账号'),
                  message: MediaStationL10n.t('退出后将清除本机保存的哔哩哔哩登录凭据。'),
                  confirmLabel: MediaStationL10n.t('退出登录'),
                  destructive: true,
                );
                if (ok) {
                  await biliAuth.logout(api: biliApi);
                }
                return;
              }
              await ctx.host.ui.showModal<void>(
                c.context,
                title: MediaStationL10n.t('登录哔哩哔哩'),
                builder: (BuildContext _) => BilibiliLoginDialog(
                  authStore: biliAuth,
                  api: biliApi,
                ),
              );
            },
          ),
        ),
      );

      // 4.5 设置页“QQ 音乐账号”动作命令（登录 / 退出登录）
      staticCmdRegs.add(
        ctx.slots.add(
          Slots.paletteCommands,
          RoseCommand(
            id: 'qq_account',
            title: 'QQ 音乐账号',
            icon: RoseIcons.settings,
            when: (RoseCommandContext _) => false,
            run: (RoseCommandContext c) async {
              if (qqAuth.isLoggedIn) {
                final ok = await ctx.host.ui.confirm(
                  c.context,
                  title: '退出 QQ 音乐账号',
                  message: '退出后将清除本机保存的 QQ 音乐登录凭据。',
                  confirmLabel: MediaStationL10n.t('退出登录'),
                  destructive: true,
                );
                if (ok) {
                  await qqAuth.logout();
                }
                return;
              }
              await ctx.host.ui.showModal<void>(
                c.context,
                title: '登录 QQ 音乐',
                builder: (BuildContext _) => QqLoginDialog(
                  authStore: qqAuth,
                ),
              );
            },
          ),
        ),
      );

      // 5. 设置页“随机范围”动作命令
      staticCmdRegs.add(
        ctx.slots.add(
          Slots.paletteCommands,
          RoseCommand(
            id: 'shuffle_range',
            title: MediaStationL10n.t('选择收藏随机范围'),
            icon: RoseIcons.star,
            when: (RoseCommandContext _) => false,
            run: (RoseCommandContext c) async {
              await favoritesStore.ensureLoaded();
              await ctx.host.ui.showModal<void>(
                c.context,
                title: MediaStationL10n.t('随机范围'),
                builder: (BuildContext _) => ShuffleRangeDialog(
                  favoritesStore: favoritesStore,
                  shuffleController: shuffleController,
                  netease: netease,
                  bilibili: bilibili,
                  qq: qq,
                ),
              );
            },
          ),
        ),
      );

      // 6. 设置页云端同步动作命令
      staticCmdRegs.add(
        ctx.slots.add(
          Slots.paletteCommands,
          RoseCommand(
            id: 'sync_toggle',
            title: MediaStationL10n.t('云端同步'),
            icon: RoseIcons.settings,
            when: (RoseCommandContext _) => false,
            run: (RoseCommandContext c) async {
              if (syncManager.enabled) {
                final ok = await ctx.host.ui.confirm(
                  c.context,
                  title: MediaStationL10n.t('关闭云端同步'),
                  message: MediaStationL10n.t('关闭后将停止自动上传与拉取，本机收藏不受影响。'),
                  confirmLabel: MediaStationL10n.t('关闭同步'),
                );
                if (ok) {
                  await syncManager.disableSync();
                }
                return;
              }
              await ctx.host.ui.showModal<void>(
                c.context,
                title: MediaStationL10n.t('开启云端同步'),
                builder: (BuildContext _) => SyncSetupDialog(
                  syncManager: syncManager,
                ),
              );
            },
          ),
        ),
      );

      staticCmdRegs.add(
        ctx.slots.add(
          Slots.paletteCommands,
          RoseCommand(
            id: 'sync_now',
            title: MediaStationL10n.t('立即同步'),
            icon: RoseIcons.settings,
            when: (RoseCommandContext _) => false,
            run: (RoseCommandContext _) async {
              if (!syncManager.enabled) {
                ctx.host.ui.toast(MediaStationL10n.t('尚未开启云端同步'));
                return;
              }
              await syncManager.syncNow(silent: false);
            },
          ),
        ),
      );

      staticCmdRegs.add(
        ctx.slots.add(
          Slots.paletteCommands,
          RoseCommand(
            id: 'sync_clear',
            title: MediaStationL10n.t('清空云端'),
            icon: RoseIcons.warning,
            when: (RoseCommandContext _) => false,
            run: (RoseCommandContext c) async {
              final ok = await ctx.host.ui.confirm(
                c.context,
                title: MediaStationL10n.t('清空云端收藏'),
                message: MediaStationL10n.t('确定删除云端保存的加密收藏快照吗？此操作无法撤销。'),
                confirmLabel: MediaStationL10n.t('清空云端'),
                destructive: true,
              );
              if (!ok) return;
              try {
                await syncManager.clearCloud();
              } catch (e) {
                ctx.host.ui.toast(e.toString());
              }
            },
          ),
        ),
      );

      staticCmdRegs.add(
        ctx.slots.add(
          Slots.paletteCommands,
          RoseCommand(
            id: 'sync_forget',
            title: MediaStationL10n.t('忘记本机密钥'),
            icon: RoseIcons.settings,
            when: (RoseCommandContext _) => false,
            run: (RoseCommandContext c) async {
              final ok = await ctx.host.ui.confirm(
                c.context,
                title: MediaStationL10n.t('忘记本机密钥'),
                message: MediaStationL10n.t(
                  '将删除应用数据目录中保存的本机同步密钥并关闭同步，云端数据不受影响。',
                ),
                confirmLabel: MediaStationL10n.t('忘记密钥'),
                destructive: true,
              );
              if (ok) {
                await syncManager.forgetLocalKey();
              }
            },
          ),
        ),
      );

      // 7. 设置页“网络电台”动作命令
      staticCmdRegs.add(
        ctx.slots.add(
          Slots.paletteCommands,
          RoseCommand(
            id: 'open_radio',
            title: MediaStationL10n.t('选择网络电台'),
            icon: RoseIcons.musicNote,
            when: (RoseCommandContext _) => false,
            run: (RoseCommandContext c) async {
              await ctx.host.ui.showModal<void>(
                c.context,
                title: MediaStationL10n.t('选择电台'),
                builder: (BuildContext _) => RadioPickerDialog(
                  radioSource: radioSource,
                  requestService: requestService,
                ),
              );
            },
          ),
        ),
      );
    }

    ctx.own(
      Disposable.from(() {
        favoritesStore.onLocalMutated = null;
        favoritesStore.removeListener(onFavoritesChanged);
        loopCmdReg?.dispose();
        shuffleCmdReg?.dispose();
        disposeStaticCommands();
        syncManager.dispose();
        loopController.dispose();
        shuffleController.dispose();
        neteaseAuth.dispose();
        biliAuth.dispose();
        qqAuth.dispose();
        batchService.dispose();
        favoritesStore.flush();
        favoritesStore.dispose();
        requestService.dispose();
        historyStore.dispose();
        MediaStationL10n.detach();
      }),
    );

    // 1. 接管“点播影音”对话框
    ctx.slots.replace(
      'media.request.dialog',
      (BuildContext context, Map<String, Object?> args) => MediaStationDialog(
        ctx: ctx,
        netease: netease,
        bilibili: bilibili,
        qq: qq,
        linkResolver: linkResolver,
        requestService: requestService,
        batchService: batchService,
        historyStore: historyStore,
        favoritesStore: favoritesStore,
        neteaseAuth: neteaseAuth,
        biliAuth: biliAuth,
        qqAuth: qqAuth,
        syncManager: syncManager,
      ),
    );

    registerStaticCommands();

    // 语言切换时实时刷新动态设置副标题、命令标题及打开中的界面
    ctx.listen(ctx.host.i18n.changes, (String code) {
      MediaStationL10n.updateLocale(code);
      neteaseAuth.syncSettingsDescription();
      biliAuth.syncSettingsDescription();
      qqAuth.syncSettingsDescription();
      shuffleController.syncRangeDescription();
      syncManager.syncSettingsDescription();
      registerLoopCommand(loopController.enabled);
      registerShuffleCommand(shuffleController.enabled);
      registerStaticCommands();
    });
  }

  /// 读取剪贴板中的文本，识别受支持的链接并立即点播。
  static Future<bool> requestClipboardLink({
    required RoseHost host,
    required LinkResolver resolver,
    required RequestService requestService,
  }) async {
    final text = (await host.ui.readClipboardText() ?? '').trim();
    if (text.isEmpty) {
      host.ui.toast(MediaStationL10n.tr(host.i18n, '剪贴板里没有可点播的链接'));
      return false;
    }

    try {
      final resolved = await resolver.resolve(text);
      if (resolved.isCollection) {
        host.ui.toast(
          MediaStationL10n.tr(host.i18n, '剪贴板里是歌单或多 P 链接，请打开点播影音查看列表'),
        );
        return false;
      }
      if (resolved.item != null) {
        return await requestService.requestItem(
          resolved.item!,
          prebuiltRequest: resolved.directRequest,
        );
      }
      host.ui.toast(MediaStationL10n.tr(host.i18n, '未识别出可点播的条目'));
      return false;
    } catch (e) {
      host.ui.toast(e.toString());
      return false;
    }
  }

  static String _readStringSetting(
    RoseSettings settings,
    String key,
    String fallback,
  ) {
    try {
      final v = settings.get(key);
      if (v is String && v.isNotEmpty) return v;
    } catch (_) {}
    return fallback;
  }

  static int _readIntSetting(
    RoseSettings settings,
    String key,
    int fallback,
  ) {
    try {
      final v = settings.get(key);
      if (v is int) return v;
      if (v is num) return v.toInt();
      if (v is String) {
        final parsed = int.tryParse(v);
        if (parsed != null) return parsed;
      }
    } catch (_) {}
    return fallback;
  }

  static bool _readBoolSetting(
    RoseSettings settings,
    String key,
    bool fallback,
  ) {
    try {
      final v = settings.get(key);
      if (v is bool) return v;
    } catch (_) {}
    return fallback;
  }
}
