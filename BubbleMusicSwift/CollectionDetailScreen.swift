import SwiftUI

/// 歌单/专辑/每日推荐共用的详情页：渐变头图 + 封面 + 播放全部 + 歌曲列表。
/// 头部取封面主色调做氛围渐变，列表滚动时头部折叠为紧凑导航条。
struct CollectionDetailScreen: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var theme: Theme
    @Environment(\.dismiss) private var dismiss

    let title: String
    let subtitle: String
    let cover: String
    let songs: [Song]

    @State private var scrolled = false

    var body: some View {
        ZStack(alignment: .top) {
            // Ambient gradient derived from the page canvas, echoing the cover.
            LinearGradient(colors: ambientColors, startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 18) {
                    heroSection
                    listSection
                }
                .padding(.bottom, 120)
            }
            .background(
                GeometryReader { geo in
                    Color.clear.preference(
                        key: ScrollOffsetKey.self,
                        value: geo.frame(in: .named("collectionScroll")).minY
                    )
                }
            )
            .onPreferenceChange(ScrollOffsetKey.self) { offset in
                scrolled = offset < -40
            }

            // Compact floating nav bar appears once the hero scrolls away.
            compactNav
                .opacity(scrolled ? 1 : 0)
                .animation(.easeOut(duration: 0.18), value: scrolled)
        }
    }

    // MARK: - Ambient colors

    private var ambientColors: [Color] {
        theme.isDark
            ? [Color(hex: "#1E2B22"), theme.page]
            : [Color(hex: "#D9EBDC"), theme.page]
    }

    // MARK: - Hero

    private var heroSection: some View {
        VStack(spacing: 20) {
            HStack(alignment: .center, spacing: 18) {
                RemoteImage(url: cover, cornerRadius: 18, targetPoints: 118)
                    .frame(width: 118, height: 118)
                    .shadow(color: .black.opacity(0.4), radius: 14, y: 8)

                VStack(alignment: .leading, spacing: 8) {
                    Text(title)
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundColor(theme.text)
                        .lineLimit(2)

                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundColor(theme.textMuted)
                        .lineLimit(1)

                    HStack(spacing: 4) {
                        Image(systemName: "music.note")
                            .font(.system(size: 10))
                        Text("共 \(songs.count) 首")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundColor(theme.textMuted)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)

            // Action row: 播放全部 + 随机播放
            HStack(spacing: 12) {
                Button {
                    store.playAll(songs)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "play.fill").font(.system(size: 13))
                        Text("播放全部").font(.system(size: 14.5, weight: .bold))
                    }
                    .foregroundColor(theme.onAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(theme.accentGradient)
                    .clipShape(Capsule())
                    .shadow(color: theme.accent.opacity(0.35), radius: 10, y: 4)
                }
                .buttonStyle(.plain)
                .disabled(songs.isEmpty)

                Button {
                    if let song = songs.randomElement() { store.play(song: song, from: songs) }
                } label: {
                    Image(systemName: "shuffle")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(theme.text)
                        .frame(width: 44, height: 44)
                        .background(theme.panel)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(theme.border, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .disabled(songs.isEmpty)
            }
            .padding(.horizontal, 20)
        }
        .padding(.top, 64)
        .padding(.bottom, 6)
    }

    // MARK: - Song list

    private var listSection: some View {
        VStack(spacing: 0) {
            if songs.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 34))
                        .foregroundColor(theme.textMuted)
                    Text("该歌单暂无歌曲")
                        .font(.system(size: 13.5)).foregroundColor(theme.textMuted)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 60)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { idx, song in
                        SongRow(song: song, index: idx, list: { songs })
                            .padding(.horizontal, 20).padding(.vertical, 8)
                        if idx < songs.count - 1 {
                            HairlineDivider(leadingInset: 62)
                        }
                    }
                }
                .padding(.vertical, 8)
                .background(
                    RoundedCorners(radius: 24)
                        .fill(theme.page.opacity(theme.isDark ? 0.6 : 0.75))
                )
                .padding(.horizontal, 12)
            }
        }
    }

    // MARK: - Compact nav

    private var compactNav: some View {
        HStack(spacing: 12) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(theme.text)
                    .frame(width: 34, height: 34)
                    .background(theme.panel.opacity(0.9))
                    .clipShape(Circle())
                    .overlay(Circle().stroke(theme.border, lineWidth: 0.5))
            }
            .buttonStyle(.plain)

            Text(title)
                .font(.system(size: 15, weight: .heavy))
                .foregroundColor(theme.text)
                .lineLimit(1)

            Spacer()

            Button {
                store.playAll(songs)
            } label: {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(theme.accentGradient)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }
}

/// Preference key for reading the collection scroll offset.
private struct ScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// One-sided rounded rectangle (top corners only) for the list sheet look.
struct RoundedCorners: Shape {
    var radius: CGFloat
    var corners: UIRectCorner = [.topLeft, .topRight]

    func path(in rect: CGRect) -> Path {
        Path(UIBezierPath(
            roundedRect: rect,
            byRoundingCorners: corners,
            cornerRadii: CGSize(width: radius, height: radius)
        ).cgPath)
    }
}
