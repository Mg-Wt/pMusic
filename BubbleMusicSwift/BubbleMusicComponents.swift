import SwiftUI
import UIKit

// MARK: - Card container (near-black, hairline border)

struct GlassCard<Content: View>: View {
    @EnvironmentObject var theme: Theme
    var radius: CGFloat = Theme.radiusXL
    var padding: CGFloat = 12
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .background(theme.panel)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(theme.border, lineWidth: 0.5)
            )
    }
}

// MARK: - Remote image with skeleton

/// Process-wide decoded-image cache.
///
/// `AsyncImage` has no cache of its own: every re-appearance re-downloads, and
/// a 50-row cover grid fires 50 concurrent fetches that mostly lose the race
/// with the first render — which is what left album covers showing as empty
/// grey boxes.
///
/// Cache key is `url + "|" + targetSize`, so a 52px thumbnail and a 600px
/// vinyl disc of the same artwork never return each other's image. Cost is
/// estimated from decoded pixel size so large images evict sooner under memory
/// pressure.
final class RemoteImageCache {
    static let shared = RemoteImageCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 300
        cache.totalCostLimit = 40 * 1024 * 1024 // ~40 MB decoded-image budget
    }

    /// Cache key separates by URL *and* requested display size.
    private static func key(for url: String, targetSize: CGSize?) -> NSString {
        guard let size = targetSize else { return url as NSString }
        return "\(url)|\(Int(size.width))x\(Int(size.height))" as NSString
    }

    func image(for url: String, targetSize: CGSize?) -> UIImage? {
        cache.object(forKey: Self.key(for: url, targetSize: targetSize))
    }

    func store(_ image: UIImage, for url: String, targetSize: CGSize?) {
        let key = Self.key(for: url, targetSize: targetSize)
        // Approximate decoded cost: width * height * 4 bytes (RGBA).
        let cost = Int(image.size.width * image.size.height * 4)
        cache.setObject(image, forKey: key, cost: cost)
    }
}

struct RemoteImage: View {
    @EnvironmentObject var theme: Theme
    let url: String
    var cornerRadius: CGFloat = 0
    var placeholder: String = "music.note"
    /// Point size this image will be drawn at. When set, the cover URL is
    /// upgraded to a resolution that stays crisp on Retina screens. Leave nil
    /// for small thumbnails so grids keep requesting lightweight 300px art.
    var targetPoints: CGFloat?
    
    @State private var image: UIImage?
    @State private var lowResImage: UIImage?
    @State private var failed = false
    @State private var isLoading = true

    /// Cache key is the final URL, so a thumbnail and a large render of the
    /// same artwork never return each other's low/high resolution image.
    private var resolvedURL: String {
        guard let targetPoints else { return url }
        return CoverURL.upgraded(url, targetPoints: targetPoints)
    }
    
    /// Low-res URL for progressive loading (uses smaller size)
    private var lowResURL: String {
        guard let targetPoints else { return url }
        // Request a much smaller image for the initial blur placeholder
        let lowResPoints = min(targetPoints * 0.15, 50)
        return CoverURL.upgraded(url, targetPoints: lowResPoints)
    }

    var body: some View {
        ZStack {
            Rectangle().fill(Color.white.opacity(0.06))
            
            // Low-res blur placeholder
            if let lowResImage {
                Image(uiImage: lowResImage)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 8)
                    .opacity(image == nil ? 1 : 0)
                    .animation(.easeInOut(duration: 0.25), value: image != nil)
            }
            
            // High-res image
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .opacity(isLoading ? 0 : 1)
                    .animation(.easeInOut(duration: 0.3), value: isLoading)
            } else if failed {
                Image(systemName: placeholder)
                    .foregroundColor(theme.textMuted)
                    .font(.title)
            } else if isLoading {
                // Skeleton shimmer while loading
                SkeletonShimmer()
            }
        }
        // scaledToFill overflows the frame — clip so callers' fixed frames
        // always hold (prevents banner/card layout blowouts).
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: resolvedURL) { await loadProgressive() }
    }
    
    private func loadProgressive() async {
        isLoading = true
        failed = false
        image = nil
        lowResImage = nil
        
        let targetSize: CGSize? = targetPoints.map { CGSize(width: $0, height: $0) }
        let lowResSize: CGSize? = targetPoints.map { CGSize(width: min($0 * 0.15, 50), height: min($0 * 0.15, 50)) }
        
        // 1. Try to get cached high-res first (fastest path)
        if let hit = RemoteImageCache.shared.image(for: url, targetSize: targetSize) {
            image = hit
            isLoading = false
            return
        }
        
        // 2. Try to get cached low-res for immediate placeholder
        if let lowHit = RemoteImageCache.shared.image(for: url, targetSize: lowResSize) {
            lowResImage = lowHit
        }
        
        // 3. Fetch low-res if not cached (small, fast request)
        if lowResImage == nil {
            await loadImage(url: lowResURL, targetSize: lowResSize) { img in
                lowResImage = img
            }
        }
        
        // 4. Fetch high-res
        await loadImage(url: resolvedURL, targetSize: targetSize) { img in
            image = img
            isLoading = false
        }
    }
    
    private func loadImage(url: String, targetSize: CGSize?, completion: @escaping (UIImage) -> Void) async {
        guard let u = URL(string: url), !url.isEmpty else {
            failed = true
            isLoading = false
            return
        }
        do {
            let (data, response) = try await URLSession.shared.data(from: u)
            guard let http = response as? HTTPURLResponse, http.statusCode < 400,
                  let decoded = UIImage(data: data) else {
                failed = true
                isLoading = false
                return
            }
            RemoteImageCache.shared.store(decoded, for: url, targetSize: targetSize)
            completion(decoded)
        } catch {
            // Cancellation (row scrolled away) is not a failure worth showing.
            if !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                failed = true
                isLoading = false
            }
        }
    }
}

// MARK: - Skeleton shimmer placeholder

private struct SkeletonShimmer: View {
    @EnvironmentObject var theme: Theme
    @State private var phase: CGFloat = 0
    
    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            ZStack {
                Rectangle().fill(theme.borderLight)
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [
                                theme.borderLight,
                                theme.border.opacity(0.5),
                                theme.borderLight
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: width * 1.5)
                    .offset(x: phase * width * 2 - width * 1.5)
                    .mask(Rectangle().fill(theme.borderLight))
            }
        }
        .onAppear {
            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) {
                phase = 1
            }
        }
    }
}

/// 0.5pt hairline divider. SwiftUI's `Divider` renders inconsistently inside
/// padded rows (thick rounded bars on iOS 26), so we draw our own.
struct HairlineDivider: View {
    @EnvironmentObject var theme: Theme
    var leadingInset: CGFloat = 0

    var body: some View {
        Rectangle()
            .fill(theme.borderLight)
            .frame(height: 0.5)
            .padding(.leading, leadingInset)
    }
}

// MARK: - Section header

struct SectionHeader: View {
    @EnvironmentObject var theme: Theme
    let title: String
    var subtitle: String?
    var action: (() -> Void)?
    var actionLabel: String = "查看全部"

    var body: some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 20, weight: .heavy))
                    .foregroundColor(theme.text)
                if let subtitle {
                    Text(subtitle).font(.system(size: 12)).foregroundColor(theme.textMuted)
                }
            }
            Spacer()
            if let action {
                Button(action: action) {
                    HStack(spacing: 3) {
                        Text(actionLabel).font(.system(size: 12, weight: .medium))
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                    }
                    .foregroundColor(theme.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
    }
}

// MARK: - Song row

struct SongRow: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    let song: Song
    var index: Int?
    var showHeart = true
    /// The full list this row belongs to — passed to `play(from:)` so tapping a
    /// row queues the whole list, not just the tapped song.
    var list: (() -> [Song])? = nil

    var body: some View {
        HStack(spacing: 12) {
            if let index {
                Text("\(index + 1)")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(index < 3 ? theme.accent : theme.textMuted)
                    .frame(width: 24)
            }
            RemoteImage(url: song.cover, cornerRadius: 10)
                .frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 4) {
                Text(song.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(store.currentSong?.id == song.id ? theme.accent : theme.text)
                    .lineLimit(1)
                Text("\(song.artist) · \(song.album)")
                    .font(.system(size: 12))
                    .foregroundColor(theme.textMuted)
                    .lineLimit(1)
            }
            Spacer()
            if showHeart {
                Button { store.toggleFavorite(song) } label: {
                    Image(systemName: store.isFavorite(song) ? "heart.fill" : "heart")
                        .font(.system(size: 18))
                        .foregroundColor(store.isFavorite(song) ? theme.danger : theme.textMuted)
                }
                .buttonStyle(.plain)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { store.play(song: song, from: list?()) }
        .contextMenu { SongContextMenu(song: song) }
    }
}

// MARK: - Cover grid card

struct CoverGridCard: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    let title: String
    let subtitle: String
    let cover: String
    let badge: String?
    let songs: [Song]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                RemoteImage(url: cover, cornerRadius: Theme.radiusMD)
                    .aspectRatio(1, contentMode: .fit)
                if let badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Color.black.opacity(0.5))
                        .clipShape(Capsule())
                        .padding(6)
                }
            }
            Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundColor(theme.text).lineLimit(2)
            Text(subtitle).font(.system(size: 11)).foregroundColor(theme.textMuted).lineLimit(1)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            store.openCollection = CollectionRef(
                id: "collection-\(title)", title: title,
                subtitle: subtitle, cover: cover, songs: songs
            )
        }
    }
}

// MARK: - Shared section scaffolding for library panels

struct PanelHeader: View {
    @EnvironmentObject var theme: Theme
    let title: String
    let subtitle: String
    var action: (() -> Void)?
    var actionLabel: String = "刷新"

    var body: some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 20, weight: .heavy))
                    .foregroundColor(theme.text)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundColor(theme.textMuted)
            }
            Spacer()
            if let action {
                Button(action: action) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(theme.accent)
                        .frame(width: 32, height: 32)
                        .background(theme.panel)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(theme.border, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct FilterChipRow<T: Hashable>: View {
    @EnvironmentObject var theme: Theme
    let items: [T]
    let title: (T) -> String
    let selection: T
    let action: (T) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(items, id: \.self) { item in
                    let isSelected = item == selection
                    Button { action(item) } label: {
                        Text(title(item))
                            .font(.system(size: 12.5, weight: isSelected ? .bold : .semibold))
                            .foregroundColor(isSelected ? theme.onAccent : theme.textSecondary)
                            .padding(.horizontal, 15)
                            .padding(.vertical, 9)
                            .background(isSelected ? AnyShapeStyle(theme.accentGradient) : AnyShapeStyle(theme.panel))
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(isSelected ? Color.clear : theme.border, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 4)
        }
    }
}

struct PanelEmptyState: View {
    @EnvironmentObject var theme: Theme
    let icon: String
    let title: String
    var message: String = "下拉刷新，或稍后再试"

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 32))
                .foregroundColor(theme.textMuted.opacity(0.8))
                .frame(width: 68, height: 68)
                .background(theme.panel)
                .clipShape(Circle())
                .overlay(Circle().stroke(theme.border, lineWidth: 0.5))
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(theme.text)
            Text(message)
                .font(.system(size: 12))
                .foregroundColor(theme.textMuted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 56)
    }
}

struct PanelLoadingState: View {
    @EnvironmentObject var theme: Theme
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            ProgressView().tint(theme.accent)
            Text(message)
                .font(.system(size: 12))
                .foregroundColor(theme.textMuted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 72)
    }
}

// MARK: - Top bar

struct MainTopBar: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    @Binding var tab: Int

    var body: some View {
        HStack(spacing: 12) {
            ForEach(["Music", "乐库", "Mine"], id: \.self) { label in
                let idx = ["Music", "乐库", "Mine"].firstIndex(of: label)!
                Button { withAnimation { tab = idx } } label: {
                    VStack(spacing: 4) {
                        Text(label)
                            .font(.system(size: 18, weight: .heavy))
                            .foregroundColor(tab == idx ? theme.text : theme.textMuted)
                        Capsule()
                            .fill(tab == idx ? theme.accent : Color.clear)
                            .frame(width: 18, height: 3)
                    }
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Button { store.showSearch = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: 15))
                    Text("搜索").font(.system(size: 12))
                }
                .foregroundColor(theme.textMuted)
                .frame(width: 92, height: 40)
                .background(theme.panel)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }
}

// MARK: - Floating dock (global bottom)

struct FloatingDock: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore

    var body: some View {
        // RN hides the dock entirely when nothing is playing.
        if store.currentSong != nil {
            VStack(spacing: 0) {
                // 3px progress line along the top of the capsule
                GeometryReader { geo in
                    let ratio = store.duration > 0 ? max(0, min(1, store.currentTime / store.duration)) : 0
                    ZStack(alignment: .leading) {
                        Capsule().fill(.clear).frame(height: 3)
                        Capsule().fill(theme.accent)
                            .frame(width: geo.size.width * ratio, height: 3)
                    }
                }
                .frame(height: 3)
                .padding(.horizontal, 32)

                HStack(spacing: 14) {
                    Button {
                        withAnimation { store.showPlayer = false }
                        // Return to the Music tab.
                        NotificationCenter.default.post(name: .bubbleSwitchTab, object: 0)
                    } label: {
                        Image(systemName: "house.fill").font(.system(size: 20)).foregroundColor(theme.text)
                    }
                    .buttonStyle(.plain)

                    HStack(spacing: 10) {
                        SpinningDisc(cover: store.currentSong?.cover ?? "",
                                     isPlaying: store.isPlaying, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.currentSong?.title ?? "")
                                .font(.system(size: 13.5, weight: .bold)).foregroundColor(theme.text).lineLimit(1)
                            Text(store.currentSong?.artist ?? "")
                                .font(.system(size: 11)).foregroundColor(theme.textMuted).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { store.showPlayer = true }

                    Button {
                        if store.playError != nil { store.retryPlayback() }
                        else { store.togglePlay() }
                    } label: {
                        // 解析/缓冲中显示菊花，给出正在加载的反馈。
                        if store.isBuffering && store.playError == nil {
                            ProgressView().tint(theme.onAccent)
                                .frame(width: 42, height: 42)
                                .background(theme.accentGradient)
                                .clipShape(Circle())
                        } else {
                            Image(systemName: store.playError != nil
                                  ? "arrow.clockwise"
                                  : (store.isPlaying ? "pause.fill" : "play.fill"))
                                .font(.system(size: 17))
                                .foregroundColor(store.playError != nil ? theme.danger : theme.onAccent)
                                .frame(width: 42, height: 42)
                                .background(
                                    ZStack {
                                        theme.accentGradient
                                        if store.playError != nil { theme.danger.opacity(0.2) }
                                    }
                                )
                                .clipShape(Circle())
                        }
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .frame(height: 61)
            }
            .background(theme.panelStrong)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
    }
}

/// A disc that actually spins while playing (16s / revolution, same as RN).
/// Uses TimelineView so rotation is deterministic: freezes in place on pause
/// and resumes from the same angle (the old repeatForever animation stalled
/// after one revolution and never restarted when switching songs).
struct SpinningDisc: View {
    @EnvironmentObject var theme: Theme
    let cover: String
    let isPlaying: Bool
    var size: CGFloat = 44
    @State private var baseAngle: Double = 0
    @State private var lastStart = Date()

    private static let secondsPerRevolution: Double = 16

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !isPlaying)) { context in
            Group {
                if !cover.isEmpty {
                    RemoteImage(url: cover, cornerRadius: size / 2)
                } else {
                    Circle().fill(theme.panel)
                        .overlay(Image(systemName: "music.note").foregroundColor(theme.textMuted))
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().stroke(theme.border, lineWidth: 1))
            .rotationEffect(.degrees(currentAngle(at: context.date)))
        }
        .onChange(of: isPlaying) { playing in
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

extension Notification.Name {
    static let bubbleSwitchTab = Notification.Name("bubbleSwitchTab")
    static let bubbleOpenFavorites = Notification.Name("bubbleOpenFavorites")
    static let bubbleUserLoggedIn = Notification.Name("bubbleUserLoggedIn")
}
