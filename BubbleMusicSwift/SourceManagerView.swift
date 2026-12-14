import SwiftUI

/// 音源管理：列出所有已加载的 lx 音源插件、加载状态、支持平台，
/// 并提供「检查更新」按钮（会从 GitHub 拉取最新 latest.js 并即时生效）。
struct SourceManagerView: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    @ObservedObject private var runtime = SourceRuntime.shared
    @ObservedObject private var updater = SourceUpdater.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Group {
                if runtime.plugins.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "cylinder.split.1x2").font(.system(size: 40)).foregroundColor(theme.textMuted)
                        Text("暂无音源").foregroundColor(theme.textMuted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("已加载 \(runtime.plugins.filter { $0.isLoaded }.count) / \(runtime.plugins.count) 个音源")
                                        .font(.system(size: 14, weight: .semibold)).foregroundColor(theme.text)
                                    if let last = updater.lastCheck {
                                        Text("上次检查：\(formatDate(last))")
                                            .font(.system(size: 11)).foregroundColor(theme.textMuted)
                                    } else {
                                        Text("尚未检查更新").font(.system(size: 11)).foregroundColor(theme.textMuted)
                                    }
                                }
                                Spacer()
                                Button {
                                    Task {
                                        await updater.checkForUpdates(force: true)
                                        if !updater.updatedNames.isEmpty { runtime.reloadPlugins() }
                                    }
                                } label: {
                                    if updater.isChecking {
                                        ProgressView().tint(theme.accent)
                                    } else {
                                        Image(systemName: "arrow.clockwise")
                                            .font(.system(size: 15)).foregroundColor(theme.accent)
                                    }
                                }
                                .buttonStyle(.plain)
                                .disabled(updater.isChecking)
                            }
                            if let err = updater.errorMessage {
                                Text("检查失败：\(err)").font(.system(size: 11)).foregroundColor(theme.danger)
                            }
                            if !updater.updatedNames.isEmpty {
                                Text("已更新：\(updater.updatedNames.joined(separator: "、"))")
                                    .font(.system(size: 11)).foregroundColor(theme.accent)
                            }
                        }

                        Section("音源列表") {
                            ForEach(runtime.plugins) { plugin in
                                HStack(spacing: 12) {
                                    Circle().fill(plugin.isLoaded ? theme.accent : theme.danger)
                                        .frame(width: 8, height: 8)
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Text(plugin.displayName)
                                                .font(.system(size: 14, weight: .semibold)).foregroundColor(theme.text)
                                            if runtime.defaultSourceID == plugin.id {
                                                Text("默认").font(.system(size: 9, weight: .bold))
                                                    .foregroundColor(theme.onAccent)
                                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                                    .background(theme.accent).clipShape(Capsule())
                                            }
                                            if !plugin.version.isEmpty {
                                                Text(plugin.version).font(.system(size: 10)).foregroundColor(theme.textMuted)
                                            }
                                        }
                                        if !plugin.desc.isEmpty {
                                            Text(plugin.desc).font(.system(size: 11)).foregroundColor(theme.textMuted).lineLimit(1)
                                        }
                                        if !plugin.platforms.isEmpty {
                                            Text("支持：" + plugin.platforms.keys.sorted().joined(separator: " / "))
                                                .font(.system(size: 10)).foregroundColor(theme.accent.opacity(0.8)).lineLimit(1)
                                        }
                                        if !plugin.loadError.isEmpty {
                                            Text(plugin.loadError).font(.system(size: 10)).foregroundColor(theme.danger)
                                        }
                                    }
                                    Spacer()
                                    if updater.cachedPluginIDs.contains(plugin.id) {
                                        Text("已更新").font(.system(size: 10)).foregroundColor(theme.accent)
                                    }
                                    // 设为默认音源：优先用它解析，失败再用其他插件。
                                    Button {
                                        runtime.setDefaultSource(
                                            runtime.defaultSourceID == plugin.id ? nil : plugin.id
                                        )
                                    } label: {
                                        Image(systemName: runtime.defaultSourceID == plugin.id ? "star.fill" : "star")
                                            .font(.system(size: 16))
                                            .foregroundColor(runtime.defaultSourceID == plugin.id ? theme.accentGold : theme.textMuted)
                                            .frame(width: 30, height: 30)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.vertical, 4)
                            }
                        }

                        Section {
                            Text("点 ★ 可设为默认音源：播放时优先用它解析，失败再用其他音源。音源插件会在 App 启动时自动检查更新（每 6 小时一次），也可点右上角手动刷新。")
                                .font(.system(size: 11)).foregroundColor(theme.textMuted)
                        }
                    }
                    .background(Color.clear)
                }
            }
            .background(theme.page)
            .navigationTitle("音源管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.foregroundColor(theme.accent)
                }
            }
        }
    }

    private func formatDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f.string(from: date)
    }
}
