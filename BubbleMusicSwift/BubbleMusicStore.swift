import Foundation
import AVFoundation
import MediaPlayer
import SwiftUI
import os

// MARK: - Audio player (AVPlayer + Now Playing / Remote Command)

@MainActor
final class AudioEngine: ObservableObject {
    private var player: AVPlayer?
    private var timeObserver: Any?
    private var statusObserver: NSKeyValueObservation?
    private var playbackBufferEmptyObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var playbackID = UUID()
    private var pendingPlaybackToken = UUID()
    private var pendingLoadTimeoutTask: Task<Void, Never>?
    /// Strong reference to the item being loaded. Without this the item is
    /// deallocated as soon as `play(url:...)` returns, so it never reaches
    /// `readyToPlay` and the spinner hangs forever (AVPlayer only takes
    /// ownership in `activate`).
    private var pendingItem: AVPlayerItem?

    @Published var isPlaying = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var errorMessage: String?
    @Published var isBuffering = false

    var onFinished: (() -> Void)?
    var onError: ((String) -> Void)?
    var onPendingLoadFailed: ((String) -> Void)?
    var currentSongId: String?

    /// Preloaded items keyed by `"<identifier>_<quality>"` — the same key
    /// `AppStore` passes to `play(url:cacheKey:)`, so a prefetched item is
    /// actually found when its track starts (previously the two sides used
    /// different key schemes and the cache never hit).
    private var preloadedItems: [String: AVPlayerItem] = [:]
    /// Most recently used last; capped so prefetched streams can't pile up.
    private var preloadOrder: [String] = []
    private let preloadLimit = 2
    /// Mirrors audio state into the observable AppStore so SwiftUI views
    /// (which only observe AppStore) re-render on progress/time changes.
    var onStateChange: ((_ playing: Bool, _ time: Double, _ duration: Double, _ buffering: Bool, _ error: String?) -> Void)?

    private func notifyState() {
        onStateChange?(isPlaying, currentTime, duration, isBuffering, errorMessage)
    }

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    var hasCurrentTrack: Bool { player != nil }

    private func makePlaybackItem(url: URL) -> AVPlayerItem {
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 15
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = true
        return item
    }

    /// Start playback of `url`. `cacheKey` is the `"<identifier>_<quality>"`
    /// key used by `preloadNext` — a prefetched item under that key is reused
    /// so its buffered stream is not thrown away.
    func play(url: String, cacheKey: String, title: String, artist: String,
              artworkURL: String) async {
        guard let u = URL(string: url) else {
            errorMessage = "无效播放地址"
            onPendingLoadFailed?("无效播放地址")
            return
        }
        errorMessage = nil
        let token = UUID()
        pendingPlaybackToken = token
        cancelPendingTimeout()
        isBuffering = true
        notifyState()

        if let item = takePreloaded(cacheKey) {
            NSLog("[BM-Audio] preload HIT %@", cacheKey)
            attachAndPlay(item, title: title, artist: artist, artworkURL: artworkURL)
            return
        }
        NSLog("[BM-Audio] preload MISS %@", cacheKey)
        NSLog("[BM-Audio] opening %@", url)

        let item = makePlaybackItem(url: u)
        // Attach first, then wait: an AVPlayerItem that is not owned by an
        // AVPlayer never advances to `readyToPlay`, so "wait for ready, then
        // hand it to the player" deadlocks and the spinner never clears.
        attachAndPlay(item, title: title, artist: artist, artworkURL: artworkURL)
        pendingItem = item
        pendingLoadTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15 * 1_000_000_000)
            guard let self, !Task.isCancelled, self.pendingPlaybackToken == token,
                  item.status != .readyToPlay else { return }
            NSLog("[BM-Audio] item never became ready (status=%d)", item.status.rawValue)
            self.isBuffering = false
            self.notifyState()
            self.onPendingLoadFailed?("播放源加载超时")
        }
    }

    /// Hand `item` to the (single, reused) player and install state observers.
    /// Called as soon as the item exists so loading starts immediately; the
    /// old stream keeps playing until `readyToPlay` swaps it in.
    private func attachAndPlay(_ item: AVPlayerItem, title: String, artist: String,
                               artworkURL: String) {
        installPlaybackObservers(for: item, playbackID: playbackID)
        if let existingPlayer = player {
            existingPlayer.replaceCurrentItem(with: item)
            ensureTimeObserver(existingPlayer)
        } else {
            let newPlayer = AVPlayer(playerItem: item)
            newPlayer.automaticallyWaitsToMinimizeStalling = false
            player = newPlayer
            ensureTimeObserver(newPlayer)
            configureRemoteCommands()
        }
        currentTime = 0
        isPlaying = true
        player?.play()
        notifyState()
        updateNowPlaying(title: title, artist: artist, artworkURL: artworkURL)
    }

    /// Attach the periodic progress observer once per player instance.
    ///
    /// Deliberately separate from the per-item observers: this one must survive
    /// track switches. Tearing it down with the item (as an earlier revision
    /// did) leaves the second and later tracks playing with the progress bar
    /// frozen at 0.
    private func ensureTimeObserver(_ player: AVPlayer) {
        guard timeObserver == nil else { return }
        let interval = CMTime(value: 1, timescale: 4)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                self.currentTime = time.seconds
                self.notifyState()
                self.updateNowPlayingProgress()
            }
        }
    }

    private func installPlaybackObservers(for item: AVPlayerItem, playbackID currentPlaybackID: UUID) {
        stopItemObservers()
        statusObserver = item.observe(\.status) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, self.playbackID == currentPlaybackID else { return }
                if item.status == .failed {
                    let msg = item.error?.localizedDescription ?? "播放失败"
                    self.errorMessage = msg
                    self.isBuffering = false
                    self.notifyState()
                    self.onError?(msg)
                } else if item.status == .readyToPlay {
                    self.isBuffering = false
                    // `play()` was issued while the item was still loading;
                    // re-issue it now so the swap actually starts the audio.
                    if self.isPlaying { self.player?.play() }
                    if item.duration.seconds.isFinite, item.duration.seconds > 0 {
                        self.duration = item.duration.seconds
                        self.notifyState()
                    }
                }
            }
        }
        playbackBufferEmptyObserver = item.observe(\.isPlaybackBufferEmpty) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, self.playbackID == currentPlaybackID,
                      item.status == .readyToPlay, item.isPlaybackBufferEmpty else { return }
                self.isBuffering = true
                self.notifyState()
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.playbackID == currentPlaybackID else { return }
                self.onFinished?()
            }
        }
    }

    /// Build an `AVPlayerItem` ahead of time so its stream is already open when
    /// the track starts. `key` must match the `cacheKey` later passed to
    /// `play(url:cacheKey:...)`.
    func preloadNext(url: String, key: String) async {
        guard preloadedItems[key] == nil, let u = URL(string: url) else { return }
        let item = makePlaybackItem(url: u)
        preloadedItems[key] = item
        preloadOrder.append(key)
        evictPreloadsIfNeeded()
    }

    /// Pop a preloaded item so it can be used as the current playback item.
    private func takePreloaded(_ key: String) -> AVPlayerItem? {
        guard let item = preloadedItems.removeValue(forKey: key) else { return nil }
        preloadOrder.removeAll { $0 == key }
        return item
    }

    /// Keep at most `preloadLimit` prefetched streams alive, dropping the
    /// oldest. Prefetched items buffer in the background, so an unbounded
    /// dictionary would hold bandwidth and memory for tracks never reached.
    private func evictPreloadsIfNeeded() {
        while preloadOrder.count > preloadLimit {
            let stale = preloadOrder.removeFirst()
            preloadedItems.removeValue(forKey: stale)
        }
    }

    private func invalidatePreloads(except keep: String? = nil) {
        for key in preloadedItems.keys where key != keep {
            preloadedItems.removeValue(forKey: key)
        }
        preloadOrder.removeAll { $0 != keep }
    }

    private func cancelPendingTimeout() {
        pendingLoadTimeoutTask?.cancel()
        pendingLoadTimeoutTask = nil
    }

    /// Called as soon as a new track is chosen. The old player must stop and
    /// release its callbacks immediately, otherwise a pending time tick can
    /// briefly overwrite the new track's zero progress.
    ///
    /// Preloads are deliberately kept: the item prefetched for the track about
    /// to play is exactly what makes the switch fast.
    func prepareForNewTrack(keepCurrentPlaying: Bool = true) {
        playbackID = UUID()
        cancelPendingTimeout()
        pendingItem = nil
        if !keepCurrentPlaying {
            player?.pause()
            player = nil
            stopObservers()
            currentTime = 0
            duration = 0
            isPlaying = false
            invalidatePreloads()
        }
        errorMessage = nil
        isBuffering = true
        notifyState()
    }

    func togglePlay() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
        notifyState()
        updateNowPlayingPlayState()
    }

    func pause() {
        player?.pause()
        isPlaying = false
        notifyState()
        updateNowPlayingPlayState()
    }

    func seek(to time: TimeInterval) {
        guard let player else { return }
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600))
        currentTime = time
        notifyState()
    }

    func stop() {
        player?.pause()
        player = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        stopObservers()
        invalidatePreloads()
        notifyState()
    }

    /// Item-scoped observers only. Safe to run on every track change — the
    /// progress observer lives on the player and must be left alone.
    private func stopItemObservers() {
        statusObserver = nil
        playbackBufferEmptyObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
    }

    /// Full teardown, including the player-lifetime progress observer. Only for
    /// destroying the player, not for switching tracks.
    private func stopObservers() {
        if let player, let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        stopItemObservers()
    }

    private func updateNowPlaying(title: String, artist: String, artworkURL: String) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: 0,
            MPNowPlayingInfoPropertyPlaybackRate: 1
        ]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        // Cover art loads off the main actor: a synchronous Data(contentsOf:)
        // here blocked the main thread right as audio was about to start.
        guard let url = URL(string: artworkURL) else { return }
        Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data) else { return }
            await MainActor.run {
                guard let self else { return }
                var current = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                guard current[MPMediaItemPropertyTitle] as? String == title else { return }
                current[MPMediaItemPropertyArtwork] =
                    MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                MPNowPlayingInfoCenter.default().nowPlayingInfo = current
                self.notifyState()
            }
        }
    }

    func setPendingMetadata(songId: String) {
        currentSongId = songId
    }

    private func updateNowPlayingProgress() {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1 : 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func updateNowPlayingPlayState() {
        updateNowPlayingProgress()
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlay() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlay() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onFinished?() }
            return .success
        }
    }
}

// MARK: - App store

@MainActor
final class AppStore: ObservableObject {
    static let shared = AppStore()
    private static let log = Logger(subsystem: "com.duckmusic.bubble.swift", category: "AppStore")

    let qq = QQMusicSource()
    let audio = AudioEngine()

    @Published var currentSong: Song?
    @Published var queue: [Song] = []
    @Published var queueIndex = 0
    @Published var isPlaying = false
    @Published var playMode: PlayMode = .listLoop
    @Published var quality: Quality = .high
    @Published var lyrics: [LyricLine] = []
    /// Favorites keep the full Song (not just IDs) so the favorites list can be
    /// rendered offline — same as the RN `libraryStore`.
    @Published var favoriteSongs: [Song] = []
    @Published var recentSongs: [Song] = []
    @Published var showPlayer = false
    @Published var showSearch = false
    @Published var showSettings = false
    @Published var showLoginGate = false
    @Published var toast: String?
    /// Set when the user taps "查看歌手"/"查看专辑" in a song menu.
    /// Wrapped for `.sheet(item:)` presentation.
    @Published var singerFilter: SongRef?
    @Published var albumFilter: SongRef?
    /// 待打开的歌单/合集详情（Discover 页卡片点击）
    @Published var openCollection: CollectionRef?
    /// 「添加到歌单」选择器要处理的歌曲（nil 时不展示）
    @Published var playlistPickerSong: Song?
    /// 每次点击「添加到歌单」递增，保证重复点同一首歌也能触发弹窗。
    @Published var playlistPickerRequest = 0
    /// 登录态（cookie/token 存 Keychain，仅非敏感信息进 state）
    @Published var isLoggedIn = false
    @Published var uin = ""
    @Published var nickname = ""
    /// 登录用户的云端歌单（Mine 页展示）与「我喜欢」歌单 id
    @Published var cloudPlaylists: [QQMusicSource.UserPlaylist] = []
    @Published var likesPlaylistId = ""
    /// 账号数据拉取中（下拉刷新 / 「重新拉取」按钮共用，防止重复触发）
    @Published var isRefreshing = false
    /// 最近一次账号同步（拉取或写入）失败的持久提示。与一闪而过的 toast 不同，
    /// 它会一直留在「我的」页直到下次成功，避免「同步失败被吞掉」的错觉。
    @Published var lastSyncError: String?
    /// 拉取去重锁：登录拉取 / 进 Mine 自动刷新 / 手动刷新可能并发，避免重复请求。
    private var isFetchingUserData = false
    /// 上次成功发起拉取的时间，用于进入 Mine 页时的自动刷新节流。
    private var lastAutoRefreshAt: Date?

    var favoriteIDs: Set<String> { Set(favoriteSongs.map(\.id)) }

    // Mirrored from AudioEngine — SwiftUI views observe AppStore, so progress
    // and playback state must live here (nested @Published objects don't propagate).
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var isBuffering = false
    @Published var playError: String?

    /// Sleep timer: fires pause after the countdown elapses.
    @Published var sleepTimerEndDate: Date?
    private var sleepTimerTask: Task<Void, Never>?

    private var playToken = UUID()
    private var retryCount = 0
    #if DEBUG
    /// Last URL handed to the player — diagnostics only.
    private(set) var lastResolvedURL = ""
    #endif

    init() {
        audio.onStateChange = { [weak self] playing, time, duration, buffering, error in
            guard let self else { return }
            self.isPlaying = playing
            self.currentTime = time
            self.duration = duration
            self.isBuffering = buffering
            // 换源重试期间不把引擎错误直接亮出来，避免错误横幅连续闪现；
            // 最终失败由 handlePlayError 统一提示。
        }
        audio.onFinished = { [weak self] in
            Task { @MainActor in self?.next(auto: true) }
        }
        audio.onError = { [weak self] msg in
            Task { @MainActor in
                guard let self else { return }
                if let song = self.currentSong {
                    await Self.urlCache.removeValue(forKey: Self.cacheKey(song, self.quality))
                }
                self.toast = "播放失败：\(msg)"
                self.handlePlayError(msg)
            }
        }
        // Previously never assigned, so a source that accepted the URL but never
        // produced audio left the spinner running forever.
        audio.onPendingLoadFailed = { [weak self] msg in
            Task { @MainActor in
                guard let self else { return }
                self.isBuffering = false
                if let song = self.currentSong {
                    await Self.urlCache.removeValue(forKey: Self.cacheKey(song, self.quality))
                }
                self.handlePlayError(msg)
            }
        }
        loadLocal()
    }

    /// Cache key shared by resolve / prefetch / preload lookups.
    private static func cacheKey(_ song: Song, _ quality: Quality) -> String {
        "\(song.identifier)_\(quality.rawValue)"
    }

    /// Plugins that produced a URL which failed to play, so a retry lands on a
    /// different source instead of replaying the same dead one.
    private var failedSourceIDs: Set<String> = []

    /// 解析出的播放 URL 内存缓存（借鉴洛雪 SQLite URL 缓存，这里用内存 LRU）。
    /// key = songIdentifier_quality，容量 50，超过整体清空（洛雪同款策略）。
    private static let urlCache = URLResolveCache()

    private func handlePlayError(_ msg: String) {
        isBuffering = false
        // Remember which source handed us the broken URL so the retry asks a
        // different one instead of replaying it until the 15 s timeout.
        let dead = SourceRuntime.shared.lastResolvedPluginID
        if !dead.isEmpty { failedSourceIDs.insert(dead) }

        guard retryCount < 2 else {
            retryCount = 0
            failedSourceIDs.removeAll()
            if queue.count > 1, queueIndex + 1 < queue.count {
                toast = "「\(currentSong?.title ?? "")」播放失败，自动跳过"
                queueIndex += 1
                currentSong = queue[queueIndex]
                isPlaying = true
                Task { await startPlayback() }
            } else {
                isPlaying = false
            }
            return
        }
        retryCount += 1
        toast = "换源重试中…"
        Task { await startPlayback() }
    }

    // MARK: - Playback

    func play(song: Song, from list: [Song]? = nil) {
        if let list { queue = list }
        failedSourceIDs.removeAll()
        retryCount = 0
        if let idx = queue.firstIndex(where: { $0.id == song.id }) {
            queueIndex = idx
        } else {
            // Song isn't in the (stale) queue. Previously this fell back to
            // index 0, which replayed whatever was already queued — the
            // "点哪首都在播同一首" bug. Start a fresh queue with the tapped song.
            queue = [song]
            queueIndex = 0
        }
        currentSong = queue[queueIndex]
        isPlaying = true
        resetProgress()
        Task { await startPlayback() }
        addRecent(song)
    }

    func playAll(_ songs: [Song], index: Int = 0) {
        guard !songs.isEmpty else { return }
        queue = songs
        queueIndex = index
        currentSong = songs[index]
        isPlaying = true
        resetProgress()
        Task { await startPlayback() }
    }

    func togglePlay() {
        guard currentSong != nil else { return }
        audio.togglePlay()
        isPlaying = audio.isPlaying
    }

    func next(auto: Bool = false) {
        guard !queue.isEmpty else { return }
        // A new track gets a clean slate: dead source exclusions belong to the
        // track that failed, not to the next one.
        failedSourceIDs.removeAll()
        retryCount = 0
        switch playMode {
        case .singleLoop:
            if auto { Task { await startPlayback() }; return }
            fallthrough
        case .shuffle:
            queueIndex = (queueIndex + 1 + Int.random(in: 1..<max(2, queue.count))) % queue.count
        case .sequence:
            if queueIndex + 1 >= queue.count {
                if auto { audio.stop(); isPlaying = false; return }
                queueIndex = 0
            } else { queueIndex += 1 }
        case .listLoop:
            queueIndex = (queueIndex + 1) % queue.count
        }
        currentSong = queue[queueIndex]
        isPlaying = true
        resetProgress()  // 立刻清进度，不等异步 startPlayback
        Task { await startPlayback() }
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if audio.currentTime > 3 { audio.seek(to: 0); return }
        failedSourceIDs.removeAll()
        retryCount = 0
        queueIndex = (queueIndex - 1 + queue.count) % queue.count
        currentSong = queue[queueIndex]
        resetProgress()
        Task { await startPlayback() }
    }

    func cycleMode() {
        let all = PlayMode.allCases
        playMode = all[(all.firstIndex(of: playMode)! + 1) % all.count]
        toast = playMode.rawValue
    }

    /// Manual retry from the dock / player error state.
    func retryPlayback() {
        playError = nil
        retryCount = 0
        failedSourceIDs.removeAll()
        Task { await startPlayback() }
    }

    /// Play whatever is at the current queueIndex (used by the queue sheet).
    func playCurrent() async {
        await startPlayback()
    }

    // MARK: - Sleep timer

    func startSleepTimer(minutes: Int) {
        cancelSleepTimer()
        sleepTimerEndDate = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepTimerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            guard let self else { return }
            self.audio.pause()
            self.isPlaying = false
            self.sleepTimerEndDate = nil
            self.toast = "睡眠定时结束，已暂停播放"
        }
        toast = "已设定 \(minutes) 分钟后暂停"
    }

    func cancelSleepTimer() {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerEndDate = nil
    }

    /// Resolve a playable URL purely through lx source plugins.
    /// This app's whole model is plugin-based resolution (like lx-music):
    /// no hardcoded QQ vkey / cross-source fallback. The only pre-step is
    /// resolving a real songmid for Feed cards that only carry a numeric id
    /// (metadata, not a playback fallback).
    private func resolvePlayableURL(for song: Song, fast: Bool = false) async -> String? {
        let cacheKey = Self.cacheKey(song, quality)
        if let cached = await Self.urlCache.value(forKey: cacheKey) {
            NSLog("[BM-Parse] cache HIT %@", cacheKey)
            return cached
        }
        var resolved = song
        let mid = song.songmid.isEmpty ? song.songid : song.songmid
        if (song.source == "tx" || song.source.isEmpty),
           !QQMusicSource.looksLikeSongmid(mid), !song.title.isEmpty,
           let hit = try? await qq.search(keyword: "\(song.title) \(song.artist)", page: 1).first {
            resolved = hit
        }
        let platform = resolved.source.isEmpty ? "tx" : resolved.source
        let excluded = failedSourceIDs
        // `fast` starts audio as soon as any quality answers, walking down to
        // 128k; the preferred quality is retried in the background so later
        // plays of the same song are upgraded.
        let result = fast
            ? await SourceRuntime.shared.resolveURLFast(platform: platform, song: resolved,
                                                        quality: quality.rawValue,
                                                        excluding: excluded)
            : await SourceRuntime.shared.resolveURL(platform: platform, song: resolved,
                                                    quality: quality.rawValue,
                                                    excluding: excluded)
        if let result { await Self.urlCache.setValue(result, forKey: cacheKey,
                                                     quality: quality.rawValue) }
        return result
    }

    /// 切歌/重播时立即清空进度与歌词，覆盖音源解析的等待窗口，
    /// 避免 UI 出现"新歌名 + 旧进度"。
    private func resetProgress() {
        currentTime = 0
        duration = 0
        lyrics = []
        playError = nil
    }

    /// 播放当前歌曲时提前解析下一首 URL。洛雪会在临近结束时预取，
    /// 这里改成当前播放启动后立即预取，切歌时缓存可直接命中。
    private func prefetchNextURL() {
        guard queue.count > 1 else { return }
        var nextIndex: Int
        switch playMode {
        case .singleLoop: return                       // next is this same track
        case .sequence: nextIndex = min(queueIndex + 1, queue.count - 1)
        default: nextIndex = (queueIndex + 1) % queue.count
        }
        guard nextIndex != queueIndex else { return }
        let nextSong = queue[nextIndex]
        let nextQuality = quality
        let key = Self.cacheKey(nextSong, nextQuality)
        Task { [weak self] in
            guard let self else { return }
            var url = await Self.urlCache.value(forKey: key)
            if url == nil {
                var resolved = nextSong
                // Same songmid pre-step as resolvePlayableURL, otherwise Feed
                // cards prefetch a URL for the wrong id and it never hits.
                let mid = nextSong.songmid.isEmpty ? nextSong.songid : nextSong.songmid
                if (nextSong.source == "tx" || nextSong.source.isEmpty),
                   !QQMusicSource.looksLikeSongmid(mid), !nextSong.title.isEmpty,
                   let hit = try? await self.qq.search(
                       keyword: "\(nextSong.title) \(nextSong.artist)", page: 1).first {
                    resolved = hit
                }
                url = await SourceRuntime.shared.resolveURL(
                    platform: resolved.source.isEmpty ? "tx" : resolved.source,
                    song: resolved,
                    quality: nextQuality.rawValue
                )
                if let url {
                    await Self.urlCache.setValue(url, forKey: key,
                                                 quality: nextQuality.rawValue)
                }
            }
            guard let url else { return }
            await self.audio.preloadNext(url: url, key: key)
        }
    }

    private func startPlayback() async {
        guard let song = currentSong else { return }
        let token = UUID()
        playToken = token
        let started = Date()
        audio.prepareForNewTrack()
        resetProgress()
        // First attempt walks down to 128k so sound starts fast; retries ask
        // for the preferred quality only, since a fallback already satisfied
        // "play something".
        let fast = retryCount == 0
        let url = await resolvePlayableURL(for: song, fast: fast)
        let resolveMS = Int(Date().timeIntervalSince(started) * 1000)
        guard token == playToken else { return }
        if let url {
            NSLog("[BM-Parse] %@ resolved in %dms", song.title, resolveMS)
            #if DEBUG
            lastResolvedURL = url
            #endif
            audio.setPendingMetadata(songId: song.identifier)
            await audio.play(
                url: url,
                cacheKey: Self.cacheKey(song, quality),
                title: song.title,
                artist: song.artist,
                artworkURL: song.cover
            )
            Task { [weak self] in
                let fetched = try? await self?.qq.lyrics(for: song)
                guard let self, self.playToken == token, let fetched else { return }
                self.lyrics = fetched
            }
            isPlaying = true
            retryCount = 0
            playError = nil
            prefetchNextURL()
        } else {
            if audio.hasCurrentTrack {
                isPlaying = audio.isPlaying
                isBuffering = false
                playError = nil
                retryCount = 0
            } else if queue.count > 1, queueIndex + 1 < queue.count {
                toast = "「\(song.title)」暂无试听，自动跳过"
                queueIndex += 1
                currentSong = queue[queueIndex]
                isPlaying = true
                Task { await startPlayback() }
            } else {
                toast = "暂无可播放音源"
                isPlaying = false
                isBuffering = false
            }
        }
    }

    // MARK: - Auth

    /// 保存登录态。cookie/token 写 Keychain，uin 持久化到 UserDefaults。
    func login(cookie: String, uin newUin: String, token: String) {
        self.uin = newUin
        isLoggedIn = true
        Keychain.set(key: "qq_cookie", value: cookie)
        Keychain.set(key: "qq_token", value: token)
        UserDefaults.standard.set(newUin, forKey: "qq_uin")
        toast = "登录成功"
        Task { await fetchUserData() }
    }

    func logout() {
        isLoggedIn = false
        uin = ""
        nickname = ""
        cloudPlaylists = []
        likesPlaylistId = ""
        Keychain.delete(key: "qq_cookie")
        Keychain.delete(key: "qq_token")
        UserDefaults.standard.removeObject(forKey: "qq_uin")
        toast = "已退出登录"
    }

    func restoreSession() {
        guard let savedUin = UserDefaults.standard.string(forKey: "qq_uin"),
              Keychain.get(key: "qq_cookie") != nil,
              let token = Keychain.get(key: "qq_token"), token.count > 10 else { return }
        uin = savedUin
        isLoggedIn = true
        Task { await fetchUserData() }
    }

    /// 登录后拉用户主页：昵称、我的歌单、「我喜欢」id，并把账号云端收藏
    /// 同步为本地收藏（登录态下收藏完全以账号为准）。
    ///
    /// `userInitiated` 区分「登录/恢复时的静默拉取」与「用户主动下拉/点按钮刷新」：
    /// 后者才会弹成功 toast 并显示刷新指示，避免每次启动都打扰用户。
    /// 两种路径共用同一份拉取逻辑，结果都会落到 lastSyncError 供「我的」页展示。
    func fetchUserData(userInitiated: Bool = false) async {
        guard isLoggedIn, let cookie = Keychain.get(key: "qq_cookie") else {
            if userInitiated {
                toast = "请先登录后再拉取账号数据"
            }
            return
        }
        // 并发去重：登录拉取与进 Mine 页自动刷新可能几乎同时触发，
        // 用同一把锁避免两个请求打架（后者直接复用前者的结果）。
        // 手动刷新（userInitiated）不受此锁限制——用户主动点刷新必须真的重新拉。
        if !userInitiated && isFetchingUserData { return }
        isFetchingUserData = true
        defer { isFetchingUserData = false }
        if userInitiated {
            isRefreshing = true
            lastSyncError = nil
        }
        defer { if userInitiated { isRefreshing = false } }
        lastAutoRefreshAt = Date()

        let profile = await qq.fetchUserProfile(cookie: cookie, uin: uin)
        if let profile {
            nickname = profile.nickname
            cloudPlaylists = profile.playlists
            likesPlaylistId = profile.likesDirid
        } else if userInitiated {
            // profile 为空通常意味着 cookie 失效或鉴权没通过（g_tk 退化等）。
            lastSyncError = "拉取账号资料失败，请检查登录状态后重试"
        }

        // 「我喜欢」置顶卡片读的就是云端歌单，这里把它的曲目同步成本地喜欢，
        // 使列表页、播放器红心与账号保持一致。
        if !likesPlaylistId.isEmpty {
            let cloudLikes = await qq.playlistDetail(dissid: likesPlaylistId, cookie: cookie, uin: uin)
            if !cloudLikes.isEmpty {
                favoriteSongs = cloudLikes
                saveLocal()
            } else if userInitiated {
                lastSyncError = "已拉取歌单，但「我喜欢」列表为空或读取失败"
            }
        }

        if userInitiated && lastSyncError == nil {
            toast = "已重新拉取账号数据"
        }
    }

    /// 「我的」页下拉刷新 / 「重新拉取账号数据」按钮共用的入口。
    func refreshAccountData() async {
        await fetchUserData(userInitiated: true)
    }

    /// 进入「我的」页时自动刷新。静默执行（不弹 toast / 不显示刷新指示），
    /// 并做 30 秒节流 + 并发去重，避免来回切 tab 造成重复请求或与手动刷新打架。
    func refreshAccountDataOnAppear() async {
        guard isLoggedIn else { return }
        let now = Date()
        if let last = lastAutoRefreshAt, now.timeIntervalSince(last) < 30 { return }
        // 静默拉取；并发去重由 fetchUserData 内部的 isFetchingUserData 负责。
        await fetchUserData(userInitiated: false)
    }

    // MARK: - Favorites / history

    /// 红心/收藏：本地立即生效，登录时同步到账号的「我喜欢」。
    func toggleFavorite(_ song: Song) {
        let wasFavorite = favoriteIDs.contains(song.id)
        if wasFavorite {
            favoriteSongs.removeAll { $0.id == song.id }
            toast = "已取消收藏"
        } else {
            favoriteSongs.insert(song, at: 0)
            toast = "已收藏"
        }
        saveLocal()
        if isLoggedIn, let cookie = Keychain.get(key: "qq_cookie") {
            let liked = !wasFavorite
            Task {
                let ok = await qq.setCloudLike(song, liked: liked, cookie: cookie, uin: uin)
                if !ok {
                    let message = liked ? "「\(song.title)」收藏未同步到账号，仅保存在本地" : "「\(song.title)」取消收藏未同步到账号，仅本地已取消"
                    toast = message
                    lastSyncError = message + " · 可在「我的」页重试"
                } else {
                    // 本次写入成功即代表同步已恢复，清掉此前的失败提示。
                    // 不再用文案关键词匹配（那样易漏清，导致成功后仍残留黄条）。
                    lastSyncError = nil
                }
            }
        }
    }

    func isFavorite(_ song: Song) -> Bool { favoriteIDs.contains(song.id) }

    /// 请求打开「添加到歌单」选择器。计数器保证重复点同一首歌也能触发。
    func requestAddToPlaylist(_ song: Song) {
        playlistPickerSong = song
        playlistPickerRequest += 1
    }

    /// 把一首歌加入指定的云端歌单。`playlist` 的 `dirid` 是写 id，`id` 是读用 dissid。
    func addToPlaylist(_ playlist: QQMusicSource.UserPlaylist, song: Song) async {
        guard isLoggedIn, let cookie = Keychain.get(key: "qq_cookie") else {
            toast = "请先登录后再添加到歌单"
            return
        }
        guard playlist.dirid > 0 else {
            toast = "这个歌单无法添加歌曲"
            return
        }
        toast = "正在添加…"
        let ok = await qq.addSong(toPlaylistDirid: String(playlist.dirid),
                                  dissid: playlist.id, song: song,
                                  cookie: cookie, uin: uin)
        // code=0 对已存在的歌可能是幂等成功，所以文案用「已添加到」而非「添加成功」。
        if ok {
            toast = "已添加到「\(playlist.title)」"
            // 本次写入成功即代表同步已恢复，清掉此前残留的失败提示。
            lastSyncError = nil
        } else {
            let message = "「\(song.title)」添加到「\(playlist.title)」失败，未同步到账号"
            toast = message
            lastSyncError = message + " · 可在「我的」页重试"
        }
    }

    private func addRecent(_ song: Song) {
        recentSongs.removeAll { $0.id == song.id }
        recentSongs.insert(song, at: 0)
        if recentSongs.count > 50 { recentSongs = Array(recentSongs.prefix(50)) }
        saveLocal()
    }

    func clearRecent() { recentSongs = []; saveLocal() }

    // MARK: - Queue operations

    /// Insert right after the current track ("下一首播放").
    func playNext(_ song: Song) {
        if let existing = queue.firstIndex(where: { $0.id == song.id }), existing == queueIndex + 1 {
            toast = "已在下一首"; return
        }
        queue.removeAll { $0.id == song.id && $0.id != currentSong?.id }
        let insertAt = min(queueIndex + 1, queue.count)
        queue.insert(song, at: insertAt)
        toast = "已设为下一首播放"
    }

    /// Append to the end of the queue.
    func addToQueue(_ song: Song) {
        if queue.contains(where: { $0.id == song.id }) {
            toast = "已在播放队列中"; return
        }
        queue.append(song)
        toast = "已加入播放队列"
    }

    func removeFromQueue(at offsets: IndexSet) {
        let playingID = currentSong?.id
        let removedBefore = offsets.filter { $0 < queueIndex }.count
        queue.remove(atOffsets: offsets)
        if let playingID, !queue.contains(where: { $0.id == playingID }) {
            // The playing track was removed — move to a neighbour.
            queueIndex = min(queueIndex, max(0, queue.count - 1))
            if queue.isEmpty { currentSong = nil; audio.stop(); isPlaying = false }
            else { currentSong = queue[queueIndex]; Task { await startPlayback() } }
            return
        }
        queueIndex = max(0, queueIndex - removedBefore)
    }

    func moveInQueue(from source: IndexSet, to destination: Int) {
        let playingID = currentSong?.id
        queue.move(fromOffsets: source, toOffset: destination)
        if let playingID, let idx = queue.firstIndex(where: { $0.id == playingID }) {
            queueIndex = idx
        }
    }

    func clearQueue() {
        queue.removeAll()
        queueIndex = 0
        currentSong = nil
        audio.stop()
        isPlaying = false
        toast = "已清空播放队列"
    }

    // MARK: - Persistence

    private func loadLocal() {
        restoreSession()
        let d = UserDefaults.standard
        if let data = d.data(forKey: "favoriteSongs"),
           let songs = try? JSONDecoder().decode([Song].self, from: data) {
            favoriteSongs = songs
        }
        if let data = d.data(forKey: "recent"),
           let songs = try? JSONDecoder().decode([Song].self, from: data) {
            recentSongs = songs
        }
    }

    func saveLocalPublic() { saveLocal() }

    private func saveLocal() {
        let d = UserDefaults.standard
        if let data = try? JSONEncoder().encode(favoriteSongs) {
            d.set(data, forKey: "favoriteSongs")
        }
        if let data = try? JSONEncoder().encode(recentSongs) {
            d.set(data, forKey: "recent")
        }
    }
}

/// Resolved play URLs, keyed by `"<song identifier>_<quality>"`.
///
/// Signed CDN URLs (QQ vkey & friends) expire within minutes, so entries carry
/// a TTL — returning a stale URL just costs a 15 s AVPlayer timeout. Capacity
/// pressure evicts the least-recently-used entry instead of wiping the whole
/// cache, which used to throw away every warm URL at once.
actor URLResolveCache {
    private struct Entry {
        let url: String
        /// Quality actually returned — a 128k fallback must not be handed back
        /// as if it satisfied a flac request forever.
        let quality: String
        let expires: Date
    }

    private var dict: [String: Entry] = [:]
    private var order: [String] = []
    private let capacity = 50
    private let ttl: TimeInterval = 20 * 60

    func value(forKey key: String) -> String? {
        guard let entry = dict[key] else { return nil }
        guard entry.expires > Date() else {
            dict.removeValue(forKey: key)
            order.removeAll { $0 == key }
            return nil
        }
        touch(key)
        return entry.url
    }

    /// The quality a cached entry actually resolved at, so callers can tell a
    /// fallback hit from a true match.
    func resolvedQuality(forKey key: String) -> String? {
        dict[key].flatMap { $0.expires > Date() ? $0.quality : nil }
    }

    func contains(_ key: String) -> Bool { value(forKey: key) != nil }

    func removeValue(forKey key: String) {
        dict.removeValue(forKey: key)
        order.removeAll { $0 == key }
    }

    func setValue(_ url: String, forKey key: String, quality: String) {
        dict[key] = Entry(url: url, quality: quality,
                          expires: Date().addingTimeInterval(ttl))
        touch(key)
        while order.count > capacity, let oldest = order.first {
            order.removeFirst()
            dict.removeValue(forKey: oldest)
        }
    }

    /// Move `key` to the most-recently-used end.
    private func touch(_ key: String) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}
