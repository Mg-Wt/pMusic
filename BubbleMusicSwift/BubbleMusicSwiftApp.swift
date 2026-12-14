import SwiftUI

@main
struct BubbleMusicSwiftApp: App {
    @StateObject private var store = AppStore.shared
    @StateObject private var theme = Theme.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(theme)
                .preferredColorScheme(theme.mode == .system ? nil : (theme.isDark ? .dark : .light))
                .accentColor(theme.accent)
                #if DEBUG
                .onAppear { PlaybackProbe.run(store) }
                #endif
        }
    }
}
