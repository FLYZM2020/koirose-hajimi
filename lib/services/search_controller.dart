import 'package:flutter/foundation.dart';

import '../model/media_item.dart';
import '../sources/bilibili/bilibili_source.dart';
import '../sources/netease/netease_source.dart';
import '../sources/qq/qq_source.dart';

/// 搜索页签状态控制器（来源、类型、批内分页、防乱序请求号，见 §5.1）。
class MediaSearchController extends ChangeNotifier {
  MediaSearchController({
    required this.netease,
    required this.bilibili,
    this.qq,
    this.pageSize = 10,
  });

  final NeteaseSource netease;
  final BilibiliSource bilibili;
  final QqMusicSource? qq;
  final int pageSize;

  String _source = MediaSourceId.netease;
  String _kind = MediaItemKind.song;
  String _keyword = '';
  bool _hasSearched = false;
  bool _loading = false;
  String? _error;
  String _listModeLabel = '';

  int _seq = 0;
  int _page = 1;
  int _totalCount = 0;
  int _loadedBatch = 0;
  bool _hasMoreBatches = false;
  final List<MediaItem> _buffer = <MediaItem>[];
  Future<void> Function()? _lastAction;

  String get source => _source;
  String get kind => _kind;
  String get keyword => _keyword;
  bool get hasSearched => _hasSearched;
  bool get loading => _loading;
  String? get error => _error;
  String get listModeLabel => _listModeLabel;
  bool get isPersonalListMode => _listModeLabel.isNotEmpty;
  int get page => _page;
  int get totalCount => _totalCount;

  int get totalPages {
    final count = _totalCount > _buffer.length ? _totalCount : _buffer.length;
    if (count <= 0) return 1;
    final pages = (count + pageSize - 1) ~/ pageSize;
    return pages < 1 ? 1 : pages;
  }

  List<MediaItem> get currentPageItems {
    final start = (_page - 1) * pageSize;
    if (start >= _buffer.length) return const <MediaItem>[];
    final end = start + pageSize > _buffer.length ? _buffer.length : start + pageSize;
    return _buffer.sublist(start, end);
  }

  bool get canGoPrev => _page > 1 && !_loading;

  bool get canGoNext {
    if (_loading) return false;
    final nextStart = _page * pageSize;
    return nextStart < _buffer.length || _hasMoreBatches;
  }

  void setSource(String nextSource) {
    if (_source == nextSource) return;
    _source = nextSource;
    _kind = nextSource == MediaSourceId.bilibili
        ? MediaItemKind.video
        : MediaItemKind.song;
    _listModeLabel = '';
    _resetResults();
    if (_keyword.isNotEmpty) {
      search(_keyword);
    } else {
      _hasSearched = false;
      _error = null;
      notifyListeners();
    }
  }

  void setKind(String nextKind) {
    if (_kind == nextKind) return;
    _kind = nextKind;
    _listModeLabel = '';
    _resetResults();
    if (_keyword.isNotEmpty) {
      search(_keyword);
    } else {
      _hasSearched = false;
      _error = null;
      notifyListeners();
    }
  }

  /// 退出个人歌单/收藏夹浏览模式，回到搜索空态。
  void clearPersonalList() {
    _seq++;
    _listModeLabel = '';
    _lastAction = null;
    _hasSearched = false;
    _loading = false;
    _error = null;
    _resetResults();
    notifyListeners();
  }

  /// 重试上一次搜索或个人歌单/收藏夹拉取。
  Future<void> retry() async {
    if (_lastAction != null) {
      await _lastAction!();
      return;
    }
    await search(_keyword);
  }

  /// 发起新搜索；递增请求号并丢弃旧请求的晚到结果。
  Future<void> search(String rawKeyword) async {
    final kw = rawKeyword.trim();
    _keyword = kw;
    _listModeLabel = '';
    if (kw.isEmpty) {
      _lastAction = null;
      _seq++;
      _hasSearched = false;
      _loading = false;
      _error = null;
      _resetResults();
      notifyListeners();
      return;
    }
    _lastAction = () => search(kw);

    final reqSeq = ++_seq;
    _hasSearched = true;
    _loading = true;
    _error = null;
    _resetResults();
    notifyListeners();

    try {
      final result = await _fetchBatch(kw, batch: 1);
      if (reqSeq != _seq) return; // 丢弃旧请求结果
      _buffer.addAll(result.items);
      _totalCount = result.totalCount;
      _loadedBatch = result.batch;
      _hasMoreBatches = result.hasMore;
      _page = 1;
      _loading = false;
      notifyListeners();
    } catch (e) {
      if (reqSeq != _seq) return;
      _loading = false;
      _error = e.toString();
      notifyListeners();
    }
  }

  /// 上一页。
  void prevPage() {
    if (!canGoPrev) return;
    _page--;
    notifyListeners();
  }

  /// 下一页：批内直接翻页，超出已缓冲条目时自动拉取下一批。
  Future<void> nextPage() async {
    if (!canGoNext) return;
    final nextStart = _page * pageSize;
    if (nextStart < _buffer.length) {
      _page++;
      notifyListeners();
      return;
    }

    if (!_hasMoreBatches) return;
    final reqSeq = _seq;
    _loading = true;
    _error = null;
    notifyListeners();

    try {
      final result = await _fetchBatch(_keyword, batch: _loadedBatch + 1);
      if (reqSeq != _seq) return;
      _buffer.addAll(result.items);
      if (result.totalCount > _totalCount) {
        _totalCount = result.totalCount;
      }
      _loadedBatch = result.batch;
      _hasMoreBatches = result.hasMore;
      if (_page * pageSize < _buffer.length) {
        _page++;
      }
      _loading = false;
      notifyListeners();
    } catch (e) {
      if (reqSeq != _seq) return;
      _loading = false;
      _error = e.toString();
      notifyListeners();
    }
  }

  /// 在 QQ 音乐来源下直接加载当前登录账号的自建与收藏歌单。
  Future<void> loadMyQqPlaylists() async {
    final qqSource = qq;
    if (qqSource == null) return;
    _lastAction = loadMyQqPlaylists;
    final reqSeq = ++_seq;
    _source = MediaSourceId.qq;
    _kind = MediaItemKind.playlist;
    _listModeLabel = '我的 QQ 音乐歌单';
    _hasSearched = true;
    _loading = true;
    _error = null;
    _resetResults();
    notifyListeners();
    try {
      final items = await qqSource.fetchUserPlaylists();
      if (reqSeq != _seq) return;
      _buffer.addAll(items);
      _totalCount = items.length;
      _loadedBatch = 1;
      _hasMoreBatches = false;
      _page = 1;
      _loading = false;
      notifyListeners();
    } catch (e) {
      if (reqSeq != _seq) return;
      _loading = false;
      _error = e.toString();
      notifyListeners();
    }
  }

  Future<void> loadMyNeteasePlaylists(String uid) async {
    _lastAction = () => loadMyNeteasePlaylists(uid);
    final reqSeq = ++_seq;
    _source = MediaSourceId.netease;
    _kind = MediaItemKind.playlist;
    _listModeLabel = '我的网易云歌单';
    _hasSearched = true;
    _loading = true;
    _error = null;
    _resetResults();
    notifyListeners();
    try {
      var targetUid = uid.trim();
      if (targetUid.isEmpty) {
        final info = await netease.api.accountInfo();
        targetUid = info.userId.trim();
      }
      if (targetUid.isEmpty) {
        throw Exception('未获取到网易云账号 UID，请重新登录');
      }
      final items = await netease.fetchUserPlaylists(targetUid);
      if (reqSeq != _seq) return;
      _buffer.addAll(items);
      _totalCount = items.length;
      _loadedBatch = 1;
      _hasMoreBatches = false;
      _page = 1;
      _loading = false;
      notifyListeners();
    } catch (e) {
      if (reqSeq != _seq) return;
      _loading = false;
      _error = e.toString();
      notifyListeners();
    }
  }

  Future<void> loadMyBiliFavorites({String? mid, String uname = ''}) async {
    _lastAction = () => loadMyBiliFavorites(mid: mid, uname: uname);
    final reqSeq = ++_seq;
    _source = MediaSourceId.bilibili;
    _kind = MediaItemKind.video;
    _listModeLabel = '我的哔哩哔哩收藏夹';
    _hasSearched = true; _loading = true; _error = null; _resetResults(); notifyListeners();
    try {
      final items = await bilibili.fetchUserFavFolders(mid: mid, uname: uname);
      if (reqSeq != _seq) return;
      _buffer.addAll(items); _totalCount = items.length; _loadedBatch = 1; _hasMoreBatches = false; _page = 1; _loading = false; notifyListeners();
    } catch (e) {
      if (reqSeq != _seq) return;
      _loading = false; _error = e.toString(); notifyListeners();
    }
  }

  Future<MediaSearchPage> _fetchBatch(String kw, {required int batch}) {
    if (_source == MediaSourceId.bilibili) {
      return bilibili.search(kw, kind: _kind, batch: batch);
    }
    if (_source == MediaSourceId.qq && qq != null) {
      return qq!.search(kw, kind: _kind, batch: batch);
    }
    return netease.search(kw, kind: _kind, batch: batch);
  }

  void _resetResults() {
    _buffer.clear();
    _page = 1;
    _totalCount = 0;
    _loadedBatch = 0;
    _hasMoreBatches = false;
  }
}
