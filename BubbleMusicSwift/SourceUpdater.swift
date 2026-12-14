import Foundation
import os

/// Checks the upstream `pdone/lx-music-source` repo for updated source plugins
/// and caches them locally. This is what makes "repo updates → app picks them
/// up" work without rebuilding the app.
///
/// Flow on each app launch (throttled to once per 6 hours):
///   1. GET GitHub API tree for `main` → map of `<name>/latest.js` → blob SHA.
///   2. Compare SHA with cached state; download only changed JS files.
///   3. Save to Documents/LiveSources/<name>.js + state.json.
///   4. SourceRuntime prefers a cached (fresh) version over the bundled one.
///
/// Network failures are non-fatal: the bundled plugins remain available.
@MainActor
final class SourceUpdater: ObservableObject {
    static let shared = SourceUpdater()
    private static let log = Logger(subsystem: "com.duckmusic.bubble.swift", category: "SourceUpdater")

    @Published private(set) var isChecking = false
    @Published private(set) var lastCheck: Date?
    @Published private(set) var updatedNames: [String] = []
    @Published private(set) var errorMessage: String?

    private let apiBase = "https://api.github.com/repos/pdone/lx-music-source"
    private let ua = "BubbleMusicSwift-source-updater/1.0"
    private let checkInterval: TimeInterval = 6 * 3600

    private var liveDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("LiveSources", isDirectory: true)
    }
    private var stateURL: URL { liveDir.appendingPathComponent("state.json") }

    private struct State: Codable {
        var shas: [String: String] = [:]
        var lastCheck: Date?
    }
    private var state = State()

    private init() {
        loadState()
    }

    private func loadState() {
        guard let data = try? Data(contentsOf: stateURL),
              let decoded = try? JSONDecoder().decode(State.self, from: data) else { return }
        state = decoded
        lastCheck = decoded.lastCheck
    }

    private func saveState() {
        try? FileManager.default.createDirectory(at: liveDir, withIntermediateDirectories: true)
        state.lastCheck = lastCheck
        if let data = try? JSONEncoder().encode(state) { try? data.write(to: stateURL) }
    }

    // MARK: - Public

    /// Check for updates. `force` bypasses the throttle (used by the UI pull-to-refresh).
    func checkForUpdates(force: Bool = false) async {
        if !force, let last = lastCheck, Date().timeIntervalSince(last) < checkInterval {
            Self.log.info("skipped: checked \(last.timeIntervalSinceNow, privacy: .public)s ago")
            return
        }
        guard !isChecking else { return }
        isChecking = true
        errorMessage = nil
        defer { isChecking = false }

        do {
            Self.log.info("checking upstream...")
            try FileManager.default.createDirectory(at: liveDir, withIntermediateDirectories: true)

            var names: [String]
            do {
                // Preferred path: tree API gives exact SHAs → download only changed files (1 API call).
                let tree = try await fetchTree()
                Self.log.info("tree has \(tree.count, privacy: .public) sources")
                names = Array(tree.keys)
                var updated: [String] = []
                for (name, sha) in tree {
                    if state.shas[name] == sha { continue }
                    let js = try await fetchRaw("\(name)/latest.js")
                    try save(js, name: name, sha: sha)
                    updated.append(name)
                }
                for name in Array(state.shas.keys) where tree[name] == nil {
                    try? FileManager.default.removeItem(at: liveDir.appendingPathComponent("\(name).js"))
                    state.shas.removeValue(forKey: name)
                }
                updatedNames = updated
            } catch {
                // Fallback when the tree API fails for a reason other than
                // rate limiting — e.g. a transient network error. A rate-limit
                // response shares the same bucket for contents downloads, so
                // retrying 17 files would only waste requests.
                let nsError = error as NSError
                let isRateLimit = nsError.code == 403 || nsError.code == 429
                if isRateLimit {
                    Self.log.info("tree API rate-limited; keeping bundled plugins until next check")
                    throw error
                }
                Self.log.info("tree API unavailable (\(error.localizedDescription)); trying contents fallback")
                names = bundledSourceIDs()
                // Download in parallel batches; one slow/failed source must not
                // block the others.
                var updated: [String] = []
                for batch in stride(from: 0, to: names.count, by: 6) {
                    let chunk = Array(names[batch..<min(batch + 6, names.count)])
                    let results = await withTaskGroup(of: (String, String?).self) { group in
                        for name in chunk {
                            group.addTask {
                                let js = try? await self.fetchRaw("\(name)/latest.js")
                                return (name, js)
                            }
                        }
                        var collected: [(String, String)] = []
                        for await (name, js) in group {
                            if let js { collected.append((name, js)) }
                        }
                        return collected
                    }
                    for (name, js) in results {
                        let hash = String(js.hashValue)
                        if state.shas[name] == hash { continue }
                        try? save(js, name: name, sha: hash)
                        updated.append(name)
                    }
                }
                updated.sort()
                updatedNames = updated
            }

            lastCheck = Date()
            saveState()
            Self.log.info("done: updated \(self.updatedNames.count, privacy: .public), cached \(self.state.shas.count, privacy: .public)")
        } catch {
            errorMessage = error.localizedDescription
            Self.log.error("failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// URL for the freshest cached version of a plugin, if any.
    func cachedPluginURL(for id: String) -> URL? {
        let url = liveDir.appendingPathComponent("\(id).js")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var cachedPluginIDs: [String] { Array(state.shas.keys).sorted() }

    private func save(_ js: String, name: String, sha: String) throws {
        let file = liveDir.appendingPathComponent("\(name).js")
        try js.write(to: file, atomically: true, encoding: .utf8)
        state.shas[name] = sha
    }

    /// Source IDs bundled with the app, used as the list for raw fallback.
    private func bundledSourceIDs() -> [String] {
        guard let url = Bundle.main.url(forResource: "manifest", withExtension: "json", subdirectory: "Sources"),
              let data = try? Data(contentsOf: url),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let sources = json["sources"] as? [String: Any] else { return [] }
        return Array(sources.keys).sorted()
    }

    // MARK: - Network

    private func fetchTree() async throws -> [String: String] {
        guard let url = URL(string: "\(apiBase)/git/trees/main?recursive=1") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(domain: "SourceUpdater", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let entries = json?["tree"] as? [[String: Any]] else {
            throw URLError(.cannotParseResponse)
        }
        var result: [String: String] = [:]
        for e in entries {
            guard let path = e["path"] as? String, path.hasSuffix("/latest.js"),
                  let sha = e["sha"] as? String else { continue }
            let name = path.split(separator: "/").first.map(String.init) ?? ""
            if ["archive", "tests", ".github"].contains(name) || name.hasPrefix(".") { continue }
            result[name] = sha
        }
        return result
    }

    private func fetchRaw(_ path: String) async throws -> String {
        // GitHub API contents endpoint with raw+json. Rate limit is 60/hour
        // unauthenticated; normal usage does 1 tree call per 6h + only changed
        // files, so this is comfortably within limits.
        guard let url = URL(string: "\(apiBase)/contents/\(path)") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github.raw+json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 25
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(domain: "SourceUpdater", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
