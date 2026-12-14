#if DEBUG
import Foundation

/// Debug-only playback timing harness.
///
/// Run with the `BM_PROBE` environment variable set to drive a scripted
/// play sequence and print a per-song breakdown of where the time goes:
///
///     xcrun simctl launch --console-pty <udid> <bundleid>   # with BM_PROBE=1
///
/// Kept out of release builds so it can never affect shipping behaviour.
@MainActor
enum PlaybackProbe {
    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["BM_PROBE"] == "1"
    }

    /// Keyword to search; defaults to 周杰伦 per the usual smoke test.
    static var keyword: String {
        ProcessInfo.processInfo.environment["BM_PROBE_KEYWORD"] ?? "周杰伦"
    }

    /// Results also land here, because the device console connection regularly
    /// drops mid-run and takes the log with it.
    private static var logURL: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("bm_probe.log")
    }

    static func record(_ message: String) {
        NSLog("[BM-Probe] %@", message)
        guard let logURL else { return }
        let line = String(format: "%.3f %@\n", Date().timeIntervalSince1970, message)
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: logURL)
        }
    }

    static func run(_ store: AppStore) {
        guard isEnabled else { return }
        // Fresh run: clear the previous results file.
        if let logURL { try? FileManager.default.removeItem(at: logURL) }
        Task {
            // Give the plugin runtime a moment to warm up, mirroring a real
            // user tapping a tab and then a song.
            try? await Task.sleep(nanoseconds: 2 * 1_000_000_000)

            let songs: [Song]
            do {
                songs = try await store.qq.search(keyword: keyword, page: 1)
            } catch {
                record("search threw: \(error.localizedDescription)")
                return
            }
            guard !songs.isEmpty else {
                record("search returned nothing for \(keyword)")
                return
            }
            record("\(keyword) -> \(songs.count) songs")

            // First few songs cover the cold path, the repeat path (cache hit)
            // and the switch path (prefetch hit).
            for (i, song) in songs.prefix(5).enumerated() {
                let t0 = Date()
                store.play(song: song, from: songs)
                let firstSound = await waitForFirstSound(store, timeout: 30)
                let total = Date().timeIntervalSince(t0) * 1000
                record(String(format: "#%d %@ (%@) firstSound=%.0fms total=%.0fms",
                              i + 1, song.title, song.artist, firstSound, total))
                record("   url=\(store.lastResolvedURL)")
                // Guard against the "audio plays but the playhead is frozen"
                // regression (a per-item observer teardown used to kill the
                // periodic progress observer after the first track).
                let before = store.currentTime
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                let after = store.currentTime
                let advanced = after - before
                record(String(format: "   progress %.2fs -> %.2fs (%@)",
                              before, after, advanced > 0.5 ? "OK" : "STUCK"))
                try? await Task.sleep(nanoseconds: 3 * 1_000_000_000)
            }

            // Replay the first song to measure the warm-cache path.
            let t0 = Date()
            store.play(song: songs[0], from: songs)
            let warm = await waitForFirstSound(store, timeout: 30)
            record(String(format: "REPLAY %@ firstSound=%.0fms total=%.0fms",
                          songs[0].title, warm, Date().timeIntervalSince(t0) * 1000))
            record("===== DONE =====")
        }
    }

    /// Poll for playback actually starting.
    ///
    /// Prefers a moving playhead, but the simulator has no audio route so
    /// `currentTime` may never advance — there, "buffering cleared" is the
    /// best available proxy and is reported explicitly.
    private static func waitForFirstSound(_ store: AppStore, timeout: TimeInterval) async -> Double {
        let start = Date()
        var lastReport = Date()
        while Date().timeIntervalSince(start) < timeout {
            if !store.isBuffering, store.isPlaying {
                if store.currentTime > 0.15 {
                    return Date().timeIntervalSince(start) * 1000
                }
                // Loaded but silent (no audio route in the simulator): accept
                // once the item reports a duration, otherwise the run would
                // wait out the full timeout on every song.
                if store.duration > 0 {
                    return Date().timeIntervalSince(start) * 1000
                }
            }
            if Date().timeIntervalSince(lastReport) > 3 {
                lastReport = Date()
                record(String(format: "  waiting… buffering=%d playing=%d duration=%.1f t=%.2f err=%@ url=%@",
                              store.isBuffering ? 1 : 0, store.isPlaying ? 1 : 0,
                              store.duration, store.currentTime, store.playError ?? "-",
                              store.lastResolvedURL))
            }
            try? await Task.sleep(nanoseconds: 20 * 1_000_000)
        }
        return -1
    }
}
#endif
