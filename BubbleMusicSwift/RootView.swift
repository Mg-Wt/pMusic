import SwiftUI
import UIKit

struct RootView: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    @State private var tab = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            theme.page.ignoresSafeArea()

            VStack(spacing: 10) {
                MainTopBar(tab: $tab)
                    .padding(.top, 4)
                TabView(selection: $tab) {
                    RecommendScreen().tag(0)
                    DiscoverScreen().tag(1)
                    ProfileScreen().tag(2)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                // 只在真正切到「Mine」(tab == 2) 时静默刷新账号数据。
                // 不放在 ProfileScreen 内部：.page 样式会预加载相邻页，task/onAppear
                // 会在切首页时也触发，导致每次切换都刷新。这里由 tab 变化精确驱动。
                .onChange(of: tab) { newTab in
                    if newTab == 2 {
                        Task { await store.refreshAccountDataOnAppear() }
                    }
                }
            }

            // Floating dock
            FloatingDock()
                .padding(.bottom, UIScreen.main.bounds.height > 800 ? 0 : 0)

            // Toast
            if let toast = store.toast {
                VStack {
                    Text(toast)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(theme.text)
                        .padding(.horizontal, 18).padding(.vertical, 11)
                        // Toast 背景必须跟随主题：原先写死深色 #141928，亮色下变成黑底黑字看不清。
                        .background((theme.isDark ? Color(hex: "#141928") : theme.panelStrong).opacity(0.96))
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
                        .shadow(radius: 12)
                        .padding(.top, 50)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .animation(.easeInOut, value: toast)
                .task {
                    try? await Task.sleep(nanoseconds: 2_200_000_000)
                    store.toast = nil
                }
            }
        }
        .fullScreenCover(isPresented: $store.showPlayer) {
            PlayerScreen().environmentObject(store)
        }
        .fullScreenCover(isPresented: $store.showSearch) {
            SearchScreen().environmentObject(store)
        }
        .sheet(isPresented: $store.showLoginGate) {
            LoginScreen().environmentObject(store)
        }
        .sheet(isPresented: $store.showSettings) {
            SettingsScreen().environmentObject(store)
        }
        .sheet(item: $store.openCollection) { c in
            CollectionDetailScreen(title: c.title, subtitle: c.subtitle,
                                   cover: c.cover, songs: c.songs)
                .environmentObject(store)
        }
        // 查看歌手 / 查看专辑（从歌曲长按菜单触发）
        .sheet(item: $store.singerFilter) { ref in
            SongListScreen(kind: .singer(ref.id)).environmentObject(store)
        }
        .sheet(item: $store.albumFilter) { ref in
            SongListScreen(kind: .album(ref.id)).environmentObject(store)
        }
        // 添加到歌单：播放页/搜索页是全屏覆盖，挂在 RootView 上的 .sheet 无法
        // 从被覆盖的视图弹出（点击后无反应）。改为从当前最顶层的视图控制器 present。
        .onChange(of: store.playlistPickerRequest) { _ in
            guard let song = store.playlistPickerSong else { return }
            DispatchQueue.main.async {
                guard let top = Self.topViewController() else { return }
                let host = UIHostingController(rootView:
                    PlaylistPickerSheet(song: song)
                        .environmentObject(store)
                        .environmentObject(theme))
                host.modalPresentationStyle = .pageSheet
                if let sheet = host.sheetPresentationController {
                    sheet.detents = [.medium(), .large()]
                    sheet.prefersGrabberVisible = true
                }
                top.present(host, animated: true)
            }
        }
        .onAppear {
            #if DEBUG
            // Launch-arg hooks for UI verification in the simulator.
            if ProcessInfo.processInfo.arguments.contains("-clearAuth") {
                Keychain.delete(key: "qq_cookie")
                Keychain.delete(key: "qq_token")
                UserDefaults.standard.removeObject(forKey: "qq_uin")
                store.isLoggedIn = false
                store.uin = ""
                store.nickname = ""
                print("[BM] fake auth cleared")
            }
            if ProcessInfo.processInfo.arguments.contains("-exportCookie") {
                Task {
                    // 把 Keychain 里的登录态导出到 Documents，便于宿主机读取调试。
                    let cookie = Keychain.get(key: "qq_cookie") ?? "(empty)"
                    let token = Keychain.get(key: "qq_token") ?? "(empty)"
                    let uin = UserDefaults.standard.string(forKey: "qq_uin") ?? "(empty)"
                    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    let text = "uin=\(uin)\ntoken=\(token)\ncookie=\(cookie)\n"
                    try? text.write(to: docs.appendingPathComponent("cookie-debug.txt"),
                                    atomically: true, encoding: .utf8)
                }
            }
            if ProcessInfo.processInfo.arguments.contains("-fakeLogin") {
                Keychain.set(key: "qq_cookie", value: "uin=o12345; qm_keyst=faketoken_for_debugging_1234567890")
                UserDefaults.standard.set("12345", forKey: "qq_uin")
            }
            if ProcessInfo.processInfo.arguments.contains("-previewPlayer") {
                Task {
                    let songs = (try? await store.qq.chart(topID: 26, page: 1)) ?? []
                    if let song = songs.indices.contains(3) ? songs[3] : songs.first {
                        store.play(song: song, from: songs)
                    }
                    store.showPlayer = true
                }
            }
            if ProcessInfo.processInfo.arguments.contains("-lightMode") {
                theme.mode = .light
            }
            if let idx = ProcessInfo.processInfo.arguments.firstIndex(of: "-tab"),
               idx + 1 < ProcessInfo.processInfo.arguments.count,
               let t = Int(ProcessInfo.processInfo.arguments[idx + 1]) {
                tab = t
            }
            if ProcessInfo.processInfo.arguments.contains("-openLogin") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    store.showLoginGate = true
                }
            }
            if ProcessInfo.processInfo.arguments.contains("-openSearch") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    store.showSearch = true
                }
            }
            #endif
            // Load bundled plugins immediately, then quietly check upstream for
            // newer versions. The check is delayed: downloading plugins and
            // re-evaluating ~1MB of JS used to race the first playback's
            // requests and slow the very first song down.
            SourceRuntime.shared.loadBundledPlugins()
            Task {
                try? await Task.sleep(nanoseconds: 8 * 1_000_000_000)
                guard !Task.isCancelled else { return }
                await SourceUpdater.shared.checkForUpdates()
                if !SourceUpdater.shared.updatedNames.isEmpty {
                    SourceRuntime.shared.reloadPlugins()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .bubbleSwitchTab)) { note in
            if let index = note.object as? Int { withAnimation { tab = index } }
        }
        .ignoresSafeArea(.keyboard)
    }

    /// 找到当前最顶层的视图控制器（可能是 fullScreenCover 出来的播放页/搜索页），
    /// 从它 present 弹窗才能覆盖在最上层。
    private static func topViewController(
        base: UIViewController? = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first(where: { $0.isKeyWindow })?.rootViewController
    ) -> UIViewController? {
        if let nav = base as? UINavigationController {
            return topViewController(base: nav.visibleViewController)
        }
        if let tab = base as? UITabBarController {
            return topViewController(base: tab.selectedViewController)
        }
        if let presented = base?.presentedViewController {
            return topViewController(base: presented)
        }
        return base
    }
}
