# Hajimi 点歌台

KoiROSE 房间点歌插件，支持网易云音乐、QQ 音乐和哔哩哔哩，提供歌曲搜索、歌单浏览、收藏与批量点播。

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

下载 [Hajimi 点歌台 1.4.8](https://github.com/FLYZM2020/koirose-hajimi/releases/download/v1.4.8/Hajimi-1.4.8.rosex)（历史版本可在 [Releases](https://github.com/FLYZM2020/koirose-hajimi/releases) 页面获取），在 KoiROSE 中打开「扩展 → 已安装 → 从文件安装」，选择下载的文件。

本仓库独立维护。插件沿用原 ID `imw.media-station`，与原点歌台不能并存。若已安装相同或更高版本，客户端可能限制覆盖安装。卸载前请先备份收藏和设置。

本包在原版点歌台基础上集成 QQ 音乐音源、网易云扫码登录/个人歌单与 B 站个人收藏夹，保留原有权限类别与署名（1.4.8 起新增 `*.stream.tencentmusic.com`、`*.stream.qqmusic.qq.com` 两个流媒体域名白名单用于文件头校验）。部分内置界面可能仍显示「点歌台」。

## 源码与编译

仓库根目录已包含完整插件源码（`lib/`、`test/`、`manifest.json`、`pubspec.yaml`），可使用 [KoiROSE](https://github.com/KoiROSE-Open-Source/KoiROSE) 工具链直接离线编译：

```bash
dart /path/to/KoiROSE/tool/rosex.dart build . -o Hajimi-1.4.8.rosex
```

## 致谢
感谢 [KoiROSE-Open-Source/KoiROSE-Media-Station](https://github.com/KoiROSE-Open-Source/KoiROSE-Media-Station) 的开发者和贡献者，也感谢铭开源 [IIROSE-MEDIA-WEB](https://github.com/jingming295/IIROSE-MEDIA-WEB)。
