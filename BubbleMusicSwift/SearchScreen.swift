import SwiftUI

/// Search screen: history, hot searches, and single-song results.
/// Backed by QQ + Kuwo official search endpoints.
struct SearchScreen: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @FocusState private var fieldFocused: Bool

    /// 搜索结果分类。QQ 搜索接口只返回歌曲，因此按歌曲元数据聚合出
    /// 歌手 / 专辑视图，让用户可以按维度快速定位。
    enum ResultCategory: String, CaseIterable, Identifiable {
        case all = "全部"
        case songs = "歌曲"
        case artists = "歌手"
        case albums = "专辑"
        var id: String { rawValue }
    }

    @State private var query = ""
    @State private var results: [Song] = []
    @State private var searching = false
    @State private var searched = false
    @State private var history: [String] = []
    @State private var searchTask: Task<Void, Never>?
    @State private var category: ResultCategory = .all

    private let hotKeywords = ["周杰伦", "林俊杰", "陈奕迅", "邓紫棋", "五月天", "张学友", "薛之谦", "抖音热歌", "华语流行", "治愈纯音乐"]

    /// 按歌手聚合（去重、按出现次数排序）
    private var artistGroups: [(name: String, songs: [Song])] {
        var map: [String: [Song]] = [:]
        for song in results {
            for name in song.artist.split(separator: "、").map(String.init) {
                map[name, default: []].append(song)
            }
        }
        return map.map { (name: $0.key, songs: $0.value) }
            .sorted { $0.songs.count > $1.songs.count }
    }

    /// 按专辑聚合（去重、按出现次数排序）
    private var albumGroups: [(name: String, songs: [Song])] {
        var map: [String: [Song]] = [:]
        for song in results where !song.album.isEmpty {
            map[song.album, default: []].append(song)
        }
        return map.map { (name: $0.key, songs: $0.value) }
            .sorted { $0.songs.count > $1.songs.count }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                blankView
            } else {
                resultsView
            }
        }
        .background(theme.page.ignoresSafeArea())
        .onAppear {
            loadHistory()
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if let idx = args.firstIndex(of: "-searchQuery"), idx + 1 < args.count {
                query = args[idx + 1]
                performSearch()
            }
            #endif
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(theme.text)
                        .frame(width: 36, height: 36)
                        .background(theme.panel)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(theme.border, lineWidth: 0.5))
                }
                .buttonStyle(.plain)

                Spacer()

                Text("搜索")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(theme.text)

                Spacer()

                Color.clear.frame(width: 36, height: 36)
            }

            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(theme.textMuted)
                    TextField("搜索歌曲、歌手、专辑", text: $query)
                        .foregroundColor(theme.text)
                        .font(.system(size: 15))
                        .autocorrectionDisabled()
                        .focused($fieldFocused)
                        .onSubmit { performSearch() }
                    if !query.isEmpty {
                        Button {
                            query = ""
                            results = []
                            searched = false
                            fieldFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundColor(theme.textMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(theme.panel)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(fieldFocused ? theme.accent.opacity(0.6) : theme.border, lineWidth: 0.5))

                Button {
                    performSearch()
                    fieldFocused = false
                } label: {
                    Text("搜索")
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundColor(theme.onAccent)
                        .frame(width: 62, height: 44)
                        .background(theme.accentGradient)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
                .opacity(query.trimmingCharacters(in: .whitespaces).isEmpty ? 0.4 : 1)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 16)
    }

    var legacyBody: some View {
        VStack(spacing: 0) {
            searchBar

            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                blankView
            } else {
                resultsView
            }
        }
        .background(theme.page.ignoresSafeArea())
        .onAppear {
            loadHistory()
            fieldFocused = true
            // Debug: prefill query from launch args to exercise search.
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if let idx = args.firstIndex(of: "-searchQuery"), idx + 1 < args.count {
                query = args[idx + 1]
                performSearch()
            }
            #endif
        }
    }

    // MARK: - Search bar

    private var searchBar: some View {
        HStack(spacing: 12) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(theme.text)
                    .frame(width: 34, height: 34)
                    .background(theme.panel)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(theme.border, lineWidth: 0.5))
            }
            .buttonStyle(.plain)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(theme.textMuted)
                TextField("搜索歌曲、歌手、专辑", text: $query)
                    .foregroundColor(theme.text)
                    .font(.system(size: 14.5))
                    .autocorrectionDisabled()
                    .focused($fieldFocused)
                    .onSubmit { performSearch() }
                if !query.isEmpty {
                    Button {
                        query = ""
                        results = []
                        searched = false
                        fieldFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundColor(theme.textMuted)
                    }
                    .buttonStyle(.plain)
                } else {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 22))
                        .foregroundColor(theme.accent)
                        .onTapGesture { performSearch(); fieldFocused = false }
                }
            }
            .padding(.leading, 13).padding(.trailing, 5)
            .frame(height: 42)
            .background(theme.panel)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 14)
    }

    // MARK: - Blank state (history + hot)

    private var blankView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if !history.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 6) {
                            Text("搜索历史")
                                .font(.system(size: 17, weight: .heavy))
                                .foregroundColor(theme.text)
                            Spacer()
                            Button {
                                withAnimation { history = [] }
                                saveHistory()
                            } label: {
                                Text("清空")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(theme.textMuted)
                            }
                            .buttonStyle(.plain)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 10)], spacing: 10) {
                            ForEach(history, id: \.self) { word in
                                HStack(spacing: 4) {
                                    Button {
                                        query = word
                                        performSearch()
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: "clock")
                                                .font(.system(size: 11))
                                                .foregroundColor(theme.textMuted)
                                            Text(word)
                                                .font(.system(size: 13, weight: .medium))
                                                .foregroundColor(theme.textSecondary)
                                                .lineLimit(1)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.leading, 10).padding(.trailing, 2)
                                        .padding(.vertical, 8)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("搜索历史：\(word)")

                                    Button {
                                        removeHistory(word)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundColor(theme.textMuted)
                                            .frame(width: 20, height: 20)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("删除历史：\(word)")
                                    .padding(.trailing, 8)
                                }
                                .background(theme.panel)
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(theme.borderLight, lineWidth: 0.5))
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 7) {
                        Text("热搜榜")
                            .font(.system(size: 17, weight: .heavy))
                            .foregroundColor(theme.text)
                        Image(systemName: "flame.fill")
                            .font(.system(size: 12))
                            .foregroundColor(theme.danger)
                    }
                    LazyVGrid(columns: [
                        GridItem(.flexible(), spacing: 10),
                        GridItem(.flexible(), spacing: 10),
                    ], spacing: 10) {
                        ForEach(Array(hotKeywords.enumerated()), id: \.element) { idx, word in
                            Button {
                                query = word
                                performSearch()
                            } label: {
                                HStack(spacing: 8) {
                                    Text(String(format: "%02d", idx + 1))
                                        .font(.system(size: 13, weight: .heavy))
                                        .foregroundColor(rankColor(idx))
                                        .frame(width: 24)
                                    Text(word)
                                        .font(.system(size: 13, weight: idx < 3 ? .semibold : .regular))
                                        .foregroundColor(idx < 3 ? theme.text : theme.textSecondary)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 12).padding(.vertical, 12)
                                .background(theme.panel)
                                .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
                                    .stroke(theme.borderLight, lineWidth: 0.5))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("热搜第\(idx + 1)名：\(word)")
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 120)
        }
    }

    private func rankColor(_ idx: Int) -> Color {
        switch idx {
        case 0: return Color(hex: "#FE5B4E")   // 红
        case 1: return Color(hex: "#FF8F3C")   // 橙
        case 2: return theme.accentGold        // 金
        default: return theme.textMuted.opacity(0.55)
        }
    }

    // MARK: - Results

    private var resultsView: some View {
        Group {
            if searching && results.isEmpty {
                VStack(spacing: 14) {
                    ProgressView().tint(theme.accent).scaleEffect(1.1)
                    Text("正在搜索…")
                        .font(.system(size: 12.5))
                        .foregroundColor(theme.textMuted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if results.isEmpty {
                emptyResults
            } else {
                VStack(spacing: 0) {
                    // 分类筛选
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(ResultCategory.allCases) { cat in
                                Button {
                                    withAnimation { category = cat }
                                } label: {
                                    Text(cat.rawValue)
                                        .font(.system(size: 13, weight: category == cat ? .bold : .medium))
                                        .foregroundColor(category == cat ? theme.onAccent : theme.textSecondary)
                                        .padding(.horizontal, 16).padding(.vertical, 8)
                                        .background(category == cat ? AnyShapeStyle(theme.accentGradient) : AnyShapeStyle(theme.panel))
                                        .clipShape(Capsule())
                                        .overlay(Capsule().stroke(category == cat ? Color.clear : theme.border, lineWidth: 0.5))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("分类：\(cat.rawValue)")
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                    .padding(.vertical, 8)

                    // 统计 + 播放全部
                    HStack(spacing: 6) {
                        Text("找到")
                            .font(.system(size: 12.5))
                            .foregroundColor(theme.textMuted)
                        Text("\(currentCategoryCount)\(category == .all ? "首" : "个")")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(theme.accent)
                        Spacer()
                        Button {
                            store.playAll(currentCategorySongs)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "play.fill").font(.system(size: 10))
                                Text("播放全部").font(.system(size: 12, weight: .bold))
                            }
                            .foregroundColor(theme.onAccent)
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(theme.accentGradient)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("播放当前分类全部歌曲")
                    }
                    .padding(.horizontal, 20).padding(.vertical, 6)

                    ScrollView {
                        LazyVStack(spacing: 8) {
                            switch category {
                            case .all, .songs:
                                ForEach(Array(currentCategorySongs.enumerated()), id: \.element.id) { idx, song in
                                    SearchResultCard(song: song, list: { currentCategorySongs })
                                        .padding(.horizontal, 20)
                                }
                            case .artists:
                                ForEach(artistGroups, id: \.name) { group in
                                    SearchGroupCard(
                                        title: group.name,
                                        subtitle: "\(group.songs.count) 首歌曲",
                                        systemImage: "person.circle",
                                        songs: group.songs
                                    )
                                    .padding(.horizontal, 20)
                                }
                            case .albums:
                                ForEach(albumGroups, id: \.name) { group in
                                    SearchGroupCard(
                                        title: group.name,
                                        subtitle: "\(group.songs.count) 首歌曲",
                                        systemImage: "square.stack",
                                        songs: group.songs
                                    )
                                    .padding(.horizontal, 20)
                                }
                            }
                        }
                        .padding(.top, 2)
                        .padding(.bottom, 120)
                    }
                }
            }
        }
    }

    /// 当前分类对应的歌曲集合
    private var currentCategorySongs: [Song] {
        switch category {
        case .all, .songs: return results
        case .artists: return artistGroups.flatMap { $0.songs }
        case .albums: return albumGroups.flatMap { $0.songs }
        }
    }
    private var currentCategoryCount: Int {
        switch category {
        case .all, .songs: return results.count
        case .artists: return artistGroups.count
        case .albums: return albumGroups.count
        }
    }

    private var emptyResults: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(theme.panel).frame(width: 84, height: 84)
                Image(systemName: "music.note.list")
                    .font(.system(size: 30))
                    .foregroundColor(theme.textMuted)
            }
            Text("没有找到相关歌曲")
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundColor(theme.textSecondary)
            Text("换个关键词试试，比如歌手名或歌名")
                .font(.system(size: 12))
                .foregroundColor(theme.textMuted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Logic

    private func performSearch() {
        let keyword = query.trimmingCharacters(in: .whitespaces)
        guard !keyword.isEmpty else { return }
        fieldFocused = false
        searchTask?.cancel()
        addHistory(keyword)
        category = .all  // 每次新搜索重置到「全部」
        searching = true
        searched = true
        searchTask = Task {
            let found = (try? await store.qq.search(keyword: keyword, page: 1)) ?? []
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                results = found
                searching = false
            }
        }
    }

    private func loadHistory() {
        history = UserDefaults.standard.stringArray(forKey: "searchHistory") ?? []
    }
    private func saveHistory() {
        UserDefaults.standard.set(history, forKey: "searchHistory")
    }
    private func addHistory(_ word: String) {
        history.removeAll { $0 == word }
        history.insert(word, at: 0)
        if history.count > 20 { history = Array(history.prefix(20)) }
        saveHistory()
    }
    private func removeHistory(_ word: String) {
        withAnimation { history.removeAll { $0 == word } }
        saveHistory()
    }
}

/// 歌手 / 专辑聚合卡片：点击整卡播放该组歌曲，右侧箭头展开歌曲列表。
private struct SearchGroupCard: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    let title: String
    let subtitle: String
    let systemImage: String
    let songs: [Song]

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
                    .fill(theme.accent.opacity(0.14))
                Image(systemName: systemImage)
                    .font(.system(size: 22))
                    .foregroundColor(theme.accent)
            }
            .frame(width: 52, height: 52)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(theme.text)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundColor(theme.textMuted)
            }
            Spacer()
            Button {
                store.playAll(songs)
            } label: {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 22))
                    .foregroundColor(theme.accent)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放\(title)的歌曲")
        }
        .padding(10)
        .background(theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
            .stroke(theme.border, lineWidth: 0.5))
        .contentShape(Rectangle())
        .onTapGesture { store.playAll(songs) }
    }
}

private struct SearchResultCard: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    let song: Song
    let list: () -> [Song]

    var body: some View {
        Button {
            store.play(song: song, from: list())
        } label: {
            HStack(spacing: 12) {
                RemoteImage(url: song.cover, cornerRadius: Theme.radiusSM)
                    .frame(width: 52, height: 52)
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
                    .foregroundColor(theme.accent.opacity(store.currentSong?.id == song.id ? 1 : 0.4))
            }
            .padding(10)
            .background(theme.panel)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
                .stroke(theme.border, lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { SongContextMenu(song: song) }
        .accessibilityLabel("播放歌曲：\(song.title)，歌手：\(song.artist)")
    }
}

