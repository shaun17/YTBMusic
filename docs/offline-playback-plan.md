# YTB Music 离线听歌与缓存利用方案

> 目标场景：坐飞机、进隧道、连着机上未付费 Wi-Fi 等无网或假网环境下，自然利用平时听歌自动沉淀的本地音频缓存，继续听当前队列，或自由切换到已缓存的歌曲、歌单与专辑。
>
> 本期不做：主动下载、"保留离线"固定歌单（存储格式已预留 `pinned`）；只缓存了一部分的歌曲离线播放；离线期间的播放记录补报与点赞排队。

## 1. 现状与断点（已对照代码核实）

离线不顺畅，不是因为缺下载器，而是缺四样东西：歌曲元数据、存储保障、离线状态下的调度、选歌入口。

| 环节 | 现状 | 无网时的断点 |
| :--- | :--- | :--- |
| 音频落盘 | `AudioDownload.swift` 按 512 KB 分块写入 `Caches/audio/<id>[~hq].m4a` + `.json`，上限 800 MB，按文件修改时间做 LRU | 放在 `Caches`，存储紧张时 iOS 会清掉；`AudioCache.usage()` / `clear()` 已实现但没有界面入口 |
| 曲目元数据 | `AudioDownload.Meta` 只有 `size`、`gain`、`duration`、`chunks` | 磁盘上是"匿名音频"，没有歌名、歌手、专辑、封面，列不出列表 |
| 资料库与歌单 | 首页、资料库、详情页全部实时请求 InnerTube；`Session` 只持久化 `account` | 冷启动时首页报错、资料库歌单为空，只剩 `queue.json` 里的上次队列 |
| 取流顺序 | `Player.stream(for:)`：`wantHQ` 时先查 `~hq` 缓存，未命中就请求，失败后才查 128k；偏好 128k 时完全不查 `~hq` | 偏好 128k（现在的默认）时，以前按 256k 缓存的完整文件在线也不用、离线直接失败；偏好 256k 时先等超时，再把网络错误记成 Premium 降级（`premiumIssues`） |
| 网络错误 | InnerTube 超时 20 秒；`AudioDownload` 分块超时 15 秒，失败立即重试 3 次；认证页返回的 HTML 被报成"请求失败（200）" | 假 Wi-Fi 下每首没缓存的歌至少卡 20 秒；边下边播的那首约卡 1 分钟才失败 |
| 队列 | `failed()` 连续失败 3 首就停；`previous()` 直接 `index -= 1`，失败后又往后跳回原曲；队尾的电台和自动播放要联网 | 混合队列容易停播，点上一首会弹回，队尾提示"请检查网络" |
| 歌词与封面 | `LyricsCache` 只在内存；封面靠 `ImageLoader` 的 URLCache（在 `Caches`，256 MB，按完整 URL 做 key） | 重启后歌词没了；封面淘汰规则不可控 |

默认音质：产品上已定为 128k。但代码默认值仍是 `.high`（`Player.swift:99`），切片 1 一起改成 `.standard`。已经在设置里选过音质的用户，保留自己的选择。

## 2. 设计原则

1. **磁盘是唯一真相**。每首歌的 `Meta` 记录它自己的元数据，内存索引只是从磁盘扫描出来的视图，不另存一份索引文件，所以也不需要对账。
2. **离线状态有三个来源，自动判断为主**：系统没有网络路径（`NWPathMonitor`），探测不通（熔断），用户手动打开离线模式。假 Wi-Fi 由熔断自动识别；手动开关是"零流量"的强制选项。
3. **队列结构与能否播放分开处理（方案 A）**。断网时不改写 `player.queue`。没缓存的歌显示为灰色，调度时跳过；网络恢复后它们直接变回可播放。
4. **本地文件优先**。只要有完整文件就不发请求；两种音质的文件都可以用，以用户偏好为准，同时不为了偏好放弃已有的本地文件（规则见第 5 节）。
5. **不为离线新增对 YouTube 的后台请求**。快照只来自本来就会发生的请求（打开页面、刷新资料库），不做定时批量同步，避免放大账号风控风险。
6. **按纵切片交付**。每个切片做完，飞机上都能多做一件事；每个切片都要编译通过，iOS 和手表两个 target 都要编。
7. 只用系统框架（`Network`、`Synchronization`、`CryptoKit`）；新增文件后运行 `xcodegen generate`。

## 3. 网络状态：`Core/Support/AppNetwork.swift`

### 3.1 状态

| 真实场景 | 来源 | 进入方式 | 退出方式 |
| :--- | :--- | :--- | :--- |
| 飞行模式 / 无信号 | `NWPathMonitor` 的 `.unsatisfied` | 毫秒级 | 路径恢复为 `.satisfied` 后，乐观地视为在线，并立即探测一次 |
| 机上未付费 Wi-Fi / 认证页 | 熔断 `unreachable` | 请求出现网络类失败后立即探测，探测失败就进入 | 每 30 秒探测一次，成功即退出；路径变化时立即探测 |
| 地铁、新干线这类弱网 | 熔断 `unreachable` | 同上；偶发的一次失败如果探测能通，不会进入 | 同上 |
| 用户想零流量 | `manualOffline`（存在 `UserDefaults`） | 设置页或"已缓存"页的开关 | 手动关闭；重启后保持原状态 |

`isOffline = manualOffline || !systemOnline || unreachable`。手动离线期间不探测，也不发任何请求，包括正在进行的音频下载。

### 3.2 探测

- 请求 `HEAD https://www.youtube.com/generate_204`，和 `InnerTube.warmUp()` 用的是同一个地址。
- 使用独立的 `.ephemeral` URLSession：超时 5 秒、不带 Cookie、不走缓存。
- 判定为通的条件：状态码 204，并且最终响应的 host 仍然是 `www.youtube.com`。认证页通常会劫持并重定向，表现为 host 不同或状态码 200 的 HTML。
- 同一时间只跑一个探测。`verify() async -> Bool` 可以被等待，供需要立即得到结论的调用方使用（见第 6 节）。

### 3.3 失败分类：`Error.isNetworkFailure`

- `URLError` 中的这些错误码算网络失败：`.notConnectedToInternet`、`.timedOut`、`.cannotFindHost`、`.cannotConnectToHost`、`.networkConnectionLost`、`.dnsLookupFailed`、`.internationalRoamingOff`、`.dataNotAllowed`、`.secureConnectionFailed`、`.serverCertificateUntrusted`（认证页劫持 TLS 时会出现）。
- 新增 `MusicError.captive`：`InnerTube.post` 发现最终响应的 host 和请求的 host 不同时抛出，算网络失败。
- 状态码 200 但不是 JSON、且 host 没变：**不算**网络失败，因为也可能是 YouTube 改了响应格式。这种情况只触发一次探测，由探测结果决定。
- HTTP 4xx、5xx 不算网络失败（服务器是可达的）。

### 3.4 接口与并发

```swift
@MainActor @Observable
final class AppNetwork {
    static let shared = AppNetwork()

    private(set) var systemOnline = true
    private(set) var unreachable = false
    var manualOffline: Bool { didSet { ... } }          // UserDefaults "manualOffline"
    var isOffline: Bool { manualOffline || !systemOnline || unreachable }

    /// 任意线程可读：AudioDownload 的队列、ImageLoader actor、LocalAudioServer。
    nonisolated static var isOfflineNow: Bool { mirror.withLock { $0 } }
    private nonisolated static let mirror = Mutex(false)  // 每次状态变化时在主线程写入

    /// 任意线程上报；网络类失败会触发探测。
    nonisolated static func report(_ error: Error)
    /// 立刻探测并返回结论，最多等 5 秒。
    func verify() async -> Bool
}

extension Notification.Name { static let networkRestored: Self }  // 从离线回到在线时发出
```

`@Observable` 的属性不能直接被 `nonisolated` 读取，所以另外维护一份 `Mutex` 镜像（iOS 18 及以上可用，本工程部署目标是 26.1）。

## 4. 音频缓存

### 4.1 存储布局（统一放在 `Application Support/`，目录标记 `isExcludedFromBackup`）

| 路径 | 内容 | 维护规则 |
| :--- | :--- | :--- |
| `audio/<key>.m4a` + `<key>.json` | 音频与 `Meta`；`key` 为 `videoID` 或 `videoID~hq` | 切片 2 从 `Caches/audio` 迁移过来；淘汰规则见 4.4 |
| `covers/<sha1(artKey)>.jpg` | 每首已缓存歌曲的一张 600px 封面 | 切片 2；见第 8 节 |
| `lyrics/<videoID>.json` | 找到过的歌词 | 切片 2；见第 8 节 |
| `library.json`、`snapshots/` | 资料库目录与歌单、专辑快照 | 切片 3；见第 7 节 |
| `queue.json`（已有） | 队列、位置、循环模式 | 不变；切片 4 增加 `sourceTitle` |

切片 1 仍然写在 `Caches/audio`，切片 2 再整体迁移。迁移只是改个目录名，切片 1 写进去的元数据会原样带过去。

### 4.2 Meta v2（`AudioDownload.swift`）

```swift
private struct Meta: Codable {
    var size: Int64
    var gain: Double
    var duration: TimeInterval?
    var chunks: [Bool]
    var track: Track?   // v2：旧文件解码为 nil
    var pinned: Bool?   // 预留给"保留离线"：nil 或 false 时参与淘汰
}
```

新字段必须是 Optional。自动合成的 `Decodable` 不会使用属性的默认值，如果写成 `var pinned = false`，解码旧文件时会直接失败。

**元数据怎么写进去**：`AudioDownload` 增加 `track` 状态，并提供 `describe(_ track: Track)`，在它自己的 `queue` 上执行。如果文件已经打开，就随下一次 `saveMeta()` 一起写入，同时立刻保存一次；如果文件没打开（例如整首已经完整、直接从文件播放），就读出 `.json`、改写、再写回。同一个 key 的所有 `Meta` 写入都在同一个队列上，不会互相覆盖。`open(size:)` 读取旧 `Meta` 时，把 `track` 一起恢复。

**调用时机**：`Player.load()` 解析出流之后，对 `stream.key` 调用一次；`merge()` 把当前曲目补全成更完整的信息时，再调用一次。旧缓存缺少元数据（实测模拟器上 81 首里有 79 首是这样），分三层补：先用 `queue.json` 恢复出来的队列补能对上 ID 的，不需要发请求；在线时再用 `music/get_queue` 按视频 ID 批量查，每 50 首一个请求，只补一次，启动时和网络恢复时各尝试一次；剩下的等再次播放时补上。补全不改变"最近使用"的顺序。

### 4.3 内存索引：`Core/Player/AudioCacheIndex.swift`

```swift
@MainActor @Observable
final class AudioCacheIndex {
    static let shared = AudioCacheIndex()

    struct Entry: Sendable {
        var track: Track?      // 旧缓存可能没有
        var standard: Bool     // 128k 完整
        var hq: Bool           // 256k 完整
        var bytes: Int64
        var lastUsed: Date     // 两个音质文件中较新的修改时间
        var pinned: Bool
    }

    private(set) var entries: [String: Entry] = [:]   // 以 videoID 为键，合并两种音质
    private(set) var isLoaded = false

    func isCached(_ videoID: String) -> Bool
    var tracks: [Track] { get }        // 有元数据的，按 lastUsed 倒序
    var untitledCount: Int { get }     // 缺少元数据的完整缓存数
    var totalBytes: Int64 { get }

    func load() async                  // 启动时在后台扫描所有 Meta，然后在主线程发布
    func didComplete(_ key: String, track: Track?, bytes: Int64)
    func didDescribe(_ key: String, track: Track)
    func didRemove(_ keys: [String])
}
```

- 索引里只放**完整**的缓存。没下完的文件只在淘汰时考虑。
- 事件从 `AudioDownload` 的队列和 `trim()` 所在的后台线程发出，统一用 `Task { @MainActor in ... }` 切回主线程。
- `isLoaded == false` 时，调度层把所有歌都当作可播放，交给 `stream(for:)` 去判断，避免启动的一瞬间整个列表变灰。
- 扫描几百到上千个小 JSON 的开销很小，不需要持久化索引。

### 4.4 淘汰、配额与清空（切片 2）

- **配额**：`audioCacheLimitMB` 可选 500 MB / 1 GB / 2 GB / 5 GB，默认 2 GB（128k 下约 500 首）。
- **淘汰顺序**写成纯函数 `AudioCache.evictions(files:limit:protected:) -> [String]`，方便单测：
  1. 没下完、修改时间超过 10 分钟、且不在保护集合里的文件；
  2. 完整、非 `pinned`、不在保护集合里的文件，按修改时间从旧到新删，直到总量不超过上限。

  保护集合包括正在播放的歌，以及 registry 里有读者、有进行中请求或有等待者的下载。
- **触发时机**：一首歌下载完成时（已有）、修改上限时、启动时索引加载完成后。删除后通知 `AudioCacheIndex.didRemove`。
- **`AudioCache.remove(videoID)`**：删除这首歌两种音质的 `.m4a` 和 `.json`；歌词和封面不跟着删（见第 8 节）。
- **`AudioCache.clear()`**：保留正在播放的那首；关闭 registry 里其余实例的文件句柄并移除这些实例；同时清空歌词和封面；最后重新加载索引。现在的实现是直接删除整个目录，正在下载的实例会继续写进一个已经被删除的文件。

### 4.5 迁移（切片 2）

放在 `AudioCache.directory` 的 `static let` 初始化里。它是惰性的、线程安全的，并且一定在任何下载打开文件之前执行：

1. 新目录不存在、旧目录存在：`moveItem(Caches/audio → Application Support/audio)`，同一个卷上的一次改名，速度很快；
2. 两个目录都存在：逐个文件移动，已经存在的跳过，然后删除旧目录；
3. 对新目录设置 `isExcludedFromBackup = true`，每次启动都设置一遍，代价可以忽略。

### 4.6 下载遇到网络失败（`AudioDownload.finished` / `pump`）

- `pump()`：`AppNetwork.isOfflineNow` 为真时不发起新的分块请求，等待者保留在队列里。
- 遇到网络类失败：调用 `AppNetwork.report(err)`，**不计入** `retries`。如果当前仍判断为在线，按 1、2、4、8 秒退避后重新 `pump()`；如果已经离线，就等 `.networkRestored`，届时由 `AudioDownload.resumeAll()` 唤醒 registry 里的所有实例。
- 403、410（地址过期）以及其他 HTTP 错误的处理保持不变。

这样做的结果：网络只是抖一下时，当前这首会短暂缓冲，然后自动接着下；在飞机上，当前这首会卡在下载断掉的位置，由第 6 节的"卡住就跳过"规则接手。

## 5. 取流规则（`Player.stream(for:)`）

| 偏好 | 网络 | 查找顺序 |
| :--- | :--- | :--- |
| 128k（默认） | 在线 | `~hq` 完整 → 128k 完整 → `fresh` → `YTMusic.stream` |
| 256k | 在线 | `~hq` 完整 → `fresh(hq)` → `premiumStream`；网络类失败时改查 128k 完整，**不写** `premiumIssues`、`premiumMisses`、`lastPremiumIssue`，非网络错误按原有的 Premium 降级处理 → 128k 完整 → `fresh` → `YTMusic.stream` |
| 任意 | 离线 | `AudioCache.bestComplete(id)`：先 `~hq`，再 128k；都没有就抛出 `MusicError.notCached`，不发任何请求 |

偏好 128k 时，本地已有的 256k 完整文件照样使用：音质更好，也不花流量，界面上的 256k 标记照实显示。偏好 256k 且在线时，才会为了 256k 去请求网络。

## 6. 队列调度（`Player.swift` + `Core/Player/QueueStep.swift`）

### 6.1 可播判定与纯函数

```swift
// Player
func canPlay(_ track: Track) -> Bool {
    !track.unplayable && (!network.isOffline || !cacheIndex.isLoaded || cacheIndex.isCached(track.id))
}

// QueueStep：纯函数，只依赖传入的 playable 闭包，单测覆盖
enum QueueStep {
    static func next(after i: Int, count: Int, wraps: Bool, playable: (Int) -> Bool) -> Int?
    static func previous(before i: Int, playable: (Int) -> Bool) -> Int?
    static func start(at i: Int, count: Int, playable: (Int) -> Bool) -> Int?   // 先向后，再从头找
}
```

### 6.2 场景

| 场景 | 行为 |
| :--- | :--- |
| 在线播放歌单时断网 | `queue` 不变；`QueuePanel` 和 `TrackRow` 里没缓存的歌变灰；`advance()` 用 `QueueStep.next` 跳过它们，不计入 3 次失败 |
| 正在播放的这首没下完就断网 | 处于 `.waitingToPlayAtSpecifiedRate`（且不在曲尾）、当前离线、并且这首没有完整缓存，持续 3 秒后就 `advance(auto: true)`；`itemFailed` 在离线时也直接跳过，不重新加载 |
| 取流时遇到网络失败（假 Wi-Fi 的第一首） | 在 `loadTask` 里 `await network.verify()`：探测通，按普通失败处理（计入 3 次）；探测不通，熔断生效，跳到下一首可播的歌，不计次数。只有第一首需要等这一次超时 |
| 离线后网络恢复 | 不打断当前曲目；灰色的歌立即恢复可播；收到 `.networkRestored` 后执行 `prefetchNext()`，下载自动继续 |
| 离线时点播歌单或专辑 | `play(_:at:)` 把完整列表放进队列；起点没缓存时用 `QueueStep.start` 找到第一首可播的；一首都没有就提示"这些歌还没有缓存"，不替换当前队列 |
| 离线时点"上一首" | `position > 3` 时回到开头；否则用 `QueueStep.previous` 找上一首可播的；找不到也回到开头 |
| 播到队尾，列表循环 | 绕回第一首可播的歌，不超出原歌单的范围 |
| 播到队尾，不循环、开着自动播放、当前离线 | 新增 `Station.offlineMix`（显示"离线续播"）：从索引里随机追加最多 20 首不在队列里的已缓存歌曲，复用 `autoplayFrom`；再次续播时如果已经在线，就按 `.autoplay(last)` 去拉电台；没有更多可追加的歌时 `stationEnded`，然后 `stopAtEnd()` |
| `hasNext` | 改为：存在下一首可播的歌，或者循环，或者 `goesOn` |

## 7. 资料库与歌单快照（切片 3）：`Core/Session/OfflineCatalog.swift`

- 给 `PlaylistItem`、`AlbumItem`、`PlaylistPage`、`AlbumPage` 加上 `Codable`（字段都是简单类型，可以直接合成）。
- `library.json`：`playlists`、`likedIDs`、`savedAlbums`、`updatedAt`。`Session.init()` 启动时读取，`refreshLibrary()` 完成后覆写，`SavedAlbumsView` 加载后更新 `savedAlbums`。
- `snapshots/playlist-<id>.json`、`snapshots/album-<id>.json`（含 `savedAt`），数据只来自本来就会发生的请求：
  1. **喜欢的歌曲（LM）**：把 `YTMusic.likedIDs()` 改成同时返回已经翻页拿到的 `PlaylistPage`，不增加请求；
  2. **打开即存**：`PlaylistView`、`AlbumView` 加载以及 `loadMore()` 之后覆写快照；
  3. **本地改动同步**：`Session.add`、`create`、`toggleLike` 成功后，增量更新对应的快照。
- **不做**后台定时同步资料库歌单。你能离线播放的歌，基本都来自打开过的歌单（已经存了快照）或喜欢的歌曲（不需要额外请求）。
- 可播数量现算：`playableCount(tracks) = tracks.filter { index.isCached($0.id) }.count`，不写进快照。
- 快照最多保留 200 份，按修改时间淘汰。退出登录时删除 `library.json`、LM 和账号歌单的快照；专辑快照是公开数据，保留。
- 读取方：
  - `DetailViews`：离线或请求出现网络失败时读快照；离线时 `continuation` 置空，不显示加载圈；
  - `LibraryView` 和 `SavedAlbumsView`：读 `library.json`；
  - `WatchService`：见第 9 节。

## 8. 封面与歌词（切片 2）

**封面**：不再依赖 URLCache 多尺寸回退。

- `Artwork.key(for: URL) -> String`：googleusercontent 和 ggpht 的地址取最后一个 `=` 之前的部分，ytimg 的 `/vi/<id>/` 取 `yt:<id>`，其他地址用完整 URL。写成纯函数，单测覆盖。
- 一首歌完成缓存时（`AudioCacheIndex.didComplete`），后台通过 `ImageLoader.data(for: track.artwork(600))` 取图，存到 `covers/`。锁屏封面本来就用 600px（`Player.loadArtwork`），这一步通常直接命中 URLCache，不额外花流量。
- `ImageLoader.image(for:)`：先查内存；离线时，或者在线请求失败时，按 `Artwork.key` 查 `covers/`。任何尺寸的请求都能落到这张 600px 的图上。
- 索引加载完成后，删除没有任何条目引用的封面，并为还没有封面的已缓存歌曲逐首补上（在线时；通常命中 URLCache）。同一张专辑的多首歌共用一张，所以不随单首歌一起删除。按 500 首估算，约 30–40 MB。

**歌词**：新建 `Core/Lyrics/LyricsStore.swift`，替代 `NowPlayingView.swift` 里只存在内存中的 `LyricsCache`。

- 给 `Lyrics` 和 `LyricLine` 加上 `Codable`。
- 两级缓存：内存，加上 `lyrics/<videoID>.json`（内容为 `{ title, lyrics }`）。
- 读取规则：在线时，只有标题与当前曲目一致才算命中。这沿用现有 `id|title` key 的语义：信息不全的推荐曲目被补全标题后，应该重新查一次歌词。离线时，有就用。
- 只把找到的结果写盘，找不到的不写，联网后还能再查。离线时不请求 LRCLib 和 YouTube，界面显示"离线，暂无歌词"。
- 不跟随音频淘汰联动（每份只有几 KB）。超过 2000 份时，启动时按修改时间清理；"清空缓存"时一并删除。

## 9. 页面与交互

| 切片 | 页面 / 组件 | 改动 |
| :--- | :--- | :--- |
| 1 | `LibraryView` | 顶部固定显示"已缓存 · N 首"，登录与否都显示。未登录时把 `ContentUnavailableView` 换成一个 List：上面是已缓存入口，下面是登录引导 |
| 1 | `CachedSongsView`（新建） | 按 `lastUsed` 倒序；`.searchable` 按标题、歌手、专辑在本地过滤；"播放 / 随机播放"；左滑删除缓存；工具栏放离线模式开关；底部注明"另有 N 首缓存缺少歌曲信息，再次播放后显示" |
| 1 | `TrackRow`、`QueuePanel` | `!player.canPlay(track)` 时透明度降到 0.4 并禁用点击（沿用 `unplayable` 的样式）；`QueuePanel` 目前没有用 `TrackRow`，要单独处理 |
| 1 | `SettingsView` | 新增"离线模式"开关；页脚说明"机上 Wi-Fi 没付费时，App 会自动识别；想完全不用流量可以手动打开" |
| 1 | 提示 | 熔断自动生效时提示一次："网络不可用，只播放已缓存的歌"；恢复时不提示 |
| 2 | `SettingsView` | "离线缓存"分组：已缓存首数与占用、上限选择、"清空缓存"（需二次确认） |
| 3 | `LibraryView`、`DetailViews`、`SavedAlbumsView` | 离线时显示歌单和专辑；副标题显示"已缓存 X / Y 首"；一首可播的都没有时禁用播放和随机播放；离线时隐藏"新建歌单" |
| 4 | `HomeView`、`SearchView` | 离线（或加载失败且本地有缓存）时，空状态的主按钮是"听已缓存的歌（N 首）"，手动离线时附带"关闭离线模式"；搜索页离线时改为过滤本地已缓存的歌 |
| 4 | `TrackMenu` | 离线时禁用"开始电台""添加到歌单""喜欢" |
| 4 | `NowPlayingView` | 顶部优先显示 `playingStation`（包括"离线续播"），否则显示 `queueSourceTitle` |
| 4 | `CachedSongsView` | 增加"歌曲 / 专辑 / 歌手"分段，由索引里的 `track.album` 和 `track.artists` 归组 |

## 10. Apple Watch（切片 4）

`WatchService`（位于 `Core/Watch/WatchLink.swift`）：

- `play(albumID:)`：离线时或请求出现网络失败时，改用 `OfflineCatalog.album(id)`，然后交给 `Player.play`。播放器会自己跳过没缓存的歌；一首都没有时返回错误文案。
- `shelf(.saved)`：离线时读 `library.json`。
- `shelf(.artist)`：离线时从缓存索引里，把正在播放的歌手的歌按专辑归组。
- `shelf(.recent)`：本来就是本地数据，不需要改。

## 11. 切片与验收

| 切片 | 新建 | 修改 | 完成后飞机上能做到 |
| :--- | :--- | :--- | :--- |
| **1 能听** | `Core/Support/AppNetwork.swift`、`Core/Player/AudioCacheIndex.swift`、`Core/Player/QueueStep.swift`、`Features/Library/CachedSongsView.swift`、`YTBMusicTests/` | `AudioDownload.swift`（Meta v2、`describe`、断网等待）、`Player.swift`（取流、调度、卡住跳过、默认音质改为 128k）、`InnerTube.swift`（`captive`、上报）、`Models.swift`（`MusicError`）、`TrackRow.swift`、`NowPlayingView.swift`（`QueuePanel`）、`LibraryView.swift`、`YTBMusicApp.swift`（设置）、`project.yml` | 打开 App 就能听所有缓存过的歌（不含旧的无元数据缓存）；假 Wi-Fi 下只有第一首需要等一次 |
| **2 留得住** | `Core/Lyrics/LyricsStore.swift` | `AudioDownload.swift`（迁移、配额、`evictions`、`remove`、`clear`）、`Artwork.swift`、`ImageLoader.swift`、`Lyrics.swift`、`NowPlayingView.swift`、`YTBMusicApp.swift` | 缓存不会被系统清掉；封面和歌词离线可用；可以看到并管理占用 |
| **3 按歌单听** | `Core/Session/OfflineCatalog.swift` | `Models.swift`（Codable）、`Library.swift`、`Session.swift`、`DetailViews.swift`、`LibraryView.swift` | 离线打开喜欢的歌曲、歌单和专辑，并显示可播数量 |
| **4 收尾** | — | `Player.swift`（`offlineMix`）、`HomeView.swift`、`SearchView.swift`、`TrackRow.swift`（`TrackMenu`）、`NowPlayingView.swift`、`WatchLink.swift`、`CachedSongsView.swift` | 离线续播、首页和搜索可用、手表离线切专辑 |

每个切片的验收：先 `xcodegen generate`，再用 `xcodebuild` 编译 `YTBMusic` scheme（会连同手表 target 一起编译），用 `build-for-testing` 编译测试 target，并跑通单元测试。

## 12. 测试

**单元测试**（新增 `YTBMusicTests`，`type: bundle.unit-test`，依赖 `YTBMusic`；在 Xcode 里按 ⌘U 运行。命令行下不跑 `xcodebuild test`，因为它会另外开一批模拟器。纯逻辑的部分——`QueueStep`、`AudioCacheMeta`、`AppNetwork` 里的错误分类、`Models`——只依赖 Foundation，可以把源文件链接进一个临时的 macOS Swift 包，用 `swift test` 运行）：

- `QueueStep`：跳过灰色的歌、绕回开头、全部不可播、上一首、起点不可播；
- `AudioCache.evictions`：先删没下完的、保护集合、`pinned`、恰好等于上限的边界；
- `Meta` 解码：旧版 JSON（没有 `track` 和 `pinned`）能正常解码；
- `Error.isNetworkFailure`：覆盖 `URLError` 的各个错误码、`MusicError.captive`、HTTP 错误；
- `Artwork.key`：googleusercontent 不同尺寸参数、ytimg 的 hq720 和 mqdefault、其他地址；
- `URL.site`：同一站点的不同主机算同一个，认证页算另一个站点。

**真机**：

- 无网络路径：打开飞行模式。
- 假 Wi-Fi：在"设置 › 开发者 › Network Link Conditioner"里选 "100% Loss"。这时系统仍认为网络可用，但请求全部超时，和机上未付费 Wi-Fi 的表现一样。在模拟器上用 macOS 的 Network Link Conditioner，它会影响整台 Mac。

**真机验收清单**：

1. 飞行模式下冷启动：资料库顶部显示"已缓存 · N 首"；点进去可以播放、随机播放、搜索；队列里没缓存的歌是灰色的。
2. 用 100% Loss 模拟假 Wi-Fi：第一首没缓存的歌最多等一次超时（约 20 秒），之后自动只播已缓存的歌并出现提示；关闭 100% Loss 后 30 秒内自动恢复。
3. 打开手动离线模式：切歌立刻生效，抓包看不到任何请求，也不会出现 Premium 降级提示；重启后仍保持离线。
4. 在线 → 离线 → 在线：播放歌单的途中打开飞行模式，队列顺序不变、灰色的歌被跳过、点上一首不弹回；如果当前这首没下完，在卡住处 3 秒内跳到下一首；关闭飞行模式后，灰色的歌恢复可播，下载自动继续。
5. 双向音质：偏好 128k、本地只有 `~hq` 时，在线和离线都直接播放本地文件；偏好 256k、本地只有 128k 时，离线直接播放，在线遇到网络失败时回退本地，并且设置页的"最近一次没拿到 256k"不出现网络错误。
6. 切片 2：升级后旧缓存完整迁移，首数和占用正确，目录已排除备份；调低上限后先删没下完的文件；重启后离线时歌词和封面都在。
7. 切片 3：离线时打开喜欢的歌曲和打开过的歌单，可以秒开，并显示"已缓存 X / Y 首"。
8. 切片 4：队尾出现"离线续播"并追加已缓存的歌；手表离线时可以切换到有缓存的专辑。

## 13. 已知限制与后续

- 只缓存了一部分的歌，离线时不播放。技术上可以播已经下载的那一段，但听半首的体验比跳过更差。
- 手动离线模式承诺零流量：打开它时如果当前这首还没下完，会在卡住的地方跳到下一首。
- 旧缓存没有歌曲信息，需要在线启动一次，由 `get_queue` 补全后才会出现在"已缓存"列表里；YouTube 已经下架、查不到的，要等再次播放。它们仍然可以在队列和歌单里被识别为可播放。
- 离线期间的播放记录不会补报，点赞会失败并回滚（切片 4 会先在界面上禁用点赞）。
- 切歌后仍会把整首下完：这个现有行为增加了离线能听到的歌，予以保留；蜂窝网络下是否要限制，留到以后再定。
- 后续：主动下载和"保留离线"（`Meta.pinned` 已预留，标记的文件不参与淘汰）。页面上显示"可播 12 / 50 首"之后，"把剩下的下完"是自然的下一步。
