import SwiftUI

// MARK: - Rank panel

struct RankPanel: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    let chartIDs: [Int]
    let names: [String]
    @State private var selected = 0
    @State private var songs: [Song] = []
    @State private var loading = true
    @State private var previews: [Int: [String]] = [:]

    /// Rows actually shown, and the queue handed to the player on tap.
    private var visibleSongs: [Song] { Array(songs.prefix(30)) }

    var body: some View {
        VStack(spacing: 14) {
            rankCards

            if loading && songs.isEmpty {
                PanelLoadingState(message: "正在获取 \(names[selected])")
            } else if songs.isEmpty {
                PanelEmptyState(icon: "chart.bar", title: "榜单还没加载出来")
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(Array(visibleSongs.enumerated()), id: \.element.id) { idx, song in
                            RankedSongRow(rank: idx + 1, song: song, list: visibleSongs)
                        }
                        Text("— 已加载全部 \(visibleSongs.count) 首 —")
                            .font(.system(size: 11)).foregroundColor(theme.textMuted)
                            .padding(.top, 4)
                    }
                    .padding(8)
                    .background(theme.panel)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous).stroke(theme.border, lineWidth: 0.5))
                    .padding(.horizontal, 18)
                    .padding(.bottom, 104)
                }
                .refreshable { await load(selected) }
            }
        }
        .padding(.top, 4)
        .task {
            await load(0)
            await loadPreviews()
        }
    }

    private func load(_ i: Int) async {
        guard chartIDs.indices.contains(i) else { return }
        songs = (try? await store.qq.chart(topID: chartIDs[i], page: 1)) ?? []
        loading = false
    }

    private var rankCards: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(chartIDs.indices, id: \.self) { index in
                    let isActive = selected == index
                    Button {
                        selected = index
                        Task { await load(index) }
                    } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            RankPreviewCard(covers: previews[index] ?? [])
                                .overlay(alignment: .topLeading) {
                                    Text("NO.\(index + 1)")
                                        .font(.system(size: 10, weight: .heavy))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 7).padding(.vertical, 4)
                                        .background(.black.opacity(0.48))
                                        .clipShape(Capsule())
                                        .padding(6)
                                }
                            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
                                .stroke(isActive ? theme.accent.opacity(0.8) : theme.border, lineWidth: isActive ? 1 : 0.5))

                            Text(names[index])
                                .font(.system(size: 12, weight: isActive ? .bold : .semibold))
                                .foregroundColor(isActive ? theme.accent : theme.text)
                                .lineLimit(1)
                        }
                        .frame(width: 108)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 4)
        }
    }

    private func loadPreviews() async {
        await withTaskGroup(of: (Int, [String])?.self) { group in
            for index in chartIDs.indices {
                let id = chartIDs[index]
                group.addTask { [weak store] in
                    let topThree = ((try? await store?.qq.chart(topID: id, page: 1)) ?? [])
                        .prefix(3)
                        .map(\.cover)
                        .filter { !$0.isEmpty }
                    return topThree.isEmpty ? nil : (index, topThree)
                }
            }
            for await result in group {
                if let (index, covers) = result {
                    previews[index] = covers
                }
            }
        }
    }
}

private struct RankPreviewCard: View {
    @EnvironmentObject var theme: Theme
    let covers: [String]

    var body: some View {
        HStack(spacing: 8) {
            PreviewCover(url: covers.first ?? "", width: 50, height: 82, radius: Theme.radiusSM)
            VStack(spacing: 8) {
                PreviewCover(url: covers.indices.contains(1) ? covers[1] : "", width: 24, height: 34, radius: 8)
                PreviewCover(url: covers.indices.contains(2) ? covers[2] : "", width: 24, height: 34, radius: 8)
            }
        }
        .padding(8)
        .frame(width: 106, height: 98)
        .background(theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
            .stroke(theme.border, lineWidth: 0.5))
    }
}

private struct PreviewCover: View {
    let url: String
    let width: CGFloat
    let height: CGFloat
    let radius: CGFloat

    var body: some View {
        RemoteImage(url: url)
            .frame(width: width, height: height)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

private struct RankedSongRow: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    let rank: Int
    let song: Song
    /// The whole chart, so tapping one row queues the entire ranking instead of
    /// a single-song queue.
    let list: [Song]

    var body: some View {
        Button {
            store.play(song: song, from: list)
        } label: {
            HStack(spacing: 12) {
                Text("\(rank)")
                    .font(.system(size: rank <= 3 ? 19 : 15, weight: .heavy))
                    .foregroundColor(rank <= 3 ? rankColor : theme.textMuted)
                    .frame(width: 28)
                RemoteImage(url: song.cover, cornerRadius: Theme.radiusSM)
                    .frame(width: 50, height: 50)
                VStack(alignment: .leading, spacing: 4) {
                    Text(song.title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundColor(store.currentSong?.id == song.id ? theme.accent : theme.text)
                        .lineLimit(1)
                    Text("\(song.artist) · \(song.album)")
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.textMuted)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 22))
                    .foregroundColor(theme.accent.opacity(store.currentSong?.id == song.id ? 1 : 0.45))
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var rankColor: Color {
        rank == 1 ? Color(hex: "#F5C518") : rank == 2 ? Color(hex: "#C7CDD4") : Color(hex: "#D08B5B")
    }
}

// MARK: - Playlist panel（真实分类歌单）

struct PlaylistPanel: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var theme: Theme
    @State private var category = "10000000"
    @State private var items: [Playlist] = []
    @State private var loading = true

    /// 分类 ID 来自 RN PlaylistPanel 的 CATEGORY_GROUPS（实测有效的 QQ 分类号）
    private let categories: [(String, String)] = [
        ("全部", "10000000"), ("粤语", "166"), ("英语", "167"),
        ("流行", "6"), ("民谣", "28"), ("摇滚", "11"),
        ("电子", "24"), ("嘻哈", "153"), ("轻音乐", "15"),
        ("古风", "194"), ("中国风", "145"), ("ACG", "39")
    ]

    var body: some View {
        VStack(spacing: 14) {
            FilterChipRow(
                items: categories.map(\.1),
                title: { name in categories.first { $0.1 == name }?.0 ?? name },
                selection: category
            ) { value in
                category = value
                Task { await load() }
            }

            if loading && items.isEmpty {
                PanelLoadingState(message: "正在整理歌单")
            } else if items.isEmpty {
                PanelEmptyState(icon: "music.note.list", title: "歌单加载失败")
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 20) {
                        ForEach(items) { pl in
                            Button {
                                Task {
                                    let songs = await store.qq.playlistDetail(dissid: pl.id, fallbackTitle: pl.title)
                                    store.openCollection = CollectionRef(
                                        id: "pl-\(pl.id)", title: pl.title,
                                        subtitle: "播放量 \(pl.playCount)",
                                        cover: pl.cover, songs: songs
                                    )
                                }
                            } label: {
                                CoverGridCard(title: pl.title, subtitle: "播放量 \(pl.playCount)",
                                              cover: pl.cover, badge: pl.playCount, songs: [])
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 104)
                }
                .refreshable { await load() }
            }
        }
        .padding(.top, 4)
        .task { await load() }
    }

    private func load() async {
        loading = true
        items = (try? await store.qq.recommendPlaylists(categoryId: category, limit: 30)) ?? []
        loading = false
    }
}

// MARK: - Album panel（真实专辑畅销榜）

struct AlbumPanel: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var theme: Theme
    @State private var period = 1      // 默认周榜
    @State private var albums: [Album] = []
    @State private var loading = true
    private let periods: [(String, String)] = [("日", "day"), ("周", "week"), ("年", "year"), ("总", "all")]

    var body: some View {
        // No ScrollView here: DiscoverScreen already wraps the panel in one, and
        // nesting vertical scroll views makes the inner content size itself
        // against an unbounded height — which clips rows and throws off tap
        // hit-testing (taps opened the wrong album).
        VStack(spacing: 14) {
            FilterChipRow(
                items: periods.map(\.1),
                title: { value in periods.first { $0.1 == value }?.0 ?? value },
                selection: periods[period].1
            ) { value in
                period = periods.firstIndex { $0.1 == value } ?? period
                Task { await load() }
            }
            if loading && albums.isEmpty {
                PanelLoadingState(message: "正在获取专辑榜")
            } else if let first = albums.first {
                heroCard(first)

                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("畅销专辑榜").font(.system(size: 18, weight: .heavy))
                            .foregroundColor(theme.text)
                        Spacer()
                        Text("共 \(albums.count) 张")
                            .font(.system(size: 11)).foregroundColor(theme.textMuted)
                    }

                    VStack(spacing: 0) {
                        ForEach(Array(albums.enumerated()), id: \.element.id) { idx, album in
                            Button {
                                openAlbum(album)
                            } label: {
                                albumRow(rank: idx + 1, album: album)
                            }
                            .buttonStyle(.plain)
                            if idx < albums.count - 1 {
                                Divider().overlay(theme.border)
                                    .padding(.leading, 10)
                            }
                        }
                    }
                    .background(theme.panel)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous)
                            .stroke(theme.border, lineWidth: 0.5)
                    )
                }
                .padding(.horizontal, 18)
            } else {
                PanelEmptyState(icon: "square.stack", title: "专辑榜还没加载出来")
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 104)
        .task { await load() }
    }

    /// NO.1 头图：封面 + 名称 + 歌手 + 发行/销量。
    @ViewBuilder
    private func heroCard(_ album: Album) -> some View {
        Button {
            openAlbum(album)
        } label: {
            ZStack(alignment: .bottomLeading) {
                RemoteImage(url: album.cover, cornerRadius: Theme.radiusLG,
                            targetPoints: UIScreen.main.bounds.width - 36)
                    .frame(height: 150)
                LinearGradient(colors: [.clear, .black.opacity(0.88)],
                               startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 6) {
                    Text("NO.1 · 最热专辑")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white.opacity(0.8))
                    Text(album.title)
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundColor(.white).lineLimit(2)
                    Text(album.artist)
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.85)).lineLimit(1)
                    Text(metaLine(for: album))
                        .font(.system(size: 10.5))
                        .foregroundColor(.white.opacity(0.7)).lineLimit(1)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 150)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusLG, style: .continuous))
        }
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.16), radius: 12, y: 7)
        .padding(.horizontal, 18)
    }

    private func albumRow(rank: Int, album: Album) -> some View {
        HStack(spacing: 12) {
            Text("\(rank)")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(rank <= 3 ? theme.accent : theme.textMuted)
                .frame(width: 24, alignment: .center)

            RemoteImage(url: album.cover, cornerRadius: Theme.radiusSM)
                .frame(width: 56, height: 56)

            VStack(alignment: .leading, spacing: 3) {
                Text(album.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(theme.text).lineLimit(2)
                Text(album.artist)
                    .font(.system(size: 11.5))
                    .foregroundColor(theme.textMuted).lineLimit(1)
                Text(metaLine(for: album))
                    .font(.system(size: 10.5))
                    .foregroundColor(theme.textMuted).lineLimit(1)
            }

            Spacer(minLength: 6)

            if album.price > 0 {
                Text(priceText(album.price))
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(theme.accentGold)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(theme.accentGold.opacity(0.14))
                    .clipShape(Capsule())
            }
        }
        // The whole row is the tap target; without this the transparent gaps
        // between the cover and the labels fall through to the row beneath.
        .contentShape(Rectangle())
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
    }

    /// "发行 2026-02-05 · 已售 4162" — only includes the parts the API returned.
    private func metaLine(for album: Album) -> String {
        var parts: [String] = []
        if album.releaseTime > 0 {
            let date = Date(timeIntervalSince1970: album.releaseTime)
            parts.append("发行 " + Self.dateFormatter.string(from: date))
        }
        if album.sales > 0 {
            parts.append("已售 \(album.sales)")
        }
        if parts.isEmpty { return "暂无更多信息" }
        return parts.joined(separator: " · ")
    }

    /// 3000 分 → ¥30，1900 分 → ¥19.00
    private func priceText(_ cents: Int) -> String {
        cents % 100 == 0 ? "¥\(cents / 100)" : String(format: "¥%.2f", Double(cents) / 100)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private func openAlbum(_ album: Album) {
        Task {
            let songs = await store.qq.albumDetail(albumMid: album.id)
            store.openCollection = CollectionRef(
                id: "album-\(album.id)", title: album.title,
                subtitle: album.artist, cover: album.cover, songs: songs
            )
        }
    }

    private func load() async {
        loading = true
        albums = (try? await store.qq.albumBestSellerRank(rankType: periods[period].1,
                                                          limit: 50)) ?? []
        loading = false
    }
}

// MARK: - Singer panel（真实歌手列表）

struct SingerPanel: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var theme: Theme
    @State private var area = -100
    @State private var singers: [Singer] = []
    @State private var loading = true
    /// QQ 地区码：-100 热门 / 3 华语 / 16 韩国 / 8 日本 / 5 欧美
    private let areas: [(String, Int)] = [("热门", -100), ("华语", 3), ("韩国", 16), ("日本", 8), ("欧美", 5)]

    var body: some View {
        // Same reason as AlbumPanel: DiscoverScreen already provides the
        // scrolling view, and nesting another one breaks hit-testing.
        VStack(spacing: 14) {
            FilterChipRow(
                items: areas.map(\.1),
                title: { code in areas.first { $0.1 == code }?.0 ?? "\(code)" },
                selection: area
            ) { code in
                area = code
                Task { await load() }
            }

            if loading && singers.isEmpty {
                PanelLoadingState(message: "正在获取歌手列表")
            } else if singers.isEmpty {
                PanelEmptyState(icon: "music.mic", title: "歌手还没加载出来")
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 20) {
                    ForEach(singers.prefix(30)) { s in
                        Button {
                            openSinger(s)
                        } label: {
                            VStack(spacing: 8) {
                                RemoteImage(url: s.cover, cornerRadius: Theme.radiusMD)
                                    .aspectRatio(1, contentMode: .fit)
                                Text(s.name).font(.system(size: 14, weight: .semibold)).foregroundColor(theme.text).lineLimit(1)
                                if s.songNum > 0 {
                                    Text("\(s.songNum) 首")
                                        .font(.system(size: 11))
                                        .foregroundColor(theme.textMuted)
                                        .padding(.horizontal, 8).padding(.vertical, 4)
                                        .background(theme.panel)
                                        .clipShape(Capsule())
                                        .overlay(Capsule().stroke(theme.borderLight, lineWidth: 0.5))
                                }
                            }
                            .padding(8)
                            .background(theme.panel)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous).stroke(theme.border, lineWidth: 0.5))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 104)
        .task { await load() }
    }

    /// 歌手热门歌曲：QQ 歌手歌曲接口需签名，这里用搜索接口（游客可用）取该歌手的歌。
    private func openSinger(_ singer: Singer) {
        Task {
            let songs = ((try? await store.qq.search(keyword: singer.name, page: 1)) ?? [])
                .filter { $0.artist.contains(singer.name) }
            store.openCollection = CollectionRef(
                id: "singer-\(singer.id)", title: singer.name,
                subtitle: "热门歌曲", cover: singer.cover, songs: songs
            )
        }
    }

    private func load() async {
        loading = true
        singers = (try? await store.qq.singerList(area: area)) ?? []
        loading = false
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
