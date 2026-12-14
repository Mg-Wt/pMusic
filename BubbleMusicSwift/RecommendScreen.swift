import SwiftUI

struct RecommendScreen: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var store: AppStore
    @State private var daily: [Song] = []
    @State private var newSongs: [Song] = []
    @State private var blindbox: [Song] = []
    @State private var loading = true

    private var features: [(String, String, String, Color, String)] {
        [
            ("潮趣日推", "懂你所爱的每日精选", "每日精选", theme.accent, "26"),
            ("新歌速递", "刚刚上架的新鲜好歌", "新鲜上架", theme.accentBlue, "27")
        ]
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                // Feature cards
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        ForEach(features, id: \.0) { feature in
                            let cover = feature.4 == "26"
                                ? (daily.first?.cover ?? "")
                                : (newSongs.first?.cover ?? "")
                            FeatureCard(title: feature.0, desc: feature.1, tag: feature.2,
                                        color: feature.3, cover: cover) {
                                Task {
                                    let songs = (try? await store.qq.chart(topID: Int(feature.4) ?? 26, page: 1)) ?? []
                                    if !songs.isEmpty { store.playAll(songs) }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 6)
                }

                // 偶遇心动单曲
                VStack(spacing: 12) {
                    SectionHeader(title: "偶遇心动单曲", action: nil)
                    GlassCard(radius: Theme.radiusMD, padding: 8) {
                        if daily.isEmpty {
                            emptyRow("暂无更多单曲，下拉刷新试试")
                        } else {
                            ForEach(Array(daily.prefix(8).enumerated()), id: \.element.id) { idx, song in
                                SongRow(song: song, index: idx, list: { daily })
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                }

                // 泡泡盲盒
                VStack(spacing: 12) {
                    SectionHeader(title: "泡泡盲盒", action: nil)
                    Button {
                        let pool = blindbox.isEmpty ? (daily + newSongs) : blindbox
                        guard !pool.isEmpty else { store.toast = "暂无推荐，下拉刷新试试"; return }
                        let song = pool.randomElement()!
                        store.play(song: song, from: pool)
                    } label: {
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("DAILY SURPRISE")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(.white.opacity(0.75))
                                    .kerning(1.2)
                                Text("今天听什么？")
                                    .font(.system(size: 19, weight: .heavy))
                                    .foregroundColor(.white)
                                Text("点一下，随机开盲")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(.white.opacity(0.9))
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(.white.opacity(0.18))
                                    .clipShape(Capsule())
                            }
                            Spacer()
                            Image(systemName: "shuffle")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 46, height: 46)
                                .background(.white.opacity(0.18))
                                .clipShape(Circle())
                        }
                        .padding(18)
                        .frame(minHeight: 118, alignment: .leading)
                        .background(theme.accentGradient)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusXL, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 18)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 100)
        }
        .task { await load() }
        .refreshable { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .bubbleUserLoggedIn)) { _ in
            Task { await load() }
        }
    }

    private func load() async {
        loading = true
        // 登录态优先走个性化 Feed（与 RN RecommendScreen 一致）；
        // Feed 拿不到足够歌曲（未登录/接口空）时回退到热歌榜。
        if store.isLoggedIn {
            let cookie = Keychain.get(key: "qq_cookie") ?? ""
            let personalized = await store.qq.recommendFeedSongs(cookie: cookie, uin: store.uin)
            if personalized.count >= 6 {
                daily = Array(personalized.prefix(15))
                blindbox = Array(personalized.prefix(30))
                // 新歌速递仍用新歌榜（Feed 不区分新旧）
                let n = await safeChart(27)
                newSongs = Array(n.prefix(20))
                loading = false
                return
            }
        }
        async let d = safeChart(26)
        async let n = safeChart(27)
        let (dailyResult, newResult) = await (d, n)
        daily = Array(dailyResult.prefix(15))
        newSongs = Array(newResult.prefix(20))
        blindbox = Array((dailyResult + newResult).prefix(30))
        loading = false
    }

    private func safeChart(_ id: Int) async -> [Song] {
        (try? await store.qq.chart(topID: id, page: 1)) ?? []
    }

    @ViewBuilder
    private func emptyRow(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundColor(theme.textMuted)
            .frame(maxWidth: .infinity).padding(.vertical, 24)
    }
}

struct FeatureCard: View {
    @EnvironmentObject var theme: Theme
    let title: String, desc: String, tag: String, color: Color, cover: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottomLeading) {
                // Background: real cover art from the feed with a gradient
                // fallback. Fixed frame + clipped so it cannot stretch the card.
                ZStack {
                    LinearGradient(colors: [color.opacity(0.55), theme.panel],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    if !cover.isEmpty {
                        RemoteImage(url: cover, cornerRadius: 0, targetPoints: 232)
                    }
                    LinearGradient(colors: [.clear, .black.opacity(0.82)],
                                   startPoint: .center, endPoint: .bottom)
                }
                .frame(width: 232, height: 168)
                .clipped()

                // Text block pinned to bottom-left
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        Circle().fill(color).frame(width: 6, height: 6)
                        Text(tag).font(.system(size: 10, weight: .semibold)).foregroundColor(.white.opacity(0.9))
                    }
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(.black.opacity(0.42)).clipShape(Capsule())
                    Text(title).font(.system(size: 20, weight: .heavy)).foregroundColor(.white)
                    Text(desc).font(.system(size: 11.5)).foregroundColor(.white.opacity(0.8))
                }
                .padding(14)
                .frame(width: 232, alignment: .bottomLeading)

                // Chevron pinned top-right
                Image(systemName: "chevron.right")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(color)
                    .frame(width: 36, height: 36)
                    .background(color.opacity(0.2)).clipShape(Circle())
                    .padding(12)
                    .frame(width: 232, height: 168, alignment: .topTrailing)
            }
            .frame(width: 232, height: 168)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusLG, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusLG, style: .continuous).stroke(theme.border, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.18), radius: 14, y: 8)
    }
}
