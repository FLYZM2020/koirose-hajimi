import 'package:flutter/foundation.dart';
import 'package:rose_ext/rose_ext.dart';

/// 点歌台语言变更通知器（供弹窗与页签通过 `ListenableBuilder` 响应式刷新）。
class MediaStationLocaleNotifier extends ChangeNotifier {
  void notifyLocaleChanged() {
    notifyListeners();
  }
}

/// 点歌台多语言本地化中心（支持 `zh_CN`、`zh_TW`、`en_US` 及扩展语言包）。
///
/// 未绑定宿主 [I18nHost] 时默认回落为 `zh_CN` 原文，确保脱离宿主运行的单元测试稳定通过。
class MediaStationL10n {
  MediaStationL10n._();

  static final MediaStationLocaleNotifier notifier =
      MediaStationLocaleNotifier();

  static I18nHost? _host;
  static String? _localeOverride;
  static String _cachedLocale = 'zh_CN';

  /// 规范化语言代码（如 `zh-tw` -> `zh_TW`，`en-us` -> `en_US`，`zh-Hant` -> `zh_TW`）。
  static String normalizeLocaleCode(String raw) {
    final clean = raw.trim().replaceAll('-', '_');
    if (clean.isEmpty) return 'zh_CN';
    final rawParts = clean.split('_');
    final parts = <String>[];
    for (var i = 0; i < rawParts.length; i++) {
      if (rawParts[i].isNotEmpty) {
        parts.add(rawParts[i]);
      }
    }
    if (parts.isEmpty) return 'zh_CN';
    final lang = parts[0].toLowerCase();
    if (parts.length == 1) {
      if (lang == 'zh') return 'zh_CN';
      if (lang == 'en') return 'en_US';
      return lang;
    }
    final region = parts[1].toUpperCase();
    if (lang == 'zh' &&
        (region == 'HANT' || region == 'TW' || region == 'HK' || region == 'MO')) {
      if (region == 'HANT') return 'zh_TW';
      return 'zh_$region';
    }
    if (lang == 'zh' && region == 'HANS') {
      return 'zh_CN';
    }
    return '${lang}_$region';
  }

  /// 当前生效的规范化语言代码。
  static String get localeCode {
    if (_localeOverride != null && _localeOverride!.isNotEmpty) {
      return _localeOverride!;
    }
    if (_host != null) {
      return normalizeLocaleCode(_host!.localeCode);
    }
    return _cachedLocale;
  }

  /// 绑定宿主 [I18nHost] 并读取当前语言代码。
  static void attach(I18nHost i18n) {
    _host = i18n;
    _localeOverride = null;
    final next = normalizeLocaleCode(i18n.localeCode);
    if (_cachedLocale != next) {
      _cachedLocale = next;
      notifier.notifyLocaleChanged();
    }
  }

  /// 响应宿主 `i18n.changes` 流推送的新语言代码并通知所有监听中的界面刷新。
  static void updateLocale(String code) {
    final next = normalizeLocaleCode(code);
    if (_cachedLocale == next && _localeOverride == null) {
      notifier.notifyLocaleChanged();
      return;
    }
    _cachedLocale = next;
    notifier.notifyLocaleChanged();
  }

  /// 测试辅助：覆盖当前生效语言（传 `null` 恢复跟随已绑定的 [I18nHost] 或默认 `zh_CN`）。
  static void setLocaleOverride(String? code) {
    final next = code == null ? null : normalizeLocaleCode(code);
    if (_localeOverride == next) return;
    _localeOverride = next;
    notifier.notifyLocaleChanged();
  }

  /// 解除宿主绑定并重置为默认 `zh_CN`。
  static void detach() {
    _host = null;
    _localeOverride = null;
    _cachedLocale = 'zh_CN';
  }

  /// 使用指定 [I18nHost] 翻译简体中文文案。
  static String tr(I18nHost i18n, String zhCn) {
    return t(zhCn, localeOverride: i18n.localeCode, hostOverride: i18n);
  }

  /// 将简体中文 UI 文案翻译为当前生效语言。
  static String t(
    String zhCn, {
    String? localeOverride,
    I18nHost? hostOverride,
  }) {
    if (zhCn.isEmpty) return zhCn;
    final active = localeOverride != null
        ? normalizeLocaleCode(localeOverride)
        : localeCode;

    if (active == 'zh_CN') return zhCn;

    final table = _tableFor(active);
    if (table != null) {
      final exact = table[zhCn];
      if (exact != null && exact.isNotEmpty) return exact;
      final patterned = _translateInterpolated(active, zhCn);
      if (patterned != null && patterned.isNotEmpty) return patterned;
    }

    // 第三方语言包（如 ja_JP）或自定义词条回落到宿主 i18n 查询
    final host = hostOverride ?? _host;
    if (host != null && localeOverride == null) {
      final fromHost = host.tr(zhCn);
      if (fromHost.isNotEmpty && fromHost != zhCn) {
        return fromHost;
      }
    }

    return zhCn;
  }

  /// 翻译带 `{param}` 占位符的模板并完成参数插值。
  static String trf(
    String zhCnTemplate,
    Map<String, String> params, {
    String? localeOverride,
  }) {
    var out = t(zhCnTemplate, localeOverride: localeOverride);
    params.forEach((String k, String v) {
      out = out.replaceAll('{$k}', v);
    });
    return out;
  }

  /// 设置页“云端同步”在已开启状态下的操作按钮文字（避免与全局“关闭”弹窗按钮混淆）。
  static String get syncDisableButtonLabel {
    final active = localeCode;
    if (active == 'zh_CN') return '关闭';
    if (active == 'zh_TW' || active == 'zh_HK' || active == 'zh_MO') {
      return '關閉';
    }
    if (active == 'en_US' || active.startsWith('en_')) {
      return 'Disable';
    }
    return t('关闭');
  }

  static Map<String, String>? _tableFor(String active) {
    if (active == 'zh_TW' || active == 'zh_HK' || active == 'zh_MO') {
      return zhTwStrings;
    }
    if (active == 'en_US' || active.startsWith('en_')) {
      return enUsStrings;
    }
    return null;
  }

  static String? _translateInterpolated(String active, String text) {
    final isTw = active == 'zh_TW' || active == 'zh_HK' || active == 'zh_MO';
    final isEn = active == 'en_US' || active.startsWith('en_');
    if (!isTw && !isEn) return null;

    final shuffleMatch = RegExp(r'^共 (\d+) 首可随机$').firstMatch(text);
    if (shuffleMatch != null) {
      return trf(
        '共 {count} 首可随机',
        <String, String>{'count': shuffleMatch.group(1)!},
        localeOverride: active,
      );
    }

    final requestedMatch = RegExp(r'^已点播《(.+)》$').firstMatch(text);
    if (requestedMatch != null) {
      return trf(
        '已点播《{title}》',
        <String, String>{'title': requestedMatch.group(1)!},
        localeOverride: active,
      );
    }

    final loggedInMatch = RegExp(r'^已登录：(.+)$').firstMatch(text);
    if (loggedInMatch != null) {
      return trf(
        '已登录：{name}',
        <String, String>{'name': loggedInMatch.group(1)!},
        localeOverride: active,
      );
    }

    final pageMatch = RegExp(r'^第 (\d+) / (\d+) 页$').firstMatch(text);
    if (pageMatch != null) {
      return trf(
        '第 {page} / {total} 页',
        <String, String>{
          'page': pageMatch.group(1)!,
          'total': pageMatch.group(2)!,
        },
        localeOverride: active,
      );
    }

    final selectedMatch = RegExp(r'^已选 (\d+) 首$').firstMatch(text);
    if (selectedMatch != null) {
      return trf(
        '已选 {count} 首',
        <String, String>{'count': selectedMatch.group(1)!},
        localeOverride: active,
      );
    }

    return null;
  }

  /// 提供给宿主 `Slots.locales` 的 `zh_CN` 词条包。
  static Map<String, String> buildHostPackZhCn() {
    final out = <String, String>{};
    zhTwStrings.forEach((String k, String _) {
      if (!k.contains('{') && k != '关闭') {
        out[k] = k;
      }
    });
    return out;
  }

  /// 提供给宿主 `Slots.locales` 的 `zh_TW` 词条包（含清单、命令、设置与静态 UI 文案）。
  static Map<String, String> buildHostPackZhTw() {
    final out = <String, String>{};
    zhTwStrings.forEach((String k, String v) {
      if (!k.contains('{')) {
        out[k] = v;
      }
    });
    return out;
  }

  /// 提供给宿主 `Slots.locales` 的 `en_US` 词条包（排除会覆盖宿主通用“关闭=Close”的键）。
  static Map<String, String> buildHostPackEnUs() {
    final out = <String, String>{};
    enUsStrings.forEach((String k, String v) {
      if (!k.contains('{') && k != '关闭') {
        out[k] = v;
      }
    });
    return out;
  }

  /// 繁體中文（台灣慣用語）完整譯文表。
  static const Map<String, String> zhTwStrings = <String, String>{
    // Manifest & Metadata
    '点歌台': '點歌台',
    '接管“点播影音”：网易云与哔哩哔哩搜索、收藏、批量点播。':
        '接管「點播影音」：網易雲與嗶哩嗶哩搜尋、收藏、批次點播。',
    '铭（原作）· 客户端移植': '銘（原作）· 用戶端移植',
    '点播剪贴板里的链接': '點播剪貼簿裡的連結',
    '单曲循环': '單曲循環',
    '收藏随机': '收藏隨機',

    // Manifest Settings: Sections
    '常规': '一般',
    '网易云音乐': '網易雲音樂',
    '哔哩哔哩': '嗶哩嗶哩',
    '自动续播': '自動續播',
    '电台': '電台',
    '云端同步': '雲端同步',
    '关于': '關於',

    // Manifest Settings: Titles
    '点播播报': '點播播報',
    '批量点播间隔': '批次點播間隔',
    '输入框触发': '輸入框觸發',
    '歌词': '歌詞',
    '视频画质': '影片畫質',
    '获取格式': '取得格式',
    '直播画质': '直播畫質',
    '直播点播时长': '直播點播時長',
    '账号': '帳號',
    '随机范围': '隨機範圍',
    '网络电台': '網路電台',
    '电台点播时长': '電台點播時長',
    '立即同步': '立即同步',
    '同步服务器': '同步伺服器',
    '清空云端': '清空雲端',
    '忘记本机密钥': '忘記本機金鑰',
    '原作者：铭': '原作者：銘',

    // Manifest Settings: Subtitles
    '未登录（最高 480P）': '未登入（最高 480P）',
    '共 0 首可随机': '共 0 首可隨機',
    'Listen.moe · Vocaloid Radio': 'Listen.moe · Vocaloid Radio',
    '未开启 · 本机密钥保存在应用数据目录': '未開啟 · 本機金鑰儲存在應用程式資料目錄',
    '删除云端保存的加密收藏快照': '刪除雲端儲存的加密收藏快照',
    '本机密钥保存在应用数据目录，清除后需重新输入口令':
        '本機金鑰儲存在應用程式資料目錄，清除後需重新輸入口令',
    '基于 IIROSE-MEDIA-WEB 项目移植': '基於 IIROSE-MEDIA-WEB 專案移植',

    // Manifest Settings: Units, Button Labels, Options
    '秒': '秒',
    '登录': '登入',
    '选择': '選擇',
    '选择电台': '選擇電台',
    '开启': '開啟',
    '同步': '同步',
    '清空': '清空',
    '忘记': '忘記',
    '项目主页': '專案首頁',
    '发卡片': '發卡片',
    '静默': '靜默',
    '批量总结': '批次總結',
    '关闭': '關閉',
    '@链接 直接点播': '@連結 直接點播',
    '原文': '原文',
    '翻译': '翻譯',
    '原文 + 翻译': '原文 + 翻譯',
    '杜比视界': '杜比視界',
    '混合': '混合',
    '超清': '超清',
    '原画': '原畫',

    // Plugin Commands, Dialogs & Confirmations
    '关闭单曲循环': '關閉單曲循環',
    '关闭收藏随机': '關閉收藏隨機',
    '打开点歌台项目主页': '開啟點歌台專案首頁',
    '哔哩哔哩账号': '嗶哩嗶哩帳號',
    '退出哔哩哔哩账号': '登出嗶哩嗶哩帳號',
    '退出后将清除本机保存的哔哩哔哩登录凭据。':
        '登出後將清除本機儲存的嗶哩嗶哩登入憑證。',
    '退出登录': '登出',
    '登录哔哩哔哩': '登入嗶哩嗶哩',
    '选择收藏随机范围': '選擇收藏隨機範圍',
    '关闭云端同步': '關閉雲端同步',
    '关闭后将停止自动上传与拉取，本机收藏不受影响。':
        '關閉後將停止自動上傳與拉取，本機收藏不受影響。',
    '关闭同步': '關閉同步',
    '开启云端同步': '開啟雲端同步',
    '尚未开启云端同步': '尚未開啟雲端同步',
    '清空云端收藏': '清空雲端收藏',
    '确定删除云端保存的加密收藏快照吗？此操作无法撤销。':
        '確定刪除雲端儲存的加密收藏快照嗎？此操作無法復原。',
    '将删除应用数据目录中保存的本机同步密钥并关闭同步，云端数据不受影响。':
        '將刪除應用程式資料目錄中儲存的本機同步金鑰並關閉同步，雲端資料不受影響。',
    '忘记密钥': '忘記金鑰',
    '选择网络电台': '選擇網路電台',
    '剪贴板里没有可点播的链接': '剪貼簿裡沒有可點播的連結',
    '剪贴板里是歌单或多 P 链接，请打开点播影音查看列表':
        '剪貼簿裡是歌單或多 P 連結，請開啟點播影音查看清單',
    '未识别出可点播的条目': '未辨識出可點播的項目',

    // Main Dialog & Tabs
    '搜索': '搜尋',
    '收藏': '收藏',
    '链接': '連結',
    '已收藏《{title}》': '已收藏《{title}》',
    '已取消收藏《{title}》': '已取消收藏《{title}》',

    // Search Tab
    '搜索，或粘贴链接、BV 号': '搜尋，或貼上連結、BV 號',
    '搜索，或粘贴链接': '搜尋，或貼上連結',
    '视频': '影片',
    '直播': '直播',
    '单曲': '單曲',
    '专辑': '專輯',
    '歌单': '歌單',
    '重试': '重試',
    '搜索歌曲、专辑、歌单或 MV，也可以直接粘贴链接':
        '搜尋歌曲、專輯、歌單或 MV，也可以直接貼上連結',
    '没有找到“{keyword}”。换个关键词，或换一个来源试试':
        '沒有找到「{keyword}」。換個關鍵字，或換一個來源試試',
    '未登录哔哩哔哩，最高 480P。': '未登入嗶哩嗶哩，最高 480P。',
    '去登录': '去登入',
    '第 {page} / {total} 页': '第 {page} / {total} 頁',
    '上一页': '上一頁',
    '下一页': '下一頁',
    '网易云': '網易雲',

    // Link Tab
    '暂不支持这个网站的链接': '暫不支援這個網站的連結',
    '暂不支持这个网站的链接。支持网易云、哔哩哔哩与媒体直链':
        '暫不支援這個網站的連結。支援網易雲、嗶哩嗶哩與媒體直連',
    '粘贴网易云、哔哩哔哩链接或媒体直链': '貼上網易雲、嗶哩嗶哩連結或媒體直連',
    '识别': '辨識',
    '支持：网易云单曲、歌单、专辑、MV；哔哩哔哩视频与直播；mp3、mp4、m3u8 等直链。':
        '支援：網易雲單曲、歌單、專輯、MV；嗶哩嗶哩影片與直播；mp3、mp4、m3u8 等直連。',
    '最近点播': '最近點播',
    '点播过的内容会出现在这里': '點播過的內容會出現在這裡',
    '已识别 · {label}': '已辨識 · {label}',
    '查看列表': '查看清單',
    '点播': '點播',
    '时长（秒）：': '時長（秒）：',
    '直链': '直連',
    '再次点播{title}': '再次點播{title}',

    // Favorites Tab
    '{count} 项': '{count} 項',
    '全部': '全部',
    '歌单与专辑': '歌單與專輯',
    '还没有收藏。在搜索结果上点星标，它们会出现在这里':
        '還沒有收藏。在搜尋結果上點星號，它們會出現在這裡',
    '当前分类下还没有收藏': '目前分類下還沒有收藏',

    // Collection Page & Result Row
    '多 P 视频': '多 P 影片',
    '共 {count} P': '共 {count} P',
    '{count} 首': '{count} 首',
    '共 {count}P': '共 {count}P',
    '返回搜索结果': '返回搜尋結果',
    '取消收藏': '取消收藏',
    '加载更多（剩余 {count} 首）': '載入更多（剩餘 {count} 首）',
    '已选 {count} 首': '已選 {count} 首',
    '取消全选': '取消全選',
    '全选': '全選',
    '点播所选': '點播所選',
    '停止': '停止',
    '可以关闭窗口，点播会在后台继续。': '可以關閉視窗，點播會在背景繼續。',
    '无版权': '無版權',
    '顺序': '順序',
    '乱序': '亂序',
    '选集': '選集',
    '打开{title}': '開啟{title}',
    '点播{title}': '點播{title}',

    // Bilibili Login Dialog
    '正在获取二维码…': '正在取得 QR Code…',
    '请使用哔哩哔哩 App 扫码登录': '請使用嗶哩嗶哩 App 掃碼登入',
    '登录凭据仅保存在本机扩展私有存储，直接发往哔哩哔哩官方接口，不经过任何第三方服务器，也不会出现在“导出设置”中。':
        '登入憑證僅儲存在本機擴充功能私有儲存空間，直接傳送至嗶哩嗶哩官方介面，不經過任何第三方伺服器，也不會出現在「匯出設定」中。',
    '重试获取二维码': '重試取得 QR Code',
    '刷新二维码': '重新整理 QR Code',
    '或粘贴 Cookie': '或貼上 Cookie',

    // Shuffle Range Dialog
    '随机权重': '隨機權重',
    '按条目等权': '按項目等權',
    '按曲目等权': '按曲目等權',
    '收起': '收合',
    '选曲': '選曲',
    '确定': '確定',

    // Sync Setup Dialog
    '收藏会在本机用 AES-256-GCM 端到端加密后再上传，与网页版点歌台互通。口令不会保存；派生出的本机密钥保存在应用数据目录，可随时通过“忘记本机密钥”清除。':
        '收藏會在本機以 AES-256-GCM 端對端加密後再上傳，與網頁版點歌台互通。口令不會儲存；衍生的本機金鑰儲存在應用程式資料目錄，可隨時透過「忘記本機金鑰」清除。',
    '同步口令': '同步口令',
    '输入同步口令': '輸入同步口令',
    '预览': '預覽',
    '云端尚无数据，将直接上传本地 {count} 项收藏':
        '雲端尚無資料，將直接上傳本機 {count} 項收藏',
    '检测到旧版 v1 加密快照，上传时将自动升级为 v2 格式。':
        '偵測到舊版 v1 加密快照，上傳時將自動升級為 v2 格式。',
    '正在上传…': '正在上傳…',
    '合并并上传': '合併並上傳',
    '加密并上传': '加密並上傳',

    // Batch Service & Request Service
    '正在准备《{title}》': '正在準備《{title}》',
    '正在点播《{title}》': '正在點播《{title}》',
    '已点播完《{title}》': '已點播完《{title}》',
    '已停止《{title}》': '已停止《{title}》',
    '点播失败《{title}》': '點播失敗《{title}》',
    '{title}·所选 {count} 首': '{title}·所選 {count} 首',
    '🎵 已提交点播 **《{title}》**，共 **{total}** 项':
        '🎵 已提交點播 **《{title}》**，共 **{total}** 項',
    '🎵 《{title}》已取消，未提交曲目': '🎵 《{title}》已取消，未提交曲目',
    '🎵 《{title}》已停止，实际提交 **{sent}** / {total} 项':
        '🎵 《{title}》已停止，實際提交 **{sent}** / {total} 項',
    '🎵 《{title}》因错误中断，实际提交 **{sent}** / {total} 项':
        '🎵 《{title}》因錯誤中斷，實際提交 **{sent}** / {total} 項',
    '这张歌单正在点播中': '這張歌單正在點播中',
    '已有批量任务正在进行，请先停止': '已有批次任務正在進行，請先停止',
    '当前无法点播': '目前無法點播',
    '已跳过 {count} 首无版权曲目': '已跳過 {count} 首無版權曲目',
    '不支持的数据源：{source}': '不支援的資料來源：{source}',
    '已点播《{title}》': '已點播《{title}》',

    // Favorites Store & Input Trigger
    '该类型不支持收藏：{source}/{kind}': '該類型不支援收藏：{source}/{kind}',
    '该链接是歌单或多 P 视频，请打开点播影音选择':
        '該連結是歌單或多 P 影片，請開啟點播影音選擇',

    // Loop & Shuffle Controllers
    '已开启单曲循环': '已開啟單曲循環',
    '已关闭单曲循环': '已關閉單曲循環',
    '已切换房间，单曲循环已关闭': '已切換房間，單曲循環已關閉',
    '连接已断开，单曲循环已关闭': '連線已中斷，單曲循環已關閉',
    '当前曲目由他人点播，暂不自动续播': '目前曲目由他人點播，暫不自動續播',
    '共 {count} 首可随机': '共 {count} 首可隨機',
    '已开启收藏随机': '已開啟收藏隨機',
    '已关闭收藏随机': '已關閉收藏隨機',
    '已切换房间，收藏随机已关闭': '已切換房間，收藏隨機已關閉',
    '连接已断开，收藏随机已关闭': '連線已中斷，收藏隨機已關閉',
    '连续 5 首无法播放，已停止随机': '連續 5 首無法播放，已停止隨機',
    '不支持随机播放的来源：{source}': '不支援隨機播放的來源：{source}',

    // Cloud Sync Manager, Client & Crypto
    '合并预览：云端 {remote} / 本地 {local} / 合并后 {merged}':
        '合併預覽：雲端 {remote} / 本機 {local} / 合併後 {merged}',
    '请输入同步口令': '請輸入同步口令',
    '已开启云端同步': '已開啟雲端同步',
    '缺少本机同步密钥，请重新开启云端同步': '缺少本機同步金鑰，請重新開啟雲端同步',
    '云端同步完成': '雲端同步完成',
    '云端快照更新过于频繁，本次同步未完成，请稍后再试':
        '雲端快照更新過於頻繁，本次同步未完成，請稍後再試',
    '已关闭云端同步': '已關閉雲端同步',
    '已清空云端收藏快照': '已清空雲端收藏快照',
    '已忘记本机同步密钥': '已忘記本機同步金鑰',
    '尚未同步': '尚未同步',
    '已开启 · 上次同步：{time} · 本机密钥保存在应用数据目录':
        '已開啟 · 上次同步：{time} · 本機金鑰儲存在應用程式資料目錄',
    '云端快照存在更新冲突': '雲端快照存在更新衝突',
    '云端返回了无法解析的数据': '雲端回傳了無法解析的資料',
    '云端快照格式不正确': '雲端快照格式不正確',
    '云端收藏包已满 512KB，请联系铭': '雲端收藏包已滿 512KB，請聯絡銘',
    '云端同步服务繁忙，请稍后再试': '雲端同步服務繁忙，請稍後再試',
    '云同步请求失败（HTTP {status}）': '雲端同步請求失敗（HTTP {status}）',
    '同步口令不正确，云端数据未被修改': '同步口令不正確，雲端資料未被修改',
    'writer 设备标识格式非法': 'writer 裝置識別碼格式無效',
    '不支持的信封版本：{v}': '不支援的信封版本：{v}',
    'v2 信封键集合不符合规格': 'v2 信封鍵集合不符合規格',
    '信封 writer 格式非法': '信封 writer 格式無效',
    '信封加密算法不受支持': '信封加密演算法不受支援',
    '信封缺少 kdf 字段': '信封缺少 kdf 欄位',
    'kdf 键集合不符合规格': 'kdf 鍵集合不符合規格',
    '信封 KDF 算法不受支持': '信封 KDF 演算法不受支援',
    'KDF 迭代次数低于安全下限 100000': 'KDF 疊代次數低於安全下限 100000',
    'salt 长度必须为 32 字节': 'salt 長度必須為 32 位元組',
    'wrapped 键集合不符合规格': 'wrapped 鍵集合不符合規格',
    '密文长度不足': '密文長度不足',
    'updatedAt 非法': 'updatedAt 無效',
    '信封时间戳超出未来 10 分钟限制': '信封時間戳超出未來 10 分鐘限制',
    'itemCount 非法': 'itemCount 無效',
    '检测到旧版加密快照，请重新输入同步口令':
        '偵測到舊版加密快照，請重新輸入同步口令',
    '同步口令或密钥已变更，请重新开启同步': '同步口令或金鑰已變更，請重新開啟同步',
    '解密后的快照格式不正确': '解密後的快照格式不正確',
    '字段 {name} 缺失': '欄位 {name} 缺失',
    '字段 {name} 长度必须为 {len} 字节': '欄位 {name} 長度必須為 {len} 位元組',
    '字段 {name} 不是合法的 Base64': '欄位 {name} 不是有效的 Base64',
    '云端快照缺少 items 列表': '雲端快照缺少 items 清單',

    // Radio Source
    '{name} - 电台 - {minutes} 分钟': '{name} - 電台 - {minutes} 分鐘',
    '电台 · {minutes} 分钟 · 320 kbps': '電台 · {minutes} 分鐘 · 320 kbps',

    // Link Resolver
    '请输入或粘贴链接': '請輸入或貼上連結',
    '链接格式无效': '連結格式無效',
    '无法识别这条哔哩哔哩链接': '無法辨識這條嗶哩嗶哩連結',
    '暂不支持这个格式的媒体直链': '暫不支援這個格式的媒體直連',
    '无法识别这条网易云音乐链接': '無法辨識這條網易雲音樂連結',
    '链接中缺少网易云条目 ID': '連結中缺少網易雲項目 ID',
    '网易云歌单': '網易雲歌單',
    '网易云专辑': '網易雲專輯',
    '网易云 MV': '網易雲 MV',
    '未找到这首网易云歌曲': '未找到這首網易雲歌曲',
    '网易云单曲': '網易雲單曲',
    '哔哩哔哩多 P 视频': '嗶哩嗶哩多 P 影片',
    '哔哩哔哩视频': '嗶哩嗶哩影片',
    '无法识别这条哔哩哔哩直播链接': '無法辨識這條嗶哩嗶哩直播連結',
    '哔哩哔哩直播': '嗶哩嗶哩直播',
    '哔哩哔哩直播 {roomId}': '嗶哩嗶哩直播 {roomId}',
    '直播流': '直播串流',
    '视频直链': '影片直連',
    '音频直链': '音訊直連',
    '直播直链': '直播直連',

    // Bilibili Login, API, Source, Live, Stream Picker
    '获取登录二维码失败（HTTP {status}）': '取得登入 QR Code 失敗（HTTP {status}）',
    '获取登录二维码失败': '取得登入 QR Code 失敗',
    '轮询扫码状态失败（HTTP {status}）': '輪詢掃碼狀態失敗（HTTP {status}）',
    '轮询扫码状态失败': '輪詢掃碼狀態失敗',
    '长时间未确认，已刷新二维码': '長時間未確認，已重新整理 QR Code',
    '已扫码，请在手机端确认登录': '已掃碼，請在手機端確認登入',
    '二维码已过期，正在刷新…': 'QR Code 已過期，正在重新整理…',
    '登录成功，用户名：{name}': '登入成功，使用者名稱：{name}',
    '扫码登录失败（{code}）': '掃碼登入失敗（{code}）',
    'Cookie 中缺少 SESSDATA': 'Cookie 中缺少 SESSDATA',
    '已退出哔哩哔哩账号': '已登出嗶哩嗶哩帳號',
    '未获取到有效的登录 Cookie（SESSDATA）': '未取得有效的登入 Cookie（SESSDATA）',
    'Cookie 无效或已过期，请重新复制': 'Cookie 無效或已過期，請重新複製',
    '已登录': '已登入',
    '已登录：{name}': '已登入：{name}',
    '哔哩哔哩请求失败（HTTP {status}）': '嗶哩嗶哩請求失敗（HTTP {status}）',
    '搜索失败，接口被风控，请在点歌台设置里登录哔哩哔哩账号':
        '搜尋失敗，介面遭到風控，請在點歌台設定裡登入嗶哩嗶哩帳號',
    '哔哩哔哩接口错误（{code}）': '嗶哩嗶哩介面錯誤（{code}）',
    '哔哩哔哩返回空响应': '嗶哩嗶哩回傳空回應',
    '哔哩哔哩响应格式异常': '嗶哩嗶哩回應格式異常',
    '无法确定有效的分集': '無法確定有效的分集',
    '未找到分P: P{page}': '未找到分P：P{page}',
    '获取播放地址失败': '取得播放網址失敗',
    '获取直播流失败': '取得直播串流失敗',
    '直播间当前不可播放': '直播間目前無法播放',
    '直播间尚未开播': '直播間尚未開播',
    '获取视频流失败，可能是付费内容': '取得影片串流失敗，可能是付費內容',

    // NetEase API & Source
    '歌单不存在或已删除': '歌單不存在或已刪除',
    '专辑不存在或已删除': '專輯不存在或已刪除',
    '获取 MV 播放地址失败': '取得 MV 播放網址失敗',
    '获取 MV 详情失败': '取得 MV 詳情失敗',
    '网易云请求超时，请稍后重试': '網易雲請求逾時，請稍後重試',
    '网易云风控校验，请稍后重试': '網易雲風控驗證，請稍後重試',
    '网易云请求失败（HTTP {status}）': '網易雲請求失敗（HTTP {status}）',
    '网易云响应格式异常': '網易雲回應格式異常',
    '网易云接口返回错误（{code}）': '網易雲介面回傳錯誤（{code}）',
    '《{title}》暂无版权，已跳过': '《{title}》暫無版權，已跳過',
  };

  /// English (en_US) complete translation table.
  static const Map<String, String> enUsStrings = <String, String>{
    // Manifest & Metadata
    '点歌台': 'Media Station',
    '接管“点播影音”：网易云与哔哩哔哩搜索、收藏、批量点播。':
        'Replaces Request Media with NetEase Cloud Music & Bilibili search, favorites, and batch requests.',
    '铭（原作）· 客户端移植': 'Ming (Original) · Client Port',
    '点播剪贴板里的链接': 'Request link from clipboard',
    '单曲循环': 'Single Repeat',
    '收藏随机': 'Favorites Shuffle',

    // Manifest Settings: Sections
    '常规': 'General',
    '网易云音乐': 'NetEase Cloud Music',
    '哔哩哔哩': 'Bilibili',
    '自动续播': 'Auto-Play',
    '电台': 'Radio',
    '云端同步': 'Cloud Sync',
    '关于': 'About',

    // Manifest Settings: Titles
    '点播播报': 'Request Announcement',
    '批量点播间隔': 'Batch Request Interval',
    '输入框触发': 'Composer Trigger',
    '歌词': 'Lyrics',
    '视频画质': 'Video Quality',
    '获取格式': 'Stream Format',
    '直播画质': 'Live Quality',
    '直播点播时长': 'Live Request Duration',
    '账号': 'Account',
    '随机范围': 'Shuffle Range',
    '网络电台': 'Internet Radio',
    '电台点播时长': 'Radio Request Duration',
    '立即同步': 'Sync Now',
    '同步服务器': 'Sync Server',
    '清空云端': 'Clear Cloud',
    '忘记本机密钥': 'Forget Local Key',
    '原作者：铭': 'Original Author: Ming',

    // Manifest Settings: Subtitles
    '未登录（最高 480P）': 'Not signed in (max 480P)',
    '共 0 首可随机': '0 tracks available for shuffle',
    'Listen.moe · Vocaloid Radio': 'Listen.moe · Vocaloid Radio',
    '未开启 · 本机密钥保存在应用数据目录':
        'Disabled · Local key stored in app data directory',
    '删除云端保存的加密收藏快照':
        'Delete the encrypted favorites snapshot stored in the cloud',
    '本机密钥保存在应用数据目录，清除后需重新输入口令':
        'Local key is stored in the app data directory; clearing it requires re-entering your passphrase',
    '基于 IIROSE-MEDIA-WEB 项目移植':
        'Ported from the IIROSE-MEDIA-WEB project',

    // Manifest Settings: Units, Button Labels, Options
    '秒': 'sec',
    '登录': 'Sign In',
    '选择': 'Select',
    '选择电台': 'Choose Station',
    '开启': 'Enable',
    '同步': 'Sync',
    '清空': 'Clear',
    '忘记': 'Forget',
    '项目主页': 'Homepage',
    '发卡片': 'Send Card',
    '静默': 'Silent',
    '批量总结': 'Batch Summary',
    '关闭': 'Off',
    '@链接 直接点播': '@link instant request',
    '原文': 'Original',
    '翻译': 'Translation',
    '原文 + 翻译': 'Original + Translation',
    '杜比视界': 'Dolby Vision',
    '混合': 'Mixed',
    '超清': 'Ultra HD',
    '原画': 'Original',

    // Plugin Commands, Dialogs & Confirmations
    '关闭单曲循环': 'Disable Single Repeat',
    '关闭收藏随机': 'Disable Favorites Shuffle',
    '打开点歌台项目主页': 'Open Media Station homepage',
    '哔哩哔哩账号': 'Bilibili Account',
    '退出哔哩哔哩账号': 'Sign Out of Bilibili',
    '退出后将清除本机保存的哔哩哔哩登录凭据。':
        'Signing out will remove your saved local Bilibili login credentials.',
    '退出登录': 'Sign Out',
    '登录哔哩哔哩': 'Sign In to Bilibili',
    '选择收藏随机范围': 'Choose Favorites Shuffle Range',
    '关闭云端同步': 'Disable Cloud Sync',
    '关闭后将停止自动上传与拉取，本机收藏不受影响。':
        'Automatic uploads and pulls will stop. Local favorites will not be affected.',
    '关闭同步': 'Disable Sync',
    '开启云端同步': 'Enable Cloud Sync',
    '尚未开启云端同步': 'Cloud sync is not enabled yet',
    '清空云端收藏': 'Clear Cloud Favorites',
    '确定删除云端保存的加密收藏快照吗？此操作无法撤销。':
        'Delete the encrypted favorites snapshot stored in the cloud? This action cannot be undone.',
    '将删除应用数据目录中保存的本机同步密钥并关闭同步，云端数据不受影响。':
        'This removes the local sync key from the app data directory and disables sync. Cloud data will not be affected.',
    '忘记密钥': 'Forget Key',
    '选择网络电台': 'Choose Internet Radio',
    '剪贴板里没有可点播的链接': 'No playable link found in clipboard',
    '剪贴板里是歌单或多 P 链接，请打开点播影音查看列表':
        'Clipboard contains a playlist or multi-part video link; open Request Media to view the list',
    '未识别出可点播的条目': 'No requestable item recognized',

    // Main Dialog & Tabs
    '搜索': 'Search',
    '收藏': 'Favorites',
    '链接': 'Link',
    '已收藏《{title}》': 'Added "{title}" to favorites',
    '已取消收藏《{title}》': 'Removed "{title}" from favorites',

    // Search Tab
    '搜索，或粘贴链接、BV 号': 'Search, or paste a link or BV ID',
    '搜索，或粘贴链接': 'Search, or paste a link',
    '视频': 'Video',
    '直播': 'Live',
    '单曲': 'Song',
    '专辑': 'Album',
    '歌单': 'Playlist',
    '重试': 'Retry',
    '搜索歌曲、专辑、歌单或 MV，也可以直接粘贴链接':
        'Search songs, albums, playlists, or MVs, or paste a link directly',
    '没有找到“{keyword}”。换个关键词，或换一个来源试试':
        'No results for "{keyword}". Try another keyword or switch source',
    '未登录哔哩哔哩，最高 480P。': 'Not signed in to Bilibili — max 480P.',
    '去登录': 'Sign In',
    '第 {page} / {total} 页': 'Page {page} / {total}',
    '上一页': 'Previous page',
    '下一页': 'Next page',
    '网易云': 'NetEase',

    // Link Tab
    '暂不支持这个网站的链接': 'Links from this website are not supported',
    '暂不支持这个网站的链接。支持网易云、哔哩哔哩与媒体直链':
        'Links from this website are not supported. Supports NetEase, Bilibili, and direct media links',
    '粘贴网易云、哔哩哔哩链接或媒体直链':
        'Paste a NetEase, Bilibili, or direct media link',
    '识别': 'Resolve',
    '支持：网易云单曲、歌单、专辑、MV；哔哩哔哩视频与直播；mp3、mp4、m3u8 等直链。':
        'Supports: NetEase songs, playlists, albums, MVs; Bilibili videos & livestreams; direct links such as mp3, mp4, m3u8.',
    '最近点播': 'Recent Requests',
    '点播过的内容会出现在这里': 'Your requested media will appear here',
    '已识别 · {label}': 'Resolved · {label}',
    '查看列表': 'View List',
    '点播': 'Request',
    '时长（秒）：': 'Duration (s):',
    '直链': 'Direct',
    '再次点播{title}': 'Request "{title}" again',

    // Favorites Tab
    '{count} 项': '{count} items',
    '全部': 'All',
    '歌单与专辑': 'Playlists & Albums',
    '还没有收藏。在搜索结果上点星标，它们会出现在这里':
        'No favorites yet. Tap the star on search results to save them here',
    '当前分类下还没有收藏': 'No favorites in this category',

    // Collection Page & Result Row
    '多 P 视频': 'Multi-part Video',
    '共 {count} P': '{count} parts',
    '{count} 首': '{count} tracks',
    '共 {count}P': '{count} parts',
    '返回搜索结果': 'Back to results',
    '取消收藏': 'Remove favorite',
    '加载更多（剩余 {count} 首）': 'Load more ({count} remaining)',
    '已选 {count} 首': '{count} selected',
    '取消全选': 'Deselect All',
    '全选': 'Select All',
    '点播所选': 'Request Selected',
    '停止': 'Stop',
    '可以关闭窗口，点播会在后台继续。':
        'You can close this window; requests will continue in the background.',
    '无版权': 'Unavailable',
    '顺序': 'In Order',
    '乱序': 'Shuffle',
    '选集': 'Parts',
    '打开{title}': 'Open {title}',
    '点播{title}': 'Request {title}',

    // Bilibili Login Dialog
    '正在获取二维码…': 'Loading QR code…',
    '请使用哔哩哔哩 App 扫码登录': 'Scan with the Bilibili app to sign in',
    '登录凭据仅保存在本机扩展私有存储，直接发往哔哩哔哩官方接口，不经过任何第三方服务器，也不会出现在“导出设置”中。':
        'Login credentials are stored locally in extension private storage and sent directly to Bilibili official APIs without any third-party servers. They are never included in exported settings.',
    '重试获取二维码': 'Retry QR Code',
    '刷新二维码': 'Refresh QR Code',
    '或粘贴 Cookie': 'Or paste Cookie',

    // Shuffle Range Dialog
    '随机权重': 'Shuffle Weight',
    '按条目等权': 'Equal per Entry',
    '按曲目等权': 'Equal per Track',
    '收起': 'Collapse',
    '选曲': 'Tracks',
    '确定': 'OK',

    // Sync Setup Dialog
    '收藏会在本机用 AES-256-GCM 端到端加密后再上传，与网页版点歌台互通。口令不会保存；派生出的本机密钥保存在应用数据目录，可随时通过“忘记本机密钥”清除。':
        'Favorites are end-to-end encrypted locally with AES-256-GCM before upload and are compatible with the web Media Station. Your passphrase is never saved; the derived local key is stored in the app data directory and can be removed anytime via "Forget Local Key".',
    '同步口令': 'Sync Passphrase',
    '输入同步口令': 'Enter sync passphrase',
    '预览': 'Preview',
    '云端尚无数据，将直接上传本地 {count} 项收藏':
        'No cloud data yet — will upload {count} local favorites',
    '检测到旧版 v1 加密快照，上传时将自动升级为 v2 格式。':
        'Legacy v1 encrypted snapshot detected; it will be upgraded to v2 on upload.',
    '正在上传…': 'Uploading…',
    '合并并上传': 'Merge & Upload',
    '加密并上传': 'Encrypt & Upload',

    // Batch Service & Request Service
    '正在准备《{title}》': 'Preparing "{title}"',
    '正在点播《{title}》': 'Requesting "{title}"',
    '已点播完《{title}》': 'Finished requesting "{title}"',
    '已停止《{title}》': 'Stopped "{title}"',
    '点播失败《{title}》': 'Failed to request "{title}"',
    '{title}·所选 {count} 首': '{title} · {count} selected',
    '🎵 已提交点播 **《{title}》**，共 **{total}** 项':
        '🎵 Requested **{title}** ({total} items)',
    '🎵 《{title}》已取消，未提交曲目':
        '🎵 {title} cancelled — no tracks submitted',
    '🎵 《{title}》已停止，实际提交 **{sent}** / {total} 项':
        '🎵 {title} stopped — submitted **{sent}** / {total} items',
    '🎵 《{title}》因错误中断，实际提交 **{sent}** / {total} 项':
        '🎵 {title} interrupted by error — submitted **{sent}** / {total} items',
    '这张歌单正在点播中': 'This playlist is already being requested',
    '已有批量任务正在进行，请先停止':
        'Another batch task is already running; please stop it first',
    '当前无法点播': 'Cannot request media right now',
    '已跳过 {count} 首无版权曲目': 'Skipped {count} unavailable tracks',
    '不支持的数据源：{source}': 'Unsupported media source: {source}',
    '已点播《{title}》': 'Requested "{title}"',

    // Favorites Store & Input Trigger
    '该类型不支持收藏：{source}/{kind}':
        'Favorites not supported for this type: {source}/{kind}',
    '该链接是歌单或多 P 视频，请打开点播影音选择':
        'This link is a playlist or multi-part video; open Request Media to select tracks',

    // Loop & Shuffle Controllers
    '已开启单曲循环': 'Single repeat enabled',
    '已关闭单曲循环': 'Single repeat disabled',
    '已切换房间，单曲循环已关闭': 'Room changed; single repeat disabled',
    '连接已断开，单曲循环已关闭': 'Disconnected; single repeat disabled',
    '当前曲目由他人点播，暂不自动续播':
        'Current track was requested by someone else; auto-play paused',
    '共 {count} 首可随机': '{count} tracks available for shuffle',
    '已开启收藏随机': 'Favorites shuffle enabled',
    '已关闭收藏随机': 'Favorites shuffle disabled',
    '已切换房间，收藏随机已关闭': 'Room changed; favorites shuffle disabled',
    '连接已断开，收藏随机已关闭': 'Disconnected; favorites shuffle disabled',
    '连续 5 首无法播放，已停止随机':
        '5 consecutive tracks failed to play; shuffle stopped',
    '不支持随机播放的来源：{source}': 'Unsupported shuffle source: {source}',

    // Cloud Sync Manager, Client & Crypto
    '合并预览：云端 {remote} / 本地 {local} / 合并后 {merged}':
        'Merge preview: Cloud {remote} / Local {local} / Merged {merged}',
    '请输入同步口令': 'Please enter sync passphrase',
    '已开启云端同步': 'Cloud sync enabled',
    '缺少本机同步密钥，请重新开启云端同步':
        'Local sync key missing; please re-enable cloud sync',
    '云端同步完成': 'Cloud sync complete',
    '云端快照更新过于频繁，本次同步未完成，请稍后再试':
        'Cloud snapshot is updating too frequently; sync incomplete, please try again later',
    '已关闭云端同步': 'Cloud sync disabled',
    '已清空云端收藏快照': 'Cloud favorites snapshot cleared',
    '已忘记本机同步密钥': 'Local sync key forgotten',
    '尚未同步': 'Not synced yet',
    '已开启 · 上次同步：{time} · 本机密钥保存在应用数据目录':
        'Enabled · Last sync: {time} · Local key stored in app data directory',
    '云端快照存在更新冲突': 'Cloud snapshot update conflict',
    '云端返回了无法解析的数据': 'Cloud returned unparseable data',
    '云端快照格式不正确': 'Invalid cloud snapshot format',
    '云端收藏包已满 512KB，请联系铭':
        'Cloud favorites storage is full (512KB limit); please contact Ming',
    '云端同步服务繁忙，请稍后再试':
        'Cloud sync service is busy; please try again later',
    '云同步请求失败（HTTP {status}）':
        'Cloud sync request failed (HTTP {status})',
    '同步口令不正确，云端数据未被修改':
        'Incorrect sync passphrase; cloud data was not modified',
    'writer 设备标识格式非法': 'Invalid writer device ID format',
    '不支持的信封版本：{v}': 'Unsupported envelope version: {v}',
    'v2 信封键集合不符合规格': 'v2 envelope keys do not match specification',
    '信封 writer 格式非法': 'Invalid envelope writer format',
    '信封加密算法不受支持': 'Unsupported envelope cipher algorithm',
    '信封缺少 kdf 字段': 'Envelope missing kdf field',
    'kdf 键集合不符合规格': 'kdf keys do not match specification',
    '信封 KDF 算法不受支持': 'Unsupported envelope KDF algorithm',
    'KDF 迭代次数低于安全下限 100000':
        'KDF iterations below minimum threshold (100000)',
    'salt 长度必须为 32 字节': 'salt must be 32 bytes',
    'wrapped 键集合不符合规格': 'wrapped keys do not match specification',
    '密文长度不足': 'Ciphertext too short',
    'updatedAt 非法': 'Invalid updatedAt',
    '信封时间戳超出未来 10 分钟限制':
        'Envelope timestamp exceeds 10-minute future skew limit',
    'itemCount 非法': 'Invalid itemCount',
    '检测到旧版加密快照，请重新输入同步口令':
        'Legacy encrypted snapshot detected; please re-enter your sync passphrase',
    '同步口令或密钥已变更，请重新开启同步':
        'Sync passphrase or key has changed; please re-enable sync',
    '解密后的快照格式不正确': 'Invalid decrypted snapshot format',
    '字段 {name} 缺失': 'Missing field: {name}',
    '字段 {name} 长度必须为 {len} 字节': 'Field {name} must be {len} bytes',
    '字段 {name} 不是合法的 Base64': 'Field {name} is not valid Base64',
    '云端快照缺少 items 列表': 'Cloud snapshot missing items list',

    // Radio Source
    '{name} - 电台 - {minutes} 分钟': '{name} - Radio - {minutes} min',
    '电台 · {minutes} 分钟 · 320 kbps': 'Radio · {minutes} min · 320 kbps',

    // Link Resolver
    '请输入或粘贴链接': 'Please enter or paste a link',
    '链接格式无效': 'Invalid link format',
    '无法识别这条哔哩哔哩链接': 'Unrecognized Bilibili link',
    '暂不支持这个格式的媒体直链':
        'Direct media links in this format are not supported',
    '无法识别这条网易云音乐链接': 'Unrecognized NetEase Cloud Music link',
    '链接中缺少网易云条目 ID': 'Missing NetEase item ID in link',
    '网易云歌单': 'NetEase Playlist',
    '网易云专辑': 'NetEase Album',
    '网易云 MV': 'NetEase MV',
    '未找到这首网易云歌曲': 'NetEase song not found',
    '网易云单曲': 'NetEase Song',
    '哔哩哔哩多 P 视频': 'Bilibili Multi-part Video',
    '哔哩哔哩视频': 'Bilibili Video',
    '无法识别这条哔哩哔哩直播链接': 'Unrecognized Bilibili Live link',
    '哔哩哔哩直播': 'Bilibili Live',
    '哔哩哔哩直播 {roomId}': 'Bilibili Live {roomId}',
    '直播流': 'Live Stream',
    '视频直链': 'Direct Video',
    '音频直链': 'Direct Audio',
    '直播直链': 'Direct Live Stream',

    // Bilibili Login, API, Source, Live, Stream Picker
    '获取登录二维码失败（HTTP {status}）':
        'Failed to fetch login QR code (HTTP {status})',
    '获取登录二维码失败': 'Failed to fetch login QR code',
    '轮询扫码状态失败（HTTP {status}）':
        'Failed to poll QR status (HTTP {status})',
    '轮询扫码状态失败': 'Failed to poll QR status',
    '长时间未确认，已刷新二维码': 'Confirmation timed out; QR code refreshed',
    '已扫码，请在手机端确认登录':
        'QR code scanned; please confirm on your phone',
    '二维码已过期，正在刷新…': 'QR code expired; refreshing…',
    '登录成功，用户名：{name}': 'Signed in as {name}',
    '扫码登录失败（{code}）': 'QR sign-in failed ({code})',
    'Cookie 中缺少 SESSDATA': 'Cookie is missing SESSDATA',
    '已退出哔哩哔哩账号': 'Signed out of Bilibili',
    '未获取到有效的登录 Cookie（SESSDATA）':
        'Failed to obtain valid login Cookie (SESSDATA)',
    'Cookie 无效或已过期，请重新复制':
        'Cookie is invalid or expired; please copy it again',
    '已登录': 'Signed in',
    '已登录：{name}': 'Signed in: {name}',
    '哔哩哔哩请求失败（HTTP {status}）':
        'Bilibili request failed (HTTP {status})',
    '搜索失败，接口被风控，请在点歌台设置里登录哔哩哔哩账号':
        'Search blocked by Bilibili rate-limit; please sign in to Bilibili in Media Station settings',
    '哔哩哔哩接口错误（{code}）': 'Bilibili API error ({code})',
    '哔哩哔哩返回空响应': 'Empty response from Bilibili',
    '哔哩哔哩响应格式异常': 'Invalid response format from Bilibili',
    '无法确定有效的分集': 'Unable to determine a valid episode/part',
    '未找到分P: P{page}': 'Part not found: P{page}',
    '获取播放地址失败': 'Failed to fetch stream URL',
    '获取直播流失败': 'Failed to fetch live stream',
    '直播间当前不可播放': 'Live room is currently unavailable',
    '直播间尚未开播': 'Live room is currently offline',
    '获取视频流失败，可能是付费内容':
        'Failed to fetch video stream; it may require a paid subscription',

    // NetEase API & Source
    '歌单不存在或已删除': 'Playlist does not exist or has been deleted',
    '专辑不存在或已删除': 'Album does not exist or has been deleted',
    '获取 MV 播放地址失败': 'Failed to fetch MV stream URL',
    '获取 MV 详情失败': 'Failed to fetch MV details',
    '网易云请求超时，请稍后重试': 'NetEase request timed out; please try again',
    '网易云风控校验，请稍后重试':
        'NetEase rate-limit check triggered; please try again later',
    '网易云请求失败（HTTP {status}）': 'NetEase request failed (HTTP {status})',
    '网易云响应格式异常': 'Invalid response format from NetEase',
    '网易云接口返回错误（{code}）': 'NetEase API error ({code})',
    '《{title}》暂无版权，已跳过':
        '"{title}" is unavailable due to copyright and was skipped',
  };
}
