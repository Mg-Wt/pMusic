import SwiftUI

struct DiscoverScreen: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    @State private var innerTab = 0
    @State private var rise: [Song] = []
    @State private var newSongs: [Song] = []
    @State private var playlists: [Playlist] = []

    private let tabs = ["推荐", "排行榜", "歌单", "专辑", "歌手"]
    private let chartIDs = [26, 27, 4, 28, 52, 36]
    private let chartNames = ["飙升榜", "新歌榜", "流行榜", "网络榜", "欧美榜", "K歌榜"]

    var body: some View {
        VStack(spacing: 0) {
            // Inner tabs
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(tabs.indices, id: \.self) { i in
                        Button { withAnimation { innerTab = i } } label: {
                            Text(tabs[i])
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(innerTab == i ? theme.text : theme.textMuted)
                                .padding(.horizontal, 15).padding(.vertical, 8)
                                .background(innerTab == i ? theme.panelStrong : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
                                        .stroke(innerTab == i ? theme.border : Color.clear, lineWidth: 0.5)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
            }
            .padding(.vertical, 8)

            ScrollView {
                switch innerTab {
                case 1: RankPanel(chartIDs: chartIDs, names: chartNames)
                case 2: PlaylistPanel()
                case 3: AlbumPanel()
                case 4: SingerPanel()
                default: recommendContent
                }
            }
        }
        .task {
            #if DEBUG
            if let idx = ProcessInfo.processInfo.arguments.firstIndex(of: "-innerTab"),
               idx + 1 < ProcessInfo.processInfo.arguments.count,
               let t = Int(ProcessInfo.processInfo.arguments[idx + 1]) {
                innerTab = t
            }
            #endif
            await load()
        }
    }

    private var recommendContent: some View {
        VStack(spacing: 26) {
            // Editor pick banner
            ZStack(alignment: .bottomLeading) {
                ZStack {
                    if let first = newSongs.first {
                        RemoteImage(url: first.cover, cornerRadius: 20,
                                    targetPoints: UIScreen.main.bounds.width - 36)
                    } else {
                        LinearGradient(colors: [Color(hex: "#203026"), Color(hex: "#141A16")],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    LinearGradient(colors: [.clear, .black.opacity(0.82)],
                                   startPoint: .center, endPoint: .bottom)
                }
                .frame(height: min(210, max(150, UIScreen.main.bounds.width * 0.44)))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

                VStack(alignment: .leading, spacing: 6) {
                    Text("EDITOR PICK · 本周新碟")
                        .font(.system(size: 10, weight: .bold)).foregroundColor(.white.opacity(0.75)).kerning(1)
                    Text("本周封面故事").font(.system(size: 22, weight: .heavy)).foregroundColor(.white)
                    Text("夏日尾声：\n十首温柔告别曲")
                        .font(.system(size: 13)).foregroundColor(.white.opacity(0.85))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.white.opacity(0.22)).clipShape(Capsule())
                }
                .padding(18)
            }
            .frame(height: min(210, max(150, UIScreen.main.bounds.width * 0.44)))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 18)
            .onTapGesture { if !newSongs.isEmpty { store.playAll(newSongs) } }

            // 飙升榜
            VStack(spacing: 12) {
                SectionHeader(title: "飙升榜", action: { innerTab = 1 }, actionLabel: "完整榜单")
                GlassCard(radius: Theme.radiusMD, padding: 8) {
                    if rise.isEmpty {
                        Text("榜单暂时没加载出来").font(.system(size: 13)).foregroundColor(theme.textMuted)
                            .frame(maxWidth: .infinity).padding(.vertical, 24)
                    } else {
                        ForEach(Array(rise.prefix(4).enumerated()), id: \.element.id) { idx, song in
                            HStack(spacing: 12) {
                                Text("\(idx + 1)").font(.system(size: 17, weight: .heavy))
                                    .foregroundColor(idx < 3 ? theme.accent : theme.textMuted).frame(width: 22)
                                RemoteImage(url: song.cover, cornerRadius: 11).frame(width: 42, height: 42)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(song.title).font(.system(size: 13, weight: .semibold)).foregroundColor(theme.text).lineLimit(1)
                                    Text(song.artist).font(.system(size: 11)).foregroundColor(theme.textMuted).lineLimit(1)
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { store.play(song: song, from: rise) }
                        }
                    }
                }
                .padding(.horizontal, 18)
            }

            // 新歌速递
            VStack(spacing: 12) {
                SectionHeader(title: "新歌速递", action: nil)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(Array(newSongs.prefix(12))) { song in
                            VStack(spacing: 7) {
                                RemoteImage(url: song.cover, cornerRadius: 18, targetPoints: 122)
                                    .frame(width: 122, height: 122)
                                    .shadow(color: .black.opacity(0.35), radius: 11, y: 8)
                                Text(song.title).font(.system(size: 12.5, weight: .semibold)).foregroundColor(theme.text).lineLimit(1)
                                Text(song.artist).font(.system(size: 11)).foregroundColor(theme.textMuted).lineLimit(1)
                            }
                            .frame(width: 122)
                            .onTapGesture { store.play(song: song, from: newSongs) }
                        }
                    }
                    .padding(.horizontal, 18)
                }
            }

            // 推荐歌单
            VStack(spacing: 12) {
                SectionHeader(title: "推荐歌单", action: nil)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 16) {
                    ForEach(playlists.prefix(6)) { pl in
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
                            CoverGridCard(title: pl.title, subtitle: pl.subtitle,
                                          cover: pl.cover, badge: pl.playCount, songs: [])
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
            }
        }
        .padding(.bottom, 104)
    }

    private func load() async {
        async let r = safeChart(26)
        async let n = safeChart(27)
        async let pls = try? store.qq.recommendPlaylists(limit: 30)
        let (rSongs, nSongs, plList) = await (r, n, pls)
        rise = rSongs
        newSongs = nSongs
        playlists = plList ?? []
    }

    private func safeChart(_ id: Int) async -> [Song] {
        (try? await store.qq.chart(topID: id, page: 1)) ?? []
    }

}
