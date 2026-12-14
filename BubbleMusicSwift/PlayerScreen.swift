import SwiftUI

struct PlayerScreen: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var showQuality = false
    @State private var showTimer = false
    @State private var dragTime: Double?

    private var song: Song? { store.currentSong }

    var body: some View {
        ZStack {
            theme.page.ignoresSafeArea()

            VStack(spacing: 0) {
                // Header
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.down").font(.system(size: 20, weight: .semibold))
                            .foregroundColor(theme.text).frame(width: 44, height: 44)
                            .background(theme.panelStrong).clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Text("正在播放").font(.system(size: 14, weight: .semibold)).foregroundColor(theme.text).kerning(1)
                    Spacer()
                    if let song {
                        Button { store.requestAddToPlaylist(song) } label: {
                            Image(systemName: "folder.badge.plus")
                                .font(.system(size: 18))
                                .foregroundColor(theme.text)
                                .frame(width: 44, height: 44)
                                .background(theme.panelStrong).clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        Button { store.toggleFavorite(song) } label: {
                            Image(systemName: store.isFavorite(song) ? "heart.fill" : "heart")
                                .font(.system(size: 19))
                                .foregroundColor(store.isFavorite(song) ? theme.accent : theme.text)
                                .frame(width: 44, height: 44)
                                .background(theme.panelStrong).clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 8)

                Spacer(minLength: 10)

                // Stage: vinyl or lyrics
                ZStack {
                    if let song {
                        if showLyrics {
                            LyricView(lyrics: store.lyrics, currentTime: store.currentTime)
                                .transition(.opacity)
                        } else {
                            VinylDisc(cover: song.cover, isPlaying: store.isPlaying, isBuffering: store.isBuffering)
                                .transition(.opacity)
                                .onTapGesture { withAnimation { showLyrics = true } }
                        }
                    }
                }
                .frame(height: UIScreen.main.bounds.width * 0.68)
                .animation(.easeInOut(duration: 0.32), value: showLyrics)

                Spacer(minLength: 10)

                // Meta
                VStack(spacing: 6) {
                    Text(song?.title ?? "未播放").font(.system(size: 22, weight: .heavy)).foregroundColor(theme.text).lineLimit(1)
                    Text(song?.artist ?? "").font(.system(size: 14)).foregroundColor(theme.textSecondary)
                }
                .padding(.horizontal, 20)

                if let msg = store.playError {
                    HStack {
                        Text("播放失败：\(msg)").font(.system(size: 12)).foregroundColor(theme.danger)
                        Spacer()
                        Button("重试") { store.play(song: store.currentSong!) }
                            .font(.system(size: 12, weight: .bold)).foregroundColor(theme.accent)
                    }
                    .padding(.horizontal, 20).padding(.top, 8)
                }

                // Progress
                VStack(spacing: 4) {
                    ProgressBar(value: Binding(
                        get: { dragTime ?? store.currentTime },
                        set: { dragTime = $0 }
                    ), maximum: store.duration) { time in
                        store.audio.seek(to: time)
                        dragTime = nil
                    }
                    HStack {
                        Text(formatTime(dragTime ?? store.currentTime)).foregroundColor(theme.textMuted)
                        Spacer()
                        Text("-\(formatTime(max(0, store.duration - (dragTime ?? store.currentTime))))").foregroundColor(theme.textMuted)
                    }
                    .font(.system(size: 12).monospacedDigit())
                }
                .padding(.horizontal, 20).padding(.top, 20)

                // Controls
                HStack(spacing: 22) {
                    Button {
                        impactFeedback()
                        store.cycleMode()
                    } label: {
                        Image(systemName: store.playMode.icon).font(.system(size: 20))
                            .foregroundColor(theme.text).frame(width: 44, height: 44)
                            .background(theme.panelStrong).clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    Button {
                        impactFeedback()
                        store.previous()
                    } label: {
                        Image(systemName: "backward.fill").font(.system(size: 22))
                            .foregroundColor(theme.text).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    Button {
                        impactFeedback()
                        store.togglePlay()
                    } label: {
                        // 解析/缓冲中显示菊花，否则显示播放/暂停图标。
                        if store.isBuffering {
                            ProgressView().tint(theme.onAccent)
                                .frame(width: 64, height: 64)
                        } else {
                            Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 30))
                                .foregroundColor(theme.onAccent)
                                .frame(width: 64, height: 64)
                        }
                    }
                    .background(theme.accentGradient)
                    .clipShape(Circle())
                    .shadow(color: theme.accent.opacity(0.35), radius: 14, y: 6)
                    .buttonStyle(.plain)
                    Button {
                        impactFeedback()
                        store.next()
                    } label: {
                        Image(systemName: "forward.fill").font(.system(size: 22))
                            .foregroundColor(theme.text).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    Button { showQueue = true } label: {
                        Image(systemName: "list.bullet").font(.system(size: 20))
                            .foregroundColor(theme.text).frame(width: 44, height: 44)
                            .background(theme.panelStrong).clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 16)

                // Footer pills
                HStack(spacing: 10) {
                    PillButton(icon: "sliders", text: store.quality.label) { showQuality = true }
                    SleepTimerPill { showTimer = true }
                    PillButton(icon: showLyrics ? "disc" : "align-left", text: showLyrics ? "唱片" : "歌词") {
                        withAnimation { showLyrics.toggle() }
                    }
                }
                .padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 20)
            }
        }
        .sheet(isPresented: $showQueue) { QueueSheet().environmentObject(store) }
        .sheet(isPresented: $showQuality) { QualitySheet().environmentObject(store) }
        .sheet(isPresented: $showTimer) { TimerSheet().environmentObject(store) }
        .onChange(of: store.currentSong?.id) { _ in
            showLyrics = false
            dragTime = nil  // 切歌时清掉拖动残留，避免进度条卡在旧值
        }
    }

    private func formatTime(_ t: TimeInterval) -> String {
        guard t.isFinite, t > 0 else { return "0:00" }
        return String(format: "%d:%02d", Int(t) / 60, Int(t) % 60)
    }
}

// MARK: - Vinyl disc

struct VinylDisc: View {
    @EnvironmentObject var theme: Theme
    let cover: String
    let isPlaying: Bool
    let isBuffering: Bool
    /// Accumulated rotation from previous play sessions, so resuming
    /// continues from where it froze instead of snapping back to 0.
    @State private var baseAngle: Double = 0
    @State private var lastStart = Date()

    // 16s per revolution, same as RN.
    private static let secondsPerRevolution: Double = 16

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !isPlaying)) { context in
            let angle = currentAngle(at: context.date)
            ZStack {
                RemoteImage(url: cover, cornerRadius: 0,
                            targetPoints: UIScreen.main.bounds.width * 0.68)
                    .clipShape(Circle())
                    .overlay(
                        Circle().stroke(theme.borderLight, lineWidth: 1)
                            .scaleEffect(0.94)
                    )
                    .overlay(
                        Circle().stroke(theme.borderLight, lineWidth: 1)
                            .scaleEffect(0.86)
                    )
                    .overlay(
                        Circle().stroke(theme.borderLight, lineWidth: 1)
                            .scaleEffect(0.78)
                    )
                    .overlay(
                        Circle().stroke(theme.borderLight, lineWidth: 1)
                            .scaleEffect(0.70)
                    )
                // Center hub: buffering spinner while resolving, otherwise the label.
                ZStack {
                    Circle().fill(theme.accent).frame(width: 54, height: 54)
                    if isBuffering {
                        ProgressView()
                            .tint(theme.onAccent)
                            .scaleEffect(0.9)
                    } else {
                        Circle().fill(theme.page).frame(width: 13, height: 13)
                    }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(width: UIScreen.main.bounds.width * 0.68)
            .rotationEffect(.degrees(angle))
        }
        .shadow(color: .black.opacity(0.4), radius: 24, y: 12)
        .onChange(of: isPlaying) { playing in
            // Freeze the accumulated angle when pausing; restart the clock on resume.
            if playing {
                lastStart = Date()
            } else {
                baseAngle = currentAngle(at: Date())
            }
        }
    }

    private func currentAngle(at date: Date) -> Double {
        guard isPlaying else { return baseAngle }
        let elapsed = date.timeIntervalSince(lastStart)
        return baseAngle + elapsed / Self.secondsPerRevolution * 360
    }
}

// MARK: - Lyric view

struct LyricView: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    let lyrics: [LyricLine]
    let currentTime: TimeInterval

    private var activeIndex: Int {
        guard !lyrics.isEmpty else { return 0 }
        var idx = 0
        for (i, line) in lyrics.enumerated() where line.time <= currentTime + 0.3 { idx = i }
        return idx
    }

    var body: some View {
        Group {
            if lyrics.isEmpty {
                Text("暂无歌词").font(.system(size: 15)).foregroundColor(theme.textMuted)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 20) {
                            ForEach(Array(lyrics.enumerated()), id: \.element.id) { i, line in
                                Text(line.text)
                                    .font(.system(size: i == activeIndex ? 17 : 15, weight: i == activeIndex ? .heavy : .medium))
                                    .foregroundColor(i == activeIndex ? theme.text : theme.textMuted)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .id(i)
                                    .onTapGesture { store.audio.seek(to: line.time) }
                            }
                        }
                        .padding(.vertical, 60)
                    }
                    .onChange(of: activeIndex) { idx in
                        withAnimation { proxy.scrollTo(idx, anchor: .center) }
                    }
                    .mask(
                        LinearGradient(colors: [.clear, .black, .black, .clear],
                                       startPoint: .top, endPoint: .bottom)
                    )
                }
            }
        }
        .frame(height: UIScreen.main.bounds.width * 0.68)
    }
}

// MARK: - Progress bar

struct ProgressBar: View {
    @EnvironmentObject var theme: Theme
    @Binding var value: Double
    let maximum: Double
    let onCommit: (Double) -> Void

    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let ratio = maximum > 0 ? min(1, max(0, value / maximum)) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.12)).frame(height: 5)
                Capsule().fill(theme.accent).frame(width: geo.size.width * ratio, height: 5)
                Circle().fill(theme.text).frame(width: 14, height: 14)
                    .offset(x: geo.size.width * ratio - 7)
                    .shadow(radius: 3)
            }
            .frame(height: 14)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        dragging = true
                        value = max(0, min(maximum, Double(g.location.x / geo.size.width) * maximum))
                    }
                    .onEnded { _ in dragging = false; onCommit(value) }
            )
        }
        .frame(height: 14)
    }
}

// MARK: - Footer pill

struct PillButton: View {
    @EnvironmentObject var theme: Theme
    let icon: String, text: String, action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 14))
                Text(text).font(.system(size: 12, weight: .medium))
            }
            .foregroundColor(theme.text)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(theme.panelStrong)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Sheets

struct QueueSheet: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationView {
            Group {
                if store.queue.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "list.bullet").font(.system(size: 40)).foregroundColor(theme.textMuted)
                        Text("播放队列为空").font(.system(size: 14)).foregroundColor(theme.textMuted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(Array(store.queue.enumerated()), id: \.element.id) { idx, song in
                            HStack(spacing: 12) {
                                Image(systemName: store.currentSong?.id == song.id
                                      ? "speaker.wave.2.fill" : "music.note")
                                    .foregroundColor(store.currentSong?.id == song.id
                                                     ? theme.accent : theme.textMuted)
                                    .frame(width: 20)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(song.title)
                                        .font(.system(size: 14, weight: store.currentSong?.id == song.id ? .bold : .regular))
                                        .foregroundColor(store.currentSong?.id == song.id ? theme.accent : theme.text)
                                        .lineLimit(1)
                                    Text(song.artist).font(.system(size: 11)).foregroundColor(theme.textMuted).lineLimit(1)
                                }
                                Spacer()
                                if store.currentSong?.id == song.id {
                                    Text("正在播放").font(.system(size: 10)).foregroundColor(theme.accent)
                                } else if idx == store.queueIndex + 1 {
                                    Text("下一首").font(.system(size: 10))
                                        .foregroundColor(theme.onAccent)
                                        .padding(.horizontal, 7).padding(.vertical, 3)
                                        .background(theme.accent).clipShape(Capsule())
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                store.queueIndex = idx
                                store.currentSong = song
                                Task { await store.playCurrent() }
                            }
                            .contextMenu { SongContextMenu(song: song) }
                        }
                        .onMove { from, to in store.moveInQueue(from: from, to: to) }
                        .onDelete { store.removeFromQueue(at: $0) }
                    }
                    .listStyle(.plain)
                    .background(Color.clear)
                }
            }
            .background(theme.panel)
            .navigationTitle("播放队列 · \(store.queue.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .bottomBar) {
                    HStack {
                        Button {
                            store.clearQueue()
                        } label: {
                            Label("清空队列", systemImage: "trash")
                                .font(.system(size: 13)).foregroundColor(theme.danger)
                        }
                        Spacer()
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 13)).foregroundColor(theme.textMuted)
                        Text("长按拖动排序")
                            .font(.system(size: 11)).foregroundColor(theme.textMuted)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.foregroundColor(theme.accent)
                }
            }
        }
        
    }
}

struct QualitySheet: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationView {
            List {
                Section {
                    Text("当前生效音质：\(store.quality.label)")
                        .font(.system(size: 13)).foregroundColor(theme.textMuted)
                }
                Section {
                    ForEach(Quality.allCases, id: \.self) { q in
                        Button {
                            store.quality = q
                            if let song = store.currentSong { store.play(song: song) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(q.label).foregroundColor(theme.text)
                                    Text(q.detail).font(.caption).foregroundColor(theme.textMuted)
                                }
                                Spacer()
                                if store.quality == q {
                                    Image(systemName: "checkmark").foregroundColor(theme.accent)
                                }
                            }
                        }
                    }
                }
            }
            .background(Color.clear)
            .background(theme.panel)
            .navigationTitle("音质选择")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.foregroundColor(theme.accent)
                }
            }
        }
        
    }
}

struct TimerSheet: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    @State private var now = Date()
    private let options = [15, 30, 45, 60, 90]

    private var remainingText: String? {
        guard let end = store.sleepTimerEndDate else { return nil }
        let remain = max(0, Int(end.timeIntervalSince(now)))
        return String(format: "%d:%02d", remain / 60, remain % 60)
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 16) {
                Text("睡眠定时").font(.system(size: 18, weight: .heavy)).foregroundColor(theme.text)
                Text("选择时长，到点后自动暂停播放")
                    .font(.system(size: 12)).foregroundColor(theme.textMuted)

                if store.sleepTimerEndDate != nil, let remain = remainingText {
                    HStack(spacing: 12) {
                        Text("将在 \(remain) 后暂停")
                            .font(.system(size: 14, weight: .semibold)).foregroundColor(theme.text)
                        Spacer()
                        Button("取消") { store.cancelSleepTimer() }
                            .font(.system(size: 13)).foregroundColor(theme.danger)
                    }
                    .padding(14)
                    .background(theme.accent.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
                        now = Date()
                    }
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    ForEach(options, id: \.self) { m in
                        Button {
                            store.startSleepTimer(minutes: m)
                            dismiss()
                        } label: {
                            Text("\(m) 分钟").font(.system(size: 13, weight: .semibold))
                                .foregroundColor(theme.text)
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(theme.panelStrong)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(theme.border, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer()
            }
            .padding(20)
            .background(theme.panel)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.foregroundColor(theme.accent)
                }
            }
        }
        
    }
}

/// 生成轻微触感反馈的辅助函数。
private func impactFeedback() {
    let generator = UISelectionFeedbackGenerator()
    generator.selectionChanged()
}

/// 定时 pill：激活时显示 mm:ss 实时倒计时。
struct SleepTimerPill: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var theme: Theme
    var action: () -> Void
    @State private var now = Date()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "moon").font(.system(size: 14))
                if let end = store.sleepTimerEndDate {
                    let remain = max(0, Int(end.timeIntervalSince(now)))
                    Text(String(format: "%d:%02d", remain / 60, remain % 60))
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundColor(theme.accent)
                } else {
                    Text("定时").font(.system(size: 12, weight: .medium))
                }
            }
            .foregroundColor(theme.text)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(theme.panelStrong)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(
                store.sleepTimerEndDate != nil ? theme.accent : theme.border, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            if store.sleepTimerEndDate != nil { now = Date() }
        }
    }
}
