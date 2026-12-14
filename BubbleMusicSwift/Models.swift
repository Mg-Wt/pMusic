import Foundation
import UIKit

// MARK: - Cover URL upgrading

/// QQ's `y.gtimg.cn` CDN encodes the requested resolution in the path
/// (`T002R500x500...`). Only a handful of sizes actually exist — asking for any
/// other size (e.g. 600 or 1000) returns 404. A 500px cover is fine for list
/// thumbnails but visibly blurry when scaled up to the player disc or a banner,
/// so large displays ask for a bigger size through here.
enum CoverURL {
    /// Verified against the live CDN — 600 / 1000 are NOT valid and 404.
    private static let qqKnownSizes = [150, 300, 500, 800, 1200, 1500]

    /// Rewrite a cover URL so its resolution is at least `targetPoints` worth of
    /// pixels on this device. Only the size token is replaced, which preserves
    /// the `M000..._N` suffix that QQ appends to some album art (rebuilding the
    /// URL from a bare albumMid drops that suffix and 404s).
    ///
    /// Non-QQ URLs are left alone unless they expose `w`/`h` query parameters,
    /// which are bumped to the requested pixel size.
    static func upgraded(_ raw: String, targetPoints: CGFloat) -> String {
        guard !raw.isEmpty else { return raw }
        var url = raw
        if url.hasPrefix("http://") { url = "https://" + String(url.dropFirst(7)) }

        let px = Int((targetPoints * UIScreen.main.scale).rounded(.up))

        if url.range(of: "T002R\\d+x\\d+", options: .regularExpression) != nil {
            let size = qqKnownSizes.first { $0 >= px } ?? qqKnownSizes[qqKnownSizes.count - 1]
            return url.replacingOccurrences(
                of: "T002R\\d+x\\d+",
                with: "T002R\(size)x\(size)",
                options: .regularExpression
            )
        }

        // Query-sized CDNs (e.g. Unsplash): scale w/h if they are present.
        guard var components = URLComponents(string: url),
              let items = components.queryItems, !items.isEmpty else { return url }
        var changed = false
        components.queryItems = items.map { item in
            if ["w", "width", "h", "height"].contains(item.name) {
                changed = true
                return URLQueryItem(name: item.name, value: String(px))
            }
            return item
        }
        return changed ? (components.string ?? url) : url
    }
}

// MARK: - Song

/// Normalized song model. Mirrors the lx-music `MusicInfo` idea: one canonical
/// object regardless of which platform the song came from.
struct Song: Identifiable, Codable, Hashable, Equatable {
    let id: String
    var source: String          // "tx" (QQ), "wy", "kw", "kg", "mg", "local"
    var songmid: String
    var songid: String
    var title: String
    var artist: String
    var album: String
    var cover: String
    var coverHD: String
    var interval: Int           // seconds
    var quality: String?

    var identifier: String { "\(source)_\(songmid.isEmpty ? songid : songmid)" }

    var durationText: String {
        guard interval > 0 else { return "0:00" }
        let m = interval / 60
        let s = interval % 60
        return String(format: "%d:%02d", m, s)
    }

    /// Turn a QQ path-size template into the requested size.
    func coverURL(size: Int = 500) -> URL? {
        let base = coverHD.isEmpty ? cover : coverHD
        guard !base.isEmpty else { return nil }
        return URL(string: CoverURL.upgraded(base, targetPoints: CGFloat(size)))
    }
}

// MARK: - Navigation helpers

/// Identifiable string wrapper so `.sheet(item:)` can present name-based screens.
struct SongRef: Identifiable, Equatable {
    let id: String
}

/// A named collection (playlist/album/daily picks) shown in a detail screen.
struct CollectionRef: Identifiable, Equatable {
    let id: String
    var title: String
    var subtitle: String
    var cover: String
    var songs: [Song]

    static func == (lhs: CollectionRef, rhs: CollectionRef) -> Bool { lhs.id == rhs.id }
}

// MARK: - Collections

struct Chart: Identifiable, Codable, Hashable {
    let id: Int
    var title: String
    var subtitle: String
    var cover: String
}

struct Playlist: Identifiable, Codable, Hashable {
    let id: String
    var title: String
    var subtitle: String
    var cover: String
    var playCount: String
    var songs: [Song] = []
}

struct Album: Identifiable, Codable, Hashable {
    let id: String        // albumMid
    var title: String
    var artist: String
    var cover: String
    /// 发行时间（unix 秒）；数字专辑榜里 0 表示未提供。
    var releaseTime: TimeInterval = 0
    /// 已售张数。
    var sales: Int = 0
    /// 售价，单位分（3000 = ¥30）。
    var price: Int = 0
}

struct Singer: Identifiable, Codable, Hashable {
    let id: String        // singerMid
    var name: String
    var cover: String
    var songNum: Int = 0
}

// MARK: - Lyrics

struct LyricLine: Identifiable, Hashable {
    let id = UUID()
    var time: TimeInterval
    var text: String
    var translation: String?
}

// MARK: - Playback

enum PlayMode: String, Codable, CaseIterable {
    case sequence = "顺序播放"
    case listLoop = "列表循环"
    case singleLoop = "单曲循环"
    case shuffle = "随机播放"

    var icon: String {
        switch self {
        case .sequence: return "arrow.right.circle"
        case .listLoop: return "repeat"
        case .singleLoop: return "repeat.1"
        case .shuffle: return "shuffle"
        }
    }
}

enum Quality: String, Codable, CaseIterable {
    case standard = "128k"
    case high = "320k"
    case lossless = "flac"
    case hiRes = "flac24bit"

    var label: String {
        switch self {
        case .standard: return "标准"
        case .high: return "高品质"
        case .lossless: return "无损"
        case .hiRes: return "Hi-Res"
        }
    }
    var detail: String {
        switch self {
        case .standard: return "128kbps · 流畅省流"
        case .high: return "320kbps · 音质更好"
        case .lossless: return "无损 FLAC · 极致音质"
        case .hiRes: return "24bit FLAC · 母带级音质"
        }
    }
}

// MARK: - API source abstraction

/// Mirrors lx-music's pluggable source registry. Each provider implements the
/// same capabilities; providers that cannot implement an operation simply
/// return an empty result instead of failing the whole request.
protocol MusicSource {
    var id: String { get }
    var name: String { get }
    var alias: String { get }
    var supportedQualities: [Quality] { get }

    func search(keyword: String, page: Int) async throws -> [Song]
    func chart(topID: Int, page: Int) async throws -> [Song]
    func playableURL(for song: Song, quality: Quality) async throws -> String?
    func lyrics(for song: Song) async throws -> [LyricLine]
}

extension MusicSource {
    var supportedQualities: [Quality] { [.standard, .high, .lossless] }
    func chart(topID: Int, page: Int) async throws -> [Song] { [] }
    func lyrics(for song: Song) async throws -> [LyricLine] { [] }
}
