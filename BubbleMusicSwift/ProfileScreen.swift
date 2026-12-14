import SwiftUI

struct ProfileScreen: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    @ObservedObject private var runtime = SourceRuntime.shared
    @State private var recent: [Song] = []
    @State private var showSources = false
    @State private var showFavorites = false
    @State private var showHistory = false
    @State private var showLogin = false

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                // Profile card
                GlassCard(radius: Theme.radiusLG, padding: 18) {
                    HStack(spacing: 14) {
                        Image(systemName: store.isLoggedIn ? "person.crop.circle.badge.checkmark.fill" : "person.circle.fill")
                            .font(.system(size: 58))
                            .foregroundColor(theme.accent)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(store.isLoggedIn ? (store.nickname.isEmpty ? "QQ 用户" : store.nickname)
                                                  : "未登录")
                                .font(.system(size: 19, weight: .heavy)).foregroundColor(theme.text)
                            Text(store.isLoggedIn ? "UID \(store.uin)" : "普通用户")
                                .font(.system(size: 12)).foregroundColor(theme.textMuted)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { if !store.isLoggedIn { showLogin = true } }
                        Spacer()
                        VStack(alignment: .trailing) {
                            Text("\(store.recentSongs.count)").font(.system(size: 20, weight: .heavy)).foregroundColor(theme.text)
                            Text("最近播放").font(.system(size: 11)).foregroundColor(theme.textMuted)
                        }
                    }
                }
                .padding(.horizontal, 18)

                // Favorites / Recent cards — tap opens the real list screens.
                HStack(spacing: 16) {
                    LibraryCard(title: "喜欢", count: store.favoriteSongs.count, icon: "heart.fill", color: theme.danger) {
                        showFavorites = true
                    }
                    LibraryCard(title: "最近", count: store.recentSongs.count, icon: "clock", color: theme.accent) {
                        showHistory = true
                    }
                }
                .padding(.horizontal, 18)

                // 同步失败持久提示（与一闪而过的 toast 不同，这里会一直留到
                // 下次成功）。点击可重试，且明确告知本地收藏不受影响。
                if let syncError = store.lastSyncError {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 15)).foregroundColor(.orange)
                            Text(syncError)
                                .font(.system(size: 12)).foregroundColor(theme.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(spacing: 10) {
                            Button {
                                Task { await store.refreshAccountData() }
                            } label: {
                                Text(store.isRefreshing ? "重试中…" : "点击重试")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(theme.accent)
                            }
                            .disabled(store.isRefreshing)
                            Text("本地收藏不受影响")
                                .font(.system(size: 11)).foregroundColor(theme.textMuted)
                        }
                    }
                    .padding(12)
                    .background(Color.orange.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous).stroke(Color.orange.opacity(0.35), lineWidth: 0.5))
                    .padding(.horizontal, 18)
                }

                // Menu rows
                VStack(spacing: 0) {
                    if store.isLoggedIn {
                        MenuRow(icon: "arrow.triangle.2.circlepath",
                                title: store.isRefreshing ? "正在拉取账号数据…" : "重新拉取账号数据",
                                count: nil) {
                            guard !store.isRefreshing else { return }
                            Task { await store.refreshAccountData() }
                        }
                    }
                    MenuRow(icon: "clock", title: "最近播放", count: "\(store.recentSongs.count) 首") {
                        showHistory = true
                    }
                    MenuRow(icon: "arrow.down.circle", title: "离线下载", count: "0 首") {
                        store.toast = "离线下载功能开发中"
                    }
                    MenuRow(icon: "cylinder.split.1x2", title: "音源管理", count: runtime.plugins.isEmpty ? "…" : "\(runtime.plugins.filter { $0.isLoaded }.count)") {
                        showSources = true
                    }
                    MenuRow(icon: "gearshape", title: "设置", count: nil) {
                        store.showSettings = true
                    }
                    if store.isLoggedIn {
                        MenuRow(icon: "rectangle.portrait.and.arrow.right", title: "退出登录", count: nil) {
                            store.logout()
                        }
                    } else {
                        MenuRow(icon: "person.badge.plus", title: "登录账号", count: nil) {
                            showLogin = true
                        }
                    }
                }
                .background(theme.panel)
                .clipShape(RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous).stroke(theme.border, lineWidth: 0.5))
                .padding(.horizontal, 18)

                // 登录用户的云端歌单（我的歌单 + 我喜欢）
                if store.isLoggedIn {
                    VStack(spacing: 10) {
                        HStack {
                            Text("我的歌单").font(.system(size: 18, weight: .heavy)).foregroundColor(theme.text)
                            Spacer()
                            if store.cloudPlaylists.isEmpty {
                                ProgressView().tint(theme.accent)
                            }
                        }
                        .padding(.horizontal, 18)
                        VStack(spacing: 0) {
                            ForEach(store.cloudPlaylists) { pl in
                                Button {
                                    Task {
                                        let cookie = Keychain.get(key: "qq_cookie") ?? ""
                                        let songs = await store.qq.playlistDetail(
                                            dissid: pl.id, cookie: cookie, uin: store.uin)
                                        store.openCollection = CollectionRef(
                                            id: "cloud-\(pl.id)", title: pl.title,
                                            subtitle: pl.subtitle, cover: pl.cover, songs: songs)
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        RemoteImage(url: pl.cover, cornerRadius: 10)
                                            .frame(width: 44, height: 44)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(pl.title).font(.system(size: 14, weight: .semibold)).foregroundColor(theme.text).lineLimit(1)
                                            Text(pl.subtitle).font(.system(size: 11)).foregroundColor(theme.textMuted).lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.system(size: 11)).foregroundColor(theme.textMuted)
                                    }
                                    .padding(10)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .background(theme.panel)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous).stroke(theme.border, lineWidth: 0.5))
                        .padding(.horizontal, 18)
                    }
                }

                if !store.recentSongs.isEmpty {
                    VStack(spacing: 10) {
                        HStack {
                            Text("最近播放").font(.system(size: 18, weight: .heavy)).foregroundColor(theme.text)
                            Spacer()
                            Button("清空") { store.clearRecent() }
                                .font(.system(size: 12)).foregroundColor(theme.accent)
                        }
                        GlassCard(radius: Theme.radiusMD, padding: 8) {
                            ForEach(Array(store.recentSongs.prefix(10).enumerated()), id: \.element.id) { idx, song in
                                SongRow(song: song, index: idx, showHeart: false)
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 100)
        }
        .sheet(isPresented: $showSources) {
            SourceManagerView().environmentObject(store)
        }
        .onReceive(NotificationCenter.default.publisher(for: .bubbleOpenFavorites)) { _ in
            showFavorites = true
        }
        .sheet(isPresented: $showFavorites) {
            SongListScreen(kind: .favorites).environmentObject(store)
        }
        .sheet(isPresented: $showHistory) {
            SongListScreen(kind: .history).environmentObject(store)
        }
        .sheet(isPresented: $showLogin) {
            LoginScreen().environmentObject(store)
        }
        // 自动刷新改由 RootView 监听 tab 切换触发（只在真正切到 Mine 时刷新），
        // 避免 TabView .page 样式预加载相邻页导致切首页也触发。
        // 下拉重新拉取账号数据（歌单 / 我喜欢 / 昵称）。未登录时不发无意义请求，
        // 但保留手势本身，让用户在登录后习惯性地往下拉。
        .refreshable {
            guard store.isLoggedIn else { return }
            await store.refreshAccountData()
        }
    }
}

struct LibraryCard: View {
    @EnvironmentObject var theme: Theme
    let title: String, count: Int, icon: String, color: Color, action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 22)).foregroundColor(color)
                    .frame(width: 46, height: 46).background(color.opacity(0.15)).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    // fixedSize prevents two-character titles wrapping vertically
                    Text(title).font(.system(size: 15, weight: .bold)).foregroundColor(theme.text)
                        .fixedSize(horizontal: true, vertical: false)
                    Text("\(count) 首").font(.system(size: 11)).foregroundColor(theme.textMuted)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: 4)
                Image(systemName: "play.circle.fill").font(.system(size: 24)).foregroundColor(theme.accent)
            }
            .padding(14)
            .background(theme.panel)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous).stroke(theme.border, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }
}

struct MenuRow: View {
    @EnvironmentObject var theme: Theme
    let icon: String, title: String, count: String?, action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 18)).foregroundColor(theme.text).frame(width: 24)
                Text(title).font(.system(size: 14.5)).foregroundColor(theme.text)
                Spacer()
                if let count { Text(count).font(.system(size: 12)).foregroundColor(theme.textMuted) }
                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundColor(theme.textMuted)
            }
            .padding(.horizontal, 16).padding(.vertical, 15)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
