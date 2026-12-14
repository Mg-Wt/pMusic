import SwiftUI
import UIKit

/// A generic song-list screen used by 我的收藏 / 最近播放 / 歌手 / 专辑 views.
/// Keeps a single implementation so empty states, headers and "播放全部"
/// behave identically everywhere (mirrors the RN list screens).
struct SongListScreen: View {
    @EnvironmentObject var theme: Theme
    enum Kind: Equatable {
        case favorites
        case history
        case singer(String)
        case album(String)

        var title: String {
            switch self {
            case .favorites: return "我的收藏"
            case .history: return "最近播放"
            case .singer(let name): return name
            case .album(let name): return name
            }
        }

        var emptyText: String {
            switch self {
            case .favorites: return "还没有收藏，去听听歌吧"
            case .history: return "还没有播放记录"
            default: return "暂无相关歌曲"
            }
        }
    }

    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let kind: Kind
    @State private var songs: [Song] = []

    var body: some View {
        NavigationView {
            Group {
                if songs.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: kind == .favorites ? "heart" : "clock")
                            .font(.system(size: 40)).foregroundColor(theme.textMuted)
                        Text(kind.emptyText).font(.system(size: 14)).foregroundColor(theme.textMuted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            HStack {
                                Text("共 \(songs.count) 首").font(.system(size: 12)).foregroundColor(theme.textMuted)
                                Spacer()
                                Button {
                                    store.playAll(songs)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "play.fill").font(.system(size: 10))
                                        Text("播放全部").font(.system(size: 12, weight: .semibold))
                                    }
                                    .foregroundColor(theme.onAccent)
                                    .padding(.horizontal, 14).padding(.vertical, 7)
                                    .background(theme.accent).clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            .listRowBackground(Color.clear)
                        }

                        ForEach(Array(songs.enumerated()), id: \.element.id) { idx, song in
                            SongRow(song: song, index: idx)
                                .listRowBackground(Color.clear)
                                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                                .contextMenu {
                                    SongContextMenu(song: song)
                                }
                        }
                    }
                    .listStyle(.plain)
                    .background(Color.clear)
                }
            }
            .background(theme.page)
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .onAppear { reload() }
        }
    }

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left").foregroundColor(theme.text)
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            if kind == .history, !songs.isEmpty {
                Button("清空") { store.clearRecent(); songs = [] }
                    .font(.system(size: 13)).foregroundColor(theme.accent)
            }
        }
    }

    private func reload() {
        switch kind {
        case .favorites: songs = store.favoriteSongs
        case .history: songs = store.recentSongs
        case .singer(let name):
            songs = store.recentSongs.filter { $0.artist.contains(name) }
        case .album(let name):
            songs = store.recentSongs.filter { $0.album == name }
        }
    }
}

/// Long-press menu shared by every song row (mirrors RN's SongActionSheet).
struct SongContextMenu: View {
    @EnvironmentObject var store: AppStore
    let song: Song

    var body: some View {
        Button {
            store.playNext(song)
        } label: { Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward") }

        Button {
            store.addToQueue(song)
        } label: { Label("加入播放队列", systemImage: "text.badge.plus") }

        Button {
            store.toggleFavorite(song)
        } label: {
            Label(store.isFavorite(song) ? "取消收藏" : "收藏",
                  systemImage: store.isFavorite(song) ? "heart.slash" : "heart")
        }

        Button {
            store.requestAddToPlaylist(song)
        } label: { Label("添加到歌单", systemImage: "folder.badge.plus") }

        HairlineDivider()

        Button {
            store.singerFilter = SongRef(id: song.artist)
        } label: { Label("查看歌手", systemImage: "person") }

        if !song.album.isEmpty {
            Button {
                store.albumFilter = SongRef(id: song.album)
            } label: { Label("查看专辑", systemImage: "square.stack") }
        }
    }
}

// MARK: - Add to playlist picker

/// Lists the account's writable cloud playlists so a song can be added to one.
/// Follows the `QualitySheet` presentation pattern (NavigationView + List + 完成).
struct PlaylistPickerSheet: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let song: Song
    @State private var pendingDirid: String = ""

    /// Only user-created playlists have a positive dirid (writable). Collected
    /// playlists carry dirid 0 and cannot accept songs.
    private var writablePlaylists: [QQMusicSource.UserPlaylist] {
        store.cloudPlaylists.filter { $0.dirid > 0 }
    }

    var body: some View {
        NavigationView {
            Group {
                if !store.isLoggedIn {
                    VStack(spacing: 12) {
                        Image(systemName: "person.badge.plus").font(.system(size: 40))
                            .foregroundColor(theme.textMuted)
                        Text("请先登录后再添加到歌单").font(.system(size: 14))
                            .foregroundColor(theme.textMuted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if writablePlaylists.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "folder").font(.system(size: 40))
                            .foregroundColor(theme.textMuted)
                        Text("还没有可添加的歌单").font(.system(size: 14))
                            .foregroundColor(theme.textMuted)
                        Text("登录后在「我的」页刷新歌单").font(.system(size: 12))
                            .foregroundColor(theme.textMuted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            Text("把「\(song.title)」添加到：")
                                .font(.system(size: 13)).foregroundColor(theme.textMuted)
                        }
                        Section {
                            ForEach(writablePlaylists) { pl in
                                Button {
                                    Task {
                                        pendingDirid = String(pl.dirid)
                                        await store.addToPlaylist(pl, song: song)
                                        pendingDirid = ""
                                        dismiss()
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        RemoteImage(url: pl.cover, cornerRadius: 8)
                                            .frame(width: 44, height: 44)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(pl.title).font(.system(size: 14, weight: .semibold))
                                                .foregroundColor(theme.text).lineLimit(1)
                                            if !pl.subtitle.isEmpty {
                                                Text(pl.subtitle).font(.system(size: 11))
                                                    .foregroundColor(theme.textMuted).lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                        if pendingDirid == String(pl.dirid) {
                                            ProgressView().tint(theme.accent)
                                        } else {
                                            Image(systemName: "plus.circle")
                                                .foregroundColor(theme.accent)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .background(theme.page)
            .navigationTitle("添加到歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.foregroundColor(theme.accent)
                }
            }
        }
        // 关闭时清掉 store 状态，保证同一首歌可以再次打开选择器。
        .onDisappear { store.playlistPickerSong = nil }
    }
}
