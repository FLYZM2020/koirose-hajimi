# Hajimi 点歌台

KoiROSE 房间点歌插件，支持网易云音乐、QQ 音乐和哔哩哔哩，提供歌曲搜索、歌单浏览、收藏与批量点播。

## 1.4.12 更新内容

- **修复 QQ 音乐点歌直链获取与误杀问题**：`UrlGetVkey` 改用标准单倍 `mediaMid` 文件名并在单次请求内批量查询完整音质链，移除报错「必须请求加密文件」的 `GetEVkey` 通道，最坏请求数从 12 次降至 1–2 次；优先选用 `*.stream.qqmusic.qq.com` CDN 域名；音频探测仅在明确 4xx/5xx 或返回 HTML/JSON 错误页时降级/回退，不再因沙箱 302 重定向拦截或短超时误杀可播直链。
- **修复 QQ 音乐歌单与收藏拉取异常**：按 `disstid` 查歌单时不再混传 `dirid` 与当前账号 `enc_host_uin`；补齐内层 `data.code` 与隐私歌单空响应回退 `CgiGetDiss` 逻辑；`_genericComm` 补全 `uin`/`guid`/`g_tk` 与整型 `tmeLoginType`；兼容 `fcg_user_created_diss` 的 `totoal` 拼写并自动回收 `encrypt_uin` 规避 `80050`；白名单新增 `music-file.y.qq.com` 修复新版自建歌单封面。
- **全面优化点歌台 UI 交互**：
  - 歌单内页新增歌手名/专辑名副标题、QQ `VIP` 徽章、右侧单曲一键直点按钮、歌单内即时搜索、每日推荐刷新按钮与可取消的加载提示页。
  - 搜索页顶部拆为清晰的来源/快捷操作行与类型筛选行，个人歌单模式显示专属条头与空态快捷入口。
  - 歌单/专辑/多 P 视频结果行支持整行点击进入，收藏页新增关键词搜索、全平台/单平台筛选与来源标签，链接页补全 QQ 音乐提示并支持清空历史与整行重播。

## 1.4.11 更新内容

- **修复 QQ 音乐歌单与「我喜欢」拉取不完整**：创建歌单改用新版 `PlaylistBaseRead` 主通道 + 旧版 `fcg_user_created_diss` 自动分页合并，保留 `dirid=201`「我喜欢」在 `tid=0` 时的内置入口并补充 `CgiGetDiss(dirid: 201)` 兜底；收藏歌单改用 `PlaylistFavRead` 与旧版收藏接口双通道分页补全，任一分组失败时给出提示。
- **修复大歌单截断与网易云分页串台**：QQ 歌单详情支持 `song_begin` 循环分页拉取（每页 300 首，上限 9,000 首）与 `DissInfo.CgiGetDiss` 兜底，并限定详情页触底加载仅对网易云歌单生效。
- **支持微信登录态 Cookie 与 `euin` 自动补全**：自动提取并持久化 `encrypt_uin`（`euin`），微信会话自动携带 `wxuin` / `login_type=2`。
- **新增 QQ 音乐「每日推荐」**：接入「每日30首」与雷达/个性电台多级兜底链路，在 QQ 音乐搜索页顶部和「我的歌单」首位提供快捷入口。

## 1.4.10 更新内容

- **修复 QQ 音乐扫码 OAuth 换码失败**：按目标域名精选 `graph.qq.com` 的 `p_skey` 与 Cookie，保持 `check_sig` 参数原始编码不变；修正 `switch=` 表单编码并补全 `Origin`/`Referer` 请求头；支持 `openapi=1010` / `1010_1030` / `update_auth=0` 自动回退，并增强 `code` 提取及安全诊断信息输出。

## 1.4.9 更新内容

- **QQ 音乐 vkey 试听穿透与超时优化**：通道 1 返回 `RS02` 试听链时自动穿透尝试通道 2（`GetEVkey`）与通道 3（`CgiGetVkey`）获取同档完整直链；按单曲/批量预算收紧单次请求超时，减少高音质无权限或弱网时的超时跳过。
- **MV 音轨校验增强**：支持 ISO BMFF 64 位扩展盒（`size == 1`），遇到大 `moov` 或非 faststart（`moov` 位于文件尾）的合法 MP4 时自动补拉对应切片确认音轨，降低误杀率；动态约束候选地址探测耗时以适配批量 3 秒预算。
- **流媒体 CDN 校验完善**：扩展安全播放域名校验至 `*.qqmusic.qq.com` 与 `*.tc.qq.com`，同时对无关联 MV 的普通单曲也执行音频文件头校验，异常错误页自动降级下一音质。
- **链接识别补全**：支持识别 QQ 音乐 MV 链接（PC/移动端）、数字 `songid` 与 `c6.y.qq.com` 分享短链，修正移动端单曲链接被 `id=` 参数误判为歌单的问题。

## 1.4.8 更新内容

安卓从歌单或单曲转到关联 MV 时，默认将带音轨的 MP4 交给音乐播放器，只听声音。可在 QQ 音乐设置中关闭「安卓歌单 MV 使用音乐播放器」切回视频模式。通过 MV 搜索点播仍显示视频。

为减少无效点播，插件向腾讯音乐的播放域名请求文件头。关联 MV 的歌曲检查前 4 KiB 音频数据，视频最多尝试三个地址，检查每个视频前 256 KiB 的音轨信息。无法确认音轨时不提交该视频。网络缓慢、地区限制或音轨索引靠后时，可能跳过实际可播放的视频。

## 1.4.7 更新内容

QQ 音乐 MV 改用 HTTPS 地址，优先选择 H.264 常规清晰度，关闭杜比格式请求，改善安卓端黑屏、无声的兼容性。播放权限和地区限制仍以 QQ 音乐返回的结果为准。

## 1.4.6 更新内容

在 QQ 音乐中选择「MV」即可搜索并点播视频。单曲优先播放音频。仅有 MV 时直接尝试视频，音频不可用时只尝试 QQ 音乐为该歌曲提供的关联 MV。能否播放取决于账号权限、地区和视频源。

批量点播分别给音频和关联 MV 最多 3 秒获取链接。收到明确的失败结果就立即切换，音频和视频都不可用时才跳过。迟到的链接不会补点。

## 1.4.5 更新内容

批量点播时，每首歌最多等待 3 秒获取直链。超时会提示歌名并跳过，迟到的链接不会补点。QQ 音乐只返回试听片段或没有可用链接时也会继续下一首。单曲点播不变。

## 安装

下载 [Hajimi 点歌台 1.4.12](https://github.com/FLYZM2020/koirose-hajimi/releases/download/v1.4.12/Hajimi-1.4.12.rosex)（历史版本可在 [Releases](https://github.com/FLYZM2020/koirose-hajimi/releases) 页面获取），在 KoiROSE 中打开「扩展 → 已安装 → 从文件安装」，选择下载的文件。

本仓库独立维护。插件沿用原 ID `imw.media-station`，与原点歌台不能并存。若已安装相同或更高版本，客户端可能限制覆盖安装。卸载前请先备份收藏和设置。

本包在原版点歌台基础上集成 QQ 音乐音源、网易云扫码登录/个人歌单与 B 站个人收藏夹，保留原有权限类别与署名（1.4.8+ 新增腾讯音乐流媒体域名白名单用于文件头校验，1.4.9 新增 `c6.y.qq.com`、`i.y.qq.com` 用于短链展开与移动端链接识别）。部分内置界面可能仍显示「点歌台」。

## 源码与编译

仓库根目录已包含完整插件源码（`lib/`、`test/`、`manifest.json`、`pubspec.yaml`），可使用 [KoiROSE](https://github.com/KoiROSE-Open-Source/KoiROSE) 工具链直接离线编译：

```bash
dart /path/to/KoiROSE/tool/rosex.dart build . -o Hajimi-1.4.10.rosex
```

## 致谢
感谢 [KoiROSE-Open-Source/KoiROSE-Media-Station](https://github.com/KoiROSE-Open-Source/KoiROSE-Media-Station) 的开发者和贡献者，也感谢铭开源 [IIROSE-MEDIA-WEB](https://github.com/jingming295/IIROSE-MEDIA-WEB)。
