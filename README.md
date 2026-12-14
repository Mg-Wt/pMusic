# 泡岛 Bubbleisle（Swift 原生版）

用 Swift / SwiftUI 重写的 iOS 原生音乐 App。UI 完全对照当前 `paopao-refactor` React Native 版（目标稿：中深灰 `#2C2C2E` 画布 + 近黑 `#161618` 卡片 + 清新绿 `#4ADE80` 主色），实现方式参考 `lx-music-mobile` 的分层架构。

## 打开与运行

```bash
cd BubbleMusicSwift
open BubbleMusicSwift.xcodeproj
```

在 Xcode 中选 `BubbleMusicSwift` scheme，选 iOS 模拟器（部署目标 iOS 17+），`⌘R` 运行。无第三方依赖，不需要 CocoaPods / SPM。

命令行构建：

```bash
xcodebuild -project BubbleMusicSwift.xcodeproj -scheme BubbleMusicSwift \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath ./build build
```

## 项目结构

所有 Swift 源文件在 `BubbleMusicSwift/` 下（扁平结构）：

| 文件 | 职责 |
|------|------|
| `BubbleMusicSwiftApp.swift` | App 入口，注入全局 `AppStore` |
| `Models.swift` | 统一歌曲模型 `Song`、榜单/歌单模型、`MusicSource` 协议（对应 lx-music 的 source adapter 层） |
| `Theme.swift` | 主题系统：暗色/亮色/跟随系统三档（与 RN 版 `src/theme.ts` 色板对齐），持久化保存 |
| `BubbleMusicSource.swift` | QQ 音乐音源实现：搜索、榜单、vkey 播放地址解析、LRC 歌词解析 |
| `BubbleMusicStore.swift` | `AVPlayer` 播放引擎（后台播放 + 锁屏/控制中心）+ 全局状态（队列、播放模式、音质、收藏、历史） |
| `BubbleMusicComponents.swift` | 公共 UI：玻璃卡片、远程图片、区块标题、歌曲行、封面网格、顶栏、悬浮 Dock |
| `RecommendScreen.swift` | Music 首页：特色卡、偶遇心动单曲、泡泡盲盒 |
| `DiscoverScreen.swift` | 乐库页：内嵌 tab（推荐/排行榜/歌单/专辑/歌手） |
| `DiscoverPanels.swift` | 排行榜/歌单/专辑/歌手面板 |
| `PlayerScreen.swift` | 全屏播放器：旋转唱片、歌词、进度、播控、队列/音质/定时 sheet |
| `ProfileScreen.swift` | Mine 页：资料卡、喜欢/最近、菜单、最近播放 |
| `RootView.swift` | 根布局：顶栏 + 三个 Tab + 悬浮 Dock + 播放器/搜索/设置/详情等 sheet |
| `SearchScreen.swift` | 搜索页：搜索历史、热搜榜、实时搜索结果 |
| `SongListScreen.swift` | 通用歌曲列表页（收藏/最近播放/歌手/专辑）+ 长按菜单 |
| `CollectionDetailScreen.swift` | 歌单/专辑详情页（封面头图 + 播放全部 + 歌曲列表） |
| `SettingsScreen.swift` | 设置页：外观切换、缓存清理、音源更新 |

`sync_project.py` 用于在增删 Swift 文件后同步 Xcode 项目的文件列表：

```bash
python3 sync_project.py
```

## 音源（lx-music 插件）与自动更新

App 内置了 [pdone/lx-music-source](https://github.com/pdone/lx-music-source) 的全部 17 个音源插件，通过 JavaScriptCore 在 iOS 上原生运行（实现 `lx` 协议桥接：`request` / `on` / `send`）。播放时会先让这些插件解析播放地址，失败再回退到内置 QQ 音乐直连。

**自动更新机制**（仓库有更新 → App 自动跟上，无需重装）：

1. **运行时自动更新**：每次启动加载内置插件后，会请求 GitHub API 拉取 `<name>/latest.js` 的 SHA；有变化的插件下载到 `Documents/LiveSources/` 缓存，之后优先使用缓存版本。默认每 6 小时检查一次，也可在「我的 → 音源管理」里手动刷新。网络失败时自动降级到内置插件，不影响使用。
2. **构建期同步**：`sync_sources.py` 可在打包前把最新插件抓取到 `BubbleMusicSwift/Resources/Sources/`（写回 manifest 记录版本/时间），适合上架前固定版本：

```bash
python3 sync_sources.py            # 拉取全部最新 latest.js
python3 sync_sources.py --check    # 只检查有无更新
python3 sync_sources.py --only juhe  # 只同步单个音源
```

新增/删除插件文件后，需要运行 `python3 sync_project.py` 重新同步 Xcode 项目里的资源引用。

> 说明：运行时自动下载并执行 JS 依赖 GitHub 可访问性；如果上架 App Store，动态下发 JS 可能触发审核关注，届时可仅保留方案 2（构建期同步）并关闭运行时检查。

## 数据来源

搜索、榜单、歌词、播放地址来自 QQ 音乐公开接口（与 RN 版 `MusicApi.ts` 使用的接口一致），无需登录即可拉取榜单和搜索。由于版权限制，榜单中部分歌曲是 VIP 曲目、无法试听，播放器会自动跳到下一首可播放的歌曲。

## 实现说明

- **音源层可插拔**：`MusicSource` 协议定义了 `search / chart / playableURL / lyrics` 等能力，新增平台（网易/酷我/酷狗/咪咕）只需实现该协议并在 `AppStore` 注册，无需改动 UI。这一点对应 lx-music 的 `musicSdk` 分层和 paopao 的 `SourceManager` 插件机制。
- **播放器**：原生 `AVPlayer` + `MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`，承担 RN 版 `react-native-track-player` 的角色。播放请求带 token 防竞态，VIP 曲目自动跳过。
- **本地持久化**：收藏和最近播放用 `UserDefaults` 存 JSON；音源更新缓存写在 `Documents/LiveSources/`。
- **音源相关文件**：`SourceRuntime.swift`（JS 引擎 + lx 协议桥接）、`SourceUpdater.swift`（GitHub 更新检查与缓存）、`SourceManagerView.swift`（音源管理 UI）、`sync_sources.py`（构建期同步脚本）。
