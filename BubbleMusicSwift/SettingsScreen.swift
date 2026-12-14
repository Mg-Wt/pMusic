import SwiftUI

/// 设置页：外观三档切换、音源管理入口、缓存清理、关于。
struct SettingsScreen: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var theme: Theme
    @Environment(\.dismiss) private var dismiss
    @State private var showSources = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 18) {
                    // 外观
                    VStack(alignment: .leading, spacing: 12) {
                        Text("外观").font(.system(size: 15, weight: .bold)).foregroundColor(theme.text)
                        HStack(spacing: 10) {
                            ForEach(Theme.Mode.allCases) { m in
                                Button {
                                    withAnimation { theme.mode = m }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: m == .dark ? "moon.fill" : (m == .light ? "sun.max.fill" : "iphone"))
                                            .font(.system(size: 13))
                                        Text(m.rawValue).font(.system(size: 13, weight: .semibold))
                                    }
                                    .foregroundColor(theme.mode == m ? theme.onAccent : theme.textSecondary)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .background(theme.mode == m ? theme.accent : theme.panelStrong)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(theme.mode == m ? theme.accent : theme.border, lineWidth: 0.5))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(16)
                    .background(theme.panel)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.horizontal, 20)

                    // 数据与存储
                    VStack(alignment: .leading, spacing: 0) {
                        Text("数据与存储").font(.system(size: 15, weight: .bold)).foregroundColor(theme.text)
                            .padding(.bottom, 6)
                        SettingsRow(icon: "clock", title: "清除搜索历史") {
                            UserDefaults.standard.removeObject(forKey: "searchHistory")
                            store.toast = "搜索历史已清除"
                        }
                        SettingsRow(icon: "heart.slash", title: "清空收藏") {
                            store.favoriteSongs = []
                            store.saveLocalPublic()
                            store.toast = "收藏已清空"
                        }
                        SettingsRow(icon: "clock.arrow.circlepath", title: "清空最近播放") {
                            store.clearRecent()
                        }
                        SettingsRow(icon: "cylinder.split.1x2", title: "音源管理",
                                    detail: "\(SourceRuntime.shared.plugins.count) 个插件") {
                            showSources = true
                        }
                    }
                    .padding(16)
                    .background(theme.panel)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.horizontal, 20)

                    // 关于
                    VStack(alignment: .leading, spacing: 0) {
                        Text("关于").font(.system(size: 15, weight: .bold)).foregroundColor(theme.text)
                            .padding(.bottom, 6)
                        SettingsRow(icon: "music.note", title: "泡岛", detail: "v1.0 · Swift 原生版") {}
                        SettingsRow(icon: "arrow.down.circle", title: "音源更新",
                                    detail: SourceUpdater.shared.lastCheck == nil
                                        ? "尚未检查"
                                        : "上次 \(DateFormatter.shortDateTime.string(from: SourceUpdater.shared.lastCheck!))") {
                            Task { await SourceUpdater.shared.checkForUpdates(force: true) }
                        }
                    }
                    .padding(16)
                    .background(theme.panel)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.horizontal, 20)
                }
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
            .background(theme.page)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left").foregroundColor(theme.text)
                    }
                }
            }
            .sheet(isPresented: $showSources) {
                SourceManagerView().environmentObject(store)
            }
        }
    }
}

private struct SettingsRow: View {
    let icon: String
    let title: String
    var detail: String? = nil
    let action: () -> Void

    @EnvironmentObject var theme: Theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 16)).foregroundColor(theme.text).frame(width: 24)
                Text(title).font(.system(size: 14)).foregroundColor(theme.text)
                Spacer()
                if let detail {
                    Text(detail).font(.system(size: 12)).foregroundColor(theme.textMuted)
                }
                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundColor(theme.textMuted)
            }
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension DateFormatter {
    static let shortDateTime: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()
}
