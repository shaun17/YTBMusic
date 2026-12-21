<p align="center">
  <img src="Design/logo/ytb-music-gramophone-floral-crest.png" width="200" alt="YTB Music">
</p>

<h1 align="center">YTB Music</h1>

<p align="center">一个 iOS 上的 YouTube Music 客户端，用 Swift 和 SwiftUI 写成，界面是中文。</p>

它参考 [ytb-music](https://github.com/wishworldbetter/ytb-music)（Go + MyGo 写的桌面客户端，AGPL-3.0）实现：对接 YouTube 的方式沿用它的思路，界面和播放器在 iOS 上重写。

| 首页 | 搜索 | 专辑 |
| :-: | :-: | :-: |
| <img src="docs/screenshots/home.webp" width="260" alt="首页"> | <img src="docs/screenshots/search.webp" width="260" alt="搜索"> | <img src="docs/screenshots/album.webp" width="260" alt="专辑"> |
| **歌手** | **正在播放** | **滚动歌词** |
| <img src="docs/screenshots/artist.webp" width="260" alt="歌手"> | <img src="docs/screenshots/nowplaying.webp" width="260" alt="正在播放"> | <img src="docs/screenshots/lyrics.webp" width="260" alt="滚动歌词"> |

截图来自 iOS 模拟器，未登录账号，地区设为香港。

## 功能

- 首页推荐，搜索歌曲、歌手、专辑和歌单，带输入提示和最近搜索
- 歌单、专辑、歌手页，从任意一首歌开始的电台
- 正在播放：封面、歌词（LRCLib 的滚动歌词，没有时用 YouTube Music 的歌词）、播放队列
- 登录 YouTube 账号后同步喜欢的歌曲、歌单、播放记录和关注的歌手，可以新建歌单、把歌加进歌单
- 128 kbps AAC；Premium 账号可用 256 kbps
- 边下边播，听过的歌缓存在本地，可按曲风、歌手、专辑或播放来源浏览。长按歌曲可以修改曲风或恢复自动识别
- 音量均衡（按 YouTube 测得的响度）
- 后台播放、锁屏和控制中心的播放控制，重新打开时接着上次的队列和位置
- 桌面小组件：不打开 App 就能播放、暂停和切歌，有小、中、大三种尺寸，大号的还能从接下来的几首里点一首播放

## 构建

最低 iOS 26.1。用 Xcode 打开 `YTBMusic.xcodeproj` 运行即可。

工程由 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 从 `project.yml` 生成，改了 `project.yml` 后运行 `xcodegen generate`。在自己的设备上运行前，把 `project.yml` 里的 `DEVELOPMENT_TEAM` 和 `bundleIdPrefix` 换成你自己的。小组件和 App 通过 App Group 共享数据，它的标识 `group.wenren.YTBMusic` 也要换，在 `project.yml` 和 `Shared/WidgetState.swift` 里。

## 工作方式

- 已缓存歌曲优先采用 YouTube 流派频道的明确标签。缺少标签时，联网后分批用歌名和歌手名查询 [iTunes Search API](https://performance-partners.apple.com/search-api)，不会上传音频或 YouTube 账号信息。识别结果和手动修改保存在本地，暂时无法匹配的歌曲放到「其他」
- 浏览和搜索走 InnerTube（music.youtube.com 的 `WEB_REMIX` 客户端）
- 登录后，128 和 256 kbps 都优先通过账号获取播放地址，由 [yt-dlp/ejs](https://github.com/yt-dlp/ejs) 在系统的 JavaScriptCore 里解出加扰地址。没有 256 kbps 音轨时，优先使用同一响应中的 128 kbps
- 未登录或账号取流失败时，使用匿名通道播放 128 kbps。播放接口拒绝访客标识时，自动刷新并重试一次
- 音频由 AVPlayer 播放：还没下完的歌经 App 内的本地 HLS 服务边下边播，下完的直接从磁盘播
- 登录在 App 内的 WebView 里打开 Google 登录页，拿到 cookie 后存进钥匙串

## 致谢

- [ytb-music](https://github.com/wishworldbetter/ytb-music)：本项目参考的原项目（AGPL-3.0）
- [yt-dlp/ejs](https://github.com/yt-dlp/ejs)：解出 YouTube 的音轨地址（Unlicense，内含 meriyah、astring），见 `YTBMusic/Resources/ejs`
- [LRCLib](https://lrclib.net)：滚动歌词

## 许可证

Copyright (C) 2026 wenren

本项目以 [GNU Affero General Public License v3.0](LICENSE) 发布。你可以按 AGPL-3.0 的条款使用、修改和分发它；分发修改后的版本，或通过网络向他人提供修改后的版本时，需要以同样的许可证公开对应的源代码。

本项目与 YouTube、Google 无关，音乐版权归各权利人所有。
