import Foundation
import JavaScriptCore

/// Runs the lx-music JS source plugins inside JavaScriptCore.
///
/// The plugins talk to the host through a frozen global `lx` object:
///   - `lx.EVENT_NAMES`  : { request, inited, updateAlert }
///   - `lx.request(url, options, callback)` : host performs HTTP, calls back with
///     `{ statusCode, headers, body }`
///   - `lx.on('request', handler)` : plugin registers its request handler
///   - `lx.send('inited', { sources })` : plugin reports supported platforms
///   - `lx.send('updateAlert', ...)` : plugin detected a newer version
///   - `lx.version`, `lx.env` : host info
///
/// Each plugin runs in its own JSContext so one broken plugin cannot corrupt
/// another. A request is dispatched to every plugin that declares support for
/// the platform; the first valid URL wins (mirrors lx-music's handler fan-out).
@MainActor
final class SourceRuntime: ObservableObject {
    static let shared = SourceRuntime()

    struct PluginInfo: Identifiable {
        let id: String
        var name: String
        var version: String
        var author: String
        var desc: String
        var platforms: [String: [String]]   // platform -> qualities
        var isLoaded = false
        var loadError = ""

        var displayName: String { name.isEmpty ? id : name }
    }

    @Published private(set) var plugins: [PluginInfo] = []
    @Published private(set) var loaded = false

    /// 用户设定的默认音源 id（空表示未设置）。持久化到 UserDefaults。
    @Published private(set) var defaultSourceID: String = SourceRuntime.initialDefaultSource

    /// Known-good default: `qingliang` resolves QQ tracks straight to real CDN
    /// audio in one request (~0.5 s), whereas the relay plugins are frequently
    /// dead and make playback appear to hang.
    private static let preferredDefaultSource = "qingliang"

    /// Seeds the default source on first launch, and migrates away from a
    /// previously saved value that is known to produce dead URLs.
    private static let initialDefaultSource: String = {
        let d = UserDefaults.standard
        let saved = d.string(forKey: "defaultSourceID") ?? ""
        if saved.isEmpty || deadRelayPluginIDs.contains(saved) {
            d.set(preferredDefaultSource, forKey: "defaultSourceID")
            return preferredDefaultSource
        }
        return saved
    }()

    /// 设置/取消默认音源。设置后解析会优先用它，失败再走其余插件。
    func setDefaultSource(_ id: String?) {
        let value = id ?? ""
        defaultSourceID = value
        if value.isEmpty {
            UserDefaults.standard.removeObject(forKey: "defaultSourceID")
        } else {
            UserDefaults.standard.set(value, forKey: "defaultSourceID")
        }
    }

    /// Plugins known to hand back URLs that don't actually serve audio.
    ///
    /// Several bundled plugins build a relay URL with zero HTTP and return it
    /// immediately (`huanyin`, `changqing`). Under any "first URL wins" policy
    /// they always win the race, the URL answers HTTP 5xx, and playback stalls
    /// on a 15 s AVPlayer timeout — which is what "loading forever" looked
    /// like. Skipping them unless nothing else answers keeps them as a last
    /// resort instead of the default choice.
    private static let deadRelayPluginIDs: Set<String> = ["huanyin", "changqing"]
    private var deadRelayPlugins: Set<String> { Self.deadRelayPluginIDs }

    private struct Plugin {
        let id: String
        let context: JSContext
        let handler: JSValue
        var qualities: [String: [String]]
        /// 从脚注/源码提取的平台声明，用于异步 inited 插件的能力兜底。
        var declaredPlatforms: [String] = []
    }

    private var pluginCache: [String: Plugin] = [:]
    /// 插件失败冷却表：plugin.id → 冷却结束时间（5 分钟内不再尝试）。
    /// 插件失败冷却表：plugin.id → (冷却结束时间, 连续失败次数)。
    private var pluginCooldown: [String: (until: Date, fails: Int)] = [:]

    /// 指数退避冷却：5s → 15s → 45s → 135s → 上限 300s。
    private func cooldownSeconds(forFails fails: Int) -> TimeInterval {
        min(300, 5 * pow(3, Double(max(0, fails - 1))))
    }

    private func markPluginFailed(_ id: String) {
        let fails = (pluginCooldown[id]?.fails ?? 0) + 1
        pluginCooldown[id] = (until: Date().addingTimeInterval(cooldownSeconds(forFails: fails)), fails: fails)
    }
    private var manifest: [String: Any] = [:]
    private var requestCounter = 0
    private var pendingRequests: [String: JSValue] = [:]
    /// Plugin that supplied the most recent URL, so a playback failure can
    /// exclude exactly that source on retry.
    private(set) var lastResolvedPluginID: String = ""

    private init() {}

    // MARK: - Load bundled plugins

    /// Read the manifest and pre-load only the default source (if one is set).
    /// Evaluating all ~1MB of plugin JS up front blocks the main actor and
    /// competes with the first playback, so the rest load lazily on demand.
    func loadBundledPlugins() {
        guard !loaded else { return }
        loaded = true

        guard let manifestURL = Bundle.main.url(
            forResource: "manifest", withExtension: "json",
            subdirectory: "Sources"
        ),
        let data = try? Data(contentsOf: manifestURL),
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
        let sources = json["sources"] as? [String: [String: Any]] else {
            print("[SourceRuntime] manifest not found in bundle")
            return
        }
        manifest = sources

        for (id, meta) in sources {
            let info = PluginInfo(id: id,
                                  name: (meta["name"] as? String) ?? id,
                                  version: (meta["version"] as? String) ?? "",
                                  author: (meta["author"] as? String) ?? "",
                                  desc: (meta["description"] as? String) ?? "",
                                  platforms: [:])
            plugins.append(info)
        }
        plugins.sort { $0.id < $1.id }

        if !defaultSourceID.isEmpty {
            ensureLoaded(defaultSourceID)
        }
        // No default source configured: warm the cheapest one so the very first
        // playback does not pay for a JS eval on top of its HTTP round trips.
        if pluginCache.isEmpty, let first = plugins.first {
            ensureLoaded(first.id)
        }
    }

    /// Evaluate a plugin's JS on first use and cache the context.
    @discardableResult
    private func ensureLoaded(_ id: String) -> Plugin? {
        if let cached = pluginCache[id] { return cached }
        guard let meta = manifest[id] as? [String: Any] else { return nil }
        let file = meta["file"] as? String ?? "\(id).js"

        // Prefer a freshly-downloaded cached plugin over the bundled one.
        let code: String?
        if let cached = SourceUpdater.shared.cachedPluginURL(for: id),
           let cachedCode = try? String(contentsOf: cached, encoding: .utf8) {
            code = cachedCode
        } else if let bundled = Bundle.main.url(
            forResource: (file as NSString).deletingPathExtension,
            withExtension: "js", subdirectory: "Sources"
        ) {
            code = try? String(contentsOf: bundled, encoding: .utf8)
        } else {
            code = nil
        }
        guard let code else {
            updateInfo(id) { $0.loadError = "缺少插件文件" }
            return nil
        }
        let plugin = loadPlugin(id: id, code: code)
        updateInfo(id) { info in
            info.isLoaded = plugin != nil
            info.loadError = plugin == nil ? "脚本执行失败" : ""
            if let plugin { info.platforms = plugin.qualities }
        }
        return plugin
    }

    /// Mutate the published `plugins` entry for `id` in place.
    private func updateInfo(_ id: String, _ mutate: (inout PluginInfo) -> Void) {
        guard let idx = plugins.firstIndex(where: { $0.id == id }) else { return }
        mutate(&plugins[idx])
    }

    /// Timers backing the `setTimeout`/`clearTimeout` shims injected into each
    /// plugin's JSContext. Keyed by an integer token handed back to JS.
    ///
    /// Uses DispatchSourceTimer rather than Task.sleep: plugins schedule 0 ms
    /// timers as scheduling primitives (qingliang starts every resolver task
    /// from a `setTimeout(..., 0)`), so the callback must fire promptly and
    /// reliably rather than at some later cooperative-scheduling point.
    final class JSTimers {
        private var timers: [Int: DispatchSourceTimer] = [:]
        private var nextToken = 1
        private let lock = NSLock()
        private let queue = DispatchQueue(label: "lx.timers", qos: .userInitiated)

        func schedule(_ milliseconds: Double, _ body: @escaping () -> Void) -> Int {
            lock.lock()
            let token = nextToken
            nextToken += 1
            lock.unlock()

            let timer = DispatchSource.makeTimerSource(queue: queue)
            let delay = max(0, milliseconds) / 1000.0
            timer.schedule(deadline: .now() + delay)
            timer.setEventHandler { [weak self] in
                self?.forget(token)
                DispatchQueue.main.async { body() }
            }
            lock.lock()
            timers[token] = timer
            lock.unlock()
            timer.resume()
            return token
        }

        func cancel(_ token: Int) {
            lock.lock()
            let timer = timers.removeValue(forKey: token)
            lock.unlock()
            timer?.cancel()
        }

        private func forget(_ token: Int) {
            lock.lock()
            timers.removeValue(forKey: token)
            lock.unlock()
        }
    }

    /// Strong references keeping each plugin's timer host alive.
    private var timerHosts: [JSTimers] = []

    /// Reload all plugins after new versions have been downloaded.
    func reloadPlugins() {
        pluginCache.removeAll()
        pendingRequests.removeAll()
        plugins.removeAll()
        loaded = false
        loadBundledPlugins()
    }
    // MARK: - Plugin context setup

    @discardableResult
    private func loadPlugin(id: String, code: String) -> Plugin? {
        let context = JSContext()!
        context.name = "lx-source-\(id)"
        context.exceptionHandler = { ctx, err in
            print("[SourceRuntime:\(id)] JS error: \(err?.toString() ?? "?")")
        }

        // console shim. Plugins call warn/error/debug freely — suyin and
        // feichangdao do it inside their own error handlers, so a missing
        // method turns a recoverable error into "console.error is not a
        // function" and kills the whole resolve.
        let logFn: @convention(block) (JSValue) -> Void = { value in
            print("[source:\(id)] \(value.toString() ?? "")")
        }
        let console = JSValue(newObjectIn: context)!
        for method in ["log", "info", "warn", "error", "debug", "trace"] {
            console.setObject(logFn, forKeyedSubscript: method as NSString)
        }
        context.setObject(console, forKeyedSubscript: "console" as NSString)

        // Timer shims. JavaScriptCore is a bare engine — it has no `setTimeout`,
        // but lx plugins rely on it for request deadlines (`qingliang` throws
        // ReferenceError inside its HTTP helper without it, so it silently
        // never resolves a URL).
        let timers = JSTimers()
        let setTimeoutBlock: @convention(block) (JSValue, Double) -> JSValue = { callback, ms in
            let token = timers.schedule(ms) {
                callback.call(withArguments: [])
            }
            return JSValue(object: token, in: context)!
        }
        let clearTimeoutBlock: @convention(block) (JSValue) -> Void = { token in
            timers.cancel(Int(token.toInt32()))
        }
        context.setObject(setTimeoutBlock, forKeyedSubscript: "setTimeout" as NSString)
        context.setObject(clearTimeoutBlock, forKeyedSubscript: "clearTimeout" as NSString)
        context.setObject(clearTimeoutBlock, forKeyedSubscript: "setInterval" as NSString)
        context.setObject(clearTimeoutBlock, forKeyedSubscript: "clearInterval" as NSString)
        // Bare JSC is missing the rest of the browser/Node surface plugins
        // casually touch; fill in the harmless pieces so a stray call can't
        // abort a resolve.
        context.evaluateScript("""
        (function(){
          if (typeof globalThis.global === 'undefined') globalThis.global = globalThis;
          if (typeof globalThis.queueMicrotask !== 'function') {
            globalThis.queueMicrotask = function(fn){ Promise.resolve().then(fn); };
          }
          if (typeof globalThis.performance === 'undefined') {
            globalThis.performance = { now: function(){ return Date.now(); } };
          }
        })();
        """)
        context.setObject(id, forKeyedSubscript: "__lxTimerOwner" as NSString)
        timerHosts.append(timers)

        var capturedHandler: JSValue?
        var capturedQualities: [String: [String]] = [:]

        // lx.EVENT_NAMES
        let events = JSValue(newObjectIn: context)!
        events.setObject("request", forKeyedSubscript: "request" as NSString)
        events.setObject("inited", forKeyedSubscript: "inited" as NSString)
        events.setObject("updateAlert", forKeyedSubscript: "updateAlert" as NSString)

        // lx.request(url, options, callback) -> cancel function
        // Mirrors lx-music: the plugin passes a callback `(err, resp)` where
        // resp = { statusCode, headers, body } and body is the RAW TEXT
        // (RN does `await res.text()`; plugins call JSON.parse on it themselves).
        let requestBlock: @convention(block) (String, JSValue, JSValue) -> JSValue = { [weak self] url, options, callback in
            guard let self else { return JSValue(undefinedIn: context) }
            let opts = self.optionsDict(from: options)
            let timeout = (opts["timeout"] as? NSNumber)?.doubleValue ?? 15000
            Task { @MainActor in
                let resp = await self.performHTTP(url: url, options: opts, timeout: timeout)
                let jsResp = JSValue(newObjectIn: context)!
                jsResp.setObject(resp.statusCode, forKeyedSubscript: "statusCode" as NSString)
                jsResp.setObject(resp.statusCode, forKeyedSubscript: "status" as NSString)
                jsResp.setObject(resp.finalURL, forKeyedSubscript: "url" as NSString)
                jsResp.setObject(resp.statusCode >= 200 && resp.statusCode < 300, forKeyedSubscript: "ok" as NSString)
                // body：对象/数组转成 JSValue，字符串直接 set（对齐官方 JSON.parse 行为）。
                if let dict = resp.body as? [String: Any] {
                    jsResp.setObject(JSValue(object: dict, in: context) as Any, forKeyedSubscript: "body" as NSString)
                } else if let arr = resp.body as? [Any] {
                    jsResp.setObject(JSValue(object: arr, in: context) as Any, forKeyedSubscript: "body" as NSString)
                } else {
                    jsResp.setObject("\(resp.body)", forKeyedSubscript: "body" as NSString)
                }
                let headers = JSValue(newObjectIn: context)!
                for (k, v) in resp.headers {
                    headers.setObject(v, forKeyedSubscript: k as NSString)
                }
                jsResp.setObject(headers, forKeyedSubscript: "headers" as NSString)
                if let err = resp.error {
                    callback.call(withArguments: [err, jsResp as Any])
                } else {
                    callback.call(withArguments: [JSValue(nullIn: context) as Any, jsResp as Any])
                }
            }
            let cancel: @convention(block) () -> Void = { }
            return JSValue(object: cancel, in: context)!
        }

        // lx.on(event, handler)
        let onBlock: @convention(block) (String, JSValue) -> Void = { event, handler in
            if event == "request" { capturedHandler = handler }
        }

        // lx.send(event, data)
        let sendBlock: @convention(block) (String, JSValue) -> Void = { event, data in
            if event == "inited" {
                guard let sources = data.objectForKeyedSubscript("sources")?.toDictionary() else { return }
                for (key, raw) in sources {
                    let platform = String(describing: key)
                    guard let cap = raw as? [String: Any] else { continue }
                    let qualityKeys = (cap["qualitys"] as? [String]) ?? []
                    let actions = (cap["actions"] as? [String]) ?? []
                    if actions.isEmpty || actions.contains("musicUrl") {
                        capturedQualities[platform] = qualityKeys
                    }
                }
            }
        }

        let lx = JSValue(newObjectIn: context)!
        lx.setObject(events, forKeyedSubscript: "EVENT_NAMES" as NSString)
        lx.setObject(requestBlock, forKeyedSubscript: "request" as NSString)
        lx.setObject(onBlock, forKeyedSubscript: "on" as NSString)
        lx.setObject(sendBlock, forKeyedSubscript: "send" as NSString)
        lx.setObject("2.0.0", forKeyedSubscript: "version" as NSString)
        lx.setObject("mobile", forKeyedSubscript: "env" as NSString)

        // lx.utils — 真实 lx-music 注入 Node 的 crypto/Buffer；JSC 没有，
        // 用 Swift 桥实现插件签名所需的 md5/aes/buffer（否则 jiexiang/xinglan
        // 等解析时抛 TypeError 静默失败）。
        context.setObject(lx, forKeyedSubscript: "lx" as NSString)
        context.setObject(LxUtilsBridge.shared, forKeyedSubscript: "__lxBridge" as NSString)
        // JSExport 方法名带 Swift 参数标签，直接 setObject 无法映射到 JS，
        // 故用一段胶水 JS 把 __lxBridge 包装成 lx.utils 的形状。
        context.evaluateScript(Self.utilsShim)
        lx.setObject(context.objectForKeyedSubscript("__lxUtils"), forKeyedSubscript: "utils" as NSString)
        // currentScriptInfo：插件从中读取脚注里的 cookie 配置（jiexiang/xinglan）。
        let info = JSValue(newObjectIn: context)!
        info.setObject(id, forKeyedSubscript: "name" as NSString)
        info.setObject(code, forKeyedSubscript: "rawScript" as NSString)
        lx.setObject(info, forKeyedSubscript: "currentScriptInfo" as NSString)

        context.evaluateScript(code)
        guard let handler = capturedHandler else { return nil }
        let plugin = Plugin(id: id, context: context, handler: handler,
                            qualities: capturedQualities,
                            declaredPlatforms: Self.declaredPlatforms(from: code))
        pluginCache[id] = plugin
        return plugin
    }

    /// 从插件脚注 @sources / inited 声明里兜底提取平台列表：
    /// 异步 inited 的插件（juhe/changqing）evaluateScript 后 qualities 为空，
    /// 用脚注里的平台声明保证它们仍能进入解析候选。
    private static func declaredPlatforms(from code: String) -> [String] {
        let known = ["tx", "wy", "kw", "kg", "mg", "qs", "bili", "xm", "ytb"]
        return known.filter { code.contains("'\($0)'") || code.contains("\"\($0)\"") || code.contains(":\($0)") }
    }

    /// JS 胶水：把 Swift 注入的 __lxBridge 方法包装成 lx-music 的 utils 形状。
    private static let utilsShim = """
    (function(){
      var B = globalThis.__lxBridge;
      function cryptoObj(){}
      cryptoObj.prototype = {
        md5: function(s){ return B.md5(String(s)); },
        aesEncrypt: function(data, mode, key, iv){
          return B.aesEncrypt(String(data), String(mode), String(key), String(iv||''));
        },
        md5Hex: function(s){ return B.md5(String(s)); },
        randomBytes: function(n){ return B.randomBytes(n|0); }
      };
      function bufferObj(){}
      bufferObj.prototype = {
        from: function(str, enc){ return B.bufferFrom(String(str), String(enc||'utf8')); },
        bufToString: function(buf, enc){ return B.bufToString(buf, String(enc||'utf8')); }
      };
      function zlibObj(){}
      zlibObj.prototype = { inflate: null, deflate: null };
      globalThis.__lxUtils = {
        crypto: new cryptoObj(),
        buffer: new bufferObj(),
        zlib: new zlibObj()
      };
    })();
    """

    private func optionsDict(from value: JSValue) -> [String: Any] {
        guard let dict = value.toDictionary() else { return [:] }
        var result: [String: Any] = [:]
        for (key, val) in dict { result[String(describing: key)] = val }
        return result
    }

    // MARK: - HTTP bridge (called by JS plugins)

    private struct HTTPResponse {
        let statusCode: Int
        let headers: [String: String]
        /// 官方 lx fetchData 会 JSON.parse 响应体，成功则是对象/数组，失败保留字符串。
        let body: Any
        let finalURL: String
        let error: String?
    }

    /// 参照官方 request.js:200-203：尝试把响应文本解析成 JSON 对象，失败保留原文。
    private func parseBody(_ text: String) -> Any {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) else { return text }
        return obj
    }

    private func performHTTP(
        url urlString: String,
        options: [String: Any],
        timeout: Double
    ) async -> HTTPResponse {
        guard let url = URL(string: urlString) else {
            return HTTPResponse(statusCode: 0, headers: [:], body: "", finalURL: urlString, error: "bad url")
        }
        var req = URLRequest(url: url)
        req.httpMethod = (options["method"] as? String) ?? "GET"
        // 插件传的 timeout 通常是毫秒（如 3000/15000），宿主按秒处理。
        let seconds = timeout > 100 ? timeout / 1000 : timeout
        req.timeoutInterval = max(5, min(seconds, 30))
        if let headers = options["headers"] as? [String: Any] {
            for (k, v) in headers { req.setValue("\(v)", forHTTPHeaderField: k) }
        }
        // body：插件可能传 JSON 字符串，也可能传字典/数组对象。
        if let body = options["body"] {
            if let dict = body as? [String: Any],
               let json = try? JSONSerialization.data(withJSONObject: dict) {
                req.httpBody = json
                if req.value(forHTTPHeaderField: "Content-Type") == nil {
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                }
            } else if let arr = body as? [Any],
                      let json = try? JSONSerialization.data(withJSONObject: arr) {
                req.httpBody = json
            } else {
                req.httpBody = "\(body)".data(using: .utf8)
            }
        } else if let form = options["form"] as? [String: Any] {
            let qs = form.map {
                "\($0.key)=\(("\($0.value)").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")"
            }.joined(separator: "&")
            req.httpBody = qs.data(using: .utf8)
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let http = resp as? HTTPURLResponse
            let text = String(data: data, encoding: .utf8) ?? ""
            let headers = (http?.allHeaderFields ?? [:]).reduce(into: [String: String]()) { result, pair in
                result[pair.key as? String ?? "\(pair.key)"] = "\(pair.value)"
            }
            return HTTPResponse(
                statusCode: http?.statusCode ?? 0,
                headers: headers,
                body: parseBody(text),
                finalURL: resp.url?.absoluteString ?? urlString,
                error: nil
            )
        } catch {
            return HTTPResponse(statusCode: 0, headers: [:], body: "", finalURL: urlString, error: error.localizedDescription)
        }
    }

    // MARK: - Resolve URL via plugins

    /// Ask lx source plugins for a playable URL.
    ///
    /// Mirrors lx-music's strategy rather than racing everything at once:
    ///   1. default source only (short cap) — the happy path, one request
    ///   2. all other plugins race in parallel (medium cap)
    ///   3. widest budget as a last resort
    ///
    /// `excluding` carries plugins that recently produced an unplayable URL so
    /// a retry does not land on the same dead source again.
    func resolveURL(platform: String, song: Song, quality: String,
                    excluding excluded: Set<String> = []) async -> String? {
        let start = Date()
        let result = await resolveURLInner(platform: platform, song: song,
                                           quality: quality,
                                           excluding: excluded,
                                           budget: 20)
        if let result {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            NSLog("[BM-Plugin] resolved %@ in %dms", quality, ms)
        } else {
            NSLog("[BM-Plugin] resolve FAILED for %@", platform)
        }
        return result
    }

    /// Fast path for getting *some* audio playing: try the user's quality and
    /// 128k concurrently, whichever answers first wins. Running them in
    /// parallel rather than sequentially means the common "320k is slow, 128k
    /// is fast" case still starts in one round trip instead of two.
    func resolveURLFast(platform: String, song: Song, quality: String,
                        excluding excluded: Set<String> = []) async -> String? {
        let fallback = Quality.standard.rawValue
        let chain = quality == fallback ? [quality] : [quality, fallback]
        let bodies: [() async -> String?] = chain.map { q in
            return { await self.resolveURLInner(platform: platform, song: song,
                                                quality: q, excluding: excluded,
                                                budget: 15) }
        }
        return await firstNonNil(bodies)
    }

    private final class PendingURL: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<String?, Never>?
        private var result: String??
        private var finished = false

        func install(_ continuation: CheckedContinuation<String?, Never>) {
            lock.lock()
            let r = result
            if r == nil { self.continuation = continuation }
            lock.unlock()
            if let r { continuation.resume(returning: r) }
        }
        func finish(_ url: String?) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            let cont = continuation
            continuation = nil
            if cont == nil { result = url }
            lock.unlock()
            cont?.resume(returning: url)
        }
    }

    private func resolveURLInner(platform: String, song: Song, quality: String,
                                 excluding excluded: Set<String>,
                                 budget: TimeInterval) async -> String? {
        loadBundledPlugins()
        // Load every not-yet-evaluated plugin that could serve this platform.
        // The actual JS eval is what costs, so it only happens for candidates
        // of the platform being asked for, and only once.
        for info in plugins where pluginCache[info.id] == nil {
            guard !excluded.contains(info.id) else { continue }
            if !info.platforms.isEmpty {
                if info.platforms[platform] != nil { ensureLoaded(info.id) }
            } else {
                // Capabilities unknown until evaluated (async `inited` plugins).
                ensureLoaded(info.id)
            }
        }
        let candidates = pluginCache.values.filter { plugin in
            if excluded.contains(plugin.id) { return false }
            if plugin.qualities[platform] != nil { return true }
            return plugin.declaredPlatforms.isEmpty || plugin.declaredPlatforms.contains(platform)
        }
        // Each plugin only advertises certain qualities for a platform —
        // qingliang, for example, lists just `128k` for QQ and rejects
        // anything else outright. Asking it for 320k makes it burn its whole
        // timeout and fail, so each plugin is asked for the best quality it
        // actually supports at or below what the user wants.
        func payload(for plugin: Plugin, quality q: String) -> [String: Any] {
            var effective = q
            if let supported = plugin.qualities[platform], !supported.contains(q) {
                effective = Self.bestSupported(q, from: supported) ?? supported.first ?? q
                NSLog("[BM-Plugin] %@ supports %@ for %@, asking for %@ instead",
                      plugin.id, supported.joined(separator: "/"), platform, effective)
            } else if plugin.qualities[platform] == nil {
                NSLog("[BM-Plugin] %@ has no declared qualities for %@ (asking %@)",
                      plugin.id, platform, q)
            }
            return [
                "source": platform,
                "action": "musicUrl",
                "info": [
                    "type": effective,
                    "musicInfo": musicInfo(for: song, platform: platform)
                ]
            ]
        }
        let live = candidates.filter { Date() >= (pluginCooldown[$0.id]?.until ?? .distantPast) }
        guard !live.isEmpty else { return nil }

        let deadline = Date().addingTimeInterval(budget)

        // Phase 1 — default source only. This is the happy path: one source,
        // one request, no waiting on 13 racing plugins. The cap sits above the
        // plugins' own internal fallback budget (qingliang stops itself at 6 s)
        // so we don't cut off a source that is about to answer, and the URL is
        // probed because a 0.5 s check beats a 15 s play timeout.
        if !defaultSourceID.isEmpty,
           let preferred = live.first(where: { $0.id == defaultSourceID }) {
            if let url = await resolveWithPlugin(preferred,
                                                 payload: payload(for: preferred, quality: quality),
                                                 platform: platform,
                                                 timeoutOverride: 7.0, verify: true) {
                NSLog("[BM-Plugin] default source %@ served", defaultSourceID)
                lastResolvedPluginID = preferred.id
                return url
            }
            // Most plugins implement only one quality path per platform
            // (qingliang's fast QQ route is 128k-only). Retrying at the
            // standard quality turns a guaranteed 7 s timeout into a hit.
            let standard = Quality.standard.rawValue
            if quality != standard,
               let url = await resolveWithPlugin(preferred,
                                                 payload: payload(for: preferred, quality: standard),
                                                 platform: platform,
                                                 timeoutOverride: 5.0, verify: true) {
                NSLog("[BM-Plugin] default source %@ served at %@", defaultSourceID, standard)
                lastResolvedPluginID = preferred.id
                return url
            }
            NSLog("[BM-Plugin] default source %@ missed, fanning out", defaultSourceID)
        }

        // Phase 2 — everything except the user's default and the known-dead
        // zero-request relays race in parallel. The cap is generous because
        // these plugins run their own multi-endpoint fallback chains (jiexiang
        // alone allows 10 s); cutting them short just re-runs the same work on
        // the next attempt.
        let healthy = live.filter {
            $0.id != defaultSourceID && !deadRelayPlugins.contains($0.id)
        }
        if !healthy.isEmpty,
           let url = await racePlugins(healthy, platform: platform, quality: quality,
                                       makePayload: payload, timeoutOverride: 12.0) {
            return url
        }

        // Phase 3 — known-dead relays plus anyone still cooling down get one
        // last shot with the remaining budget. They are only ever reached when
        // the healthy sources produced nothing.
        let leftovers = live.filter {
            $0.id != defaultSourceID && deadRelayPlugins.contains($0.id)
        }
        if !leftovers.isEmpty,
           let url = await racePlugins(leftovers, platform: platform, quality: quality,
                                       makePayload: payload,
                                       timeoutOverride: max(2, deadline.timeIntervalSinceNow)) {
            return url
        }

        // Phase 4 — widest budget as a last resort.
        let rest = live.filter { $0.id != defaultSourceID }
        guard !rest.isEmpty else { return nil }
        return await racePlugins(rest, platform: platform, quality: quality,
                                 makePayload: payload,
                                 timeoutOverride: max(1, deadline.timeIntervalSinceNow))
    }

    /// Pick the best quality a plugin advertises that does not exceed `wanted`,
    /// so a "320k request" against a 128k-only source still gets answered.
    private static func bestSupported(_ wanted: String, from supported: [String]) -> String? {
        let rank = ["128k": 0, "320k": 1, "flac": 2, "flac24bit": 3]
        let want = rank[wanted] ?? 999
        return supported
            .filter { (rank[$0] ?? 999) <= want }
            .max { (rank[$0] ?? 999) < (rank[$1] ?? 999) }
    }

    /// Resolve with the first non-nil result, abandoning the rest immediately.
    ///
    /// Deliberately NOT `withTaskGroup`: a task group awaits *every* child when
    /// its scope exits, and a child parked in `withCheckedContinuation` (which
    /// is how plugin Promises are awaited) ignores cancellation and never
    /// resumes. So "first one wins, cancel the rest" actually blocked until
    /// every losing plugin timed out — the 12 s stall users saw as slow loading.
    private func firstNonNil<T>(_ bodies: [() async -> T?]) async -> T? {
        guard !bodies.isEmpty else { return nil }
        return await withCheckedContinuation { continuation in
            let race = FirstResult<T>(count: bodies.count, continuation: continuation)
            for body in bodies {
                Task { @MainActor in
                    if let value = await body() {
                        race.succeed(value)
                    } else {
                        race.fail()
                    }
                }
            }
        }
    }

    /// Thread-safe "first answer wins, losers may keep running harmlessly".
    private final class FirstResult<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var remaining: Int
        private var settled = false
        private let continuation: CheckedContinuation<T?, Never>

        init(count: Int, continuation: CheckedContinuation<T?, Never>) {
            self.remaining = count
            self.continuation = continuation
        }

        func succeed(_ value: T) {
            lock.lock()
            guard !settled else { lock.unlock(); return }
            settled = true
            lock.unlock()
            continuation.resume(returning: value)
        }

        func fail() {
            lock.lock()
            remaining -= 1
            guard !settled, remaining <= 0 else { lock.unlock(); return }
            settled = true
            lock.unlock()
            continuation.resume(returning: nil)
        }
    }

    /// Run `plugins` concurrently and return the first playable URL.
    private func racePlugins(_ plugins: [Plugin],
                             platform: String,
                             quality: String,
                             makePayload: (Plugin, String) -> [String: Any],
                             timeoutOverride: TimeInterval) async -> String? {
        let bodies: [() async -> (id: String, url: String)?] = plugins.map { p in
            let payload = makePayload(p, quality)
            return {
                guard let url = await self.resolveWithPlugin(
                    p, payload: payload, platform: platform,
                    timeoutOverride: timeoutOverride
                ) else { return nil }
                return (id: p.id, url: url)
            }
        }
        guard let winner = await firstNonNil(bodies) else { return nil }
        NSLog("[BM-Plugin] winner %@(%@)", winner.id, platform)
        lastResolvedPluginID = winner.id
        return winner.url
    }

    /// 单个插件解析：调用 handler → 等 Promise（带独立超时）。
    /// timeoutOverride 用于默认音源优先阶段的短超时（3 秒）。
    /// verify=true 时额外用一次 2KB Range 请求确认 URL 真的能出音频——
    /// 一些插件零请求返回拼接好的中继地址，解析是瞬间的但地址已失效
    /// （HTTP 521），不验证就会让播放器白等到 15 秒超时。
    ///
    /// 传入 `fallbackQualities` 时，若首选音质没拿到结果，会按顺序再试——
    /// 很多插件只对某个音质实现了快通道（qingliang 对 QQ 只有 128k 有），
    /// 死抱着用户音质只会一路超时。
    private func resolveWithPlugin(_ plugin: Plugin, payload: [String: Any],
                                   platform: String,
                                   timeoutOverride: TimeInterval? = nil,
                                   verify: Bool = false) async -> String? {
        if let url = await attemptPlugin(plugin, payload: payload, platform: platform,
                                         timeoutOverride: timeoutOverride, verify: verify) {
            return url
        }
        // A quality miss is not the plugin's fault, so no cooldown is charged
        // for it; the caller decides whether to retry at another quality.
        return nil
    }

    private func attemptPlugin(_ plugin: Plugin, payload: [String: Any],
                               platform: String,
                               timeoutOverride: TimeInterval?,
                               verify: Bool) async -> String? {
        guard let arg = JSValue(object: payload, in: plugin.context),
              let result = plugin.handler.call(withArguments: [arg as Any]) else {
            markPluginFailed(plugin.id)
            return nil
        }
        let cap = Date().addingTimeInterval(timeoutOverride ?? 12)
        // Sentinel so "deadline elapsed" can win the race as a non-nil value;
        // a plugin Promise that never settles would otherwise hold the
        // continuation forever.
        let timeoutMarker = "\u{0}__lx_timeout__"
        let raced = await firstNonNil([
            { await self.awaitPromiseOrValue(result, in: plugin.context) },
            {
                let ns = UInt64(max(0, cap.timeIntervalSinceNow) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ns)
                return timeoutMarker
            }
        ])
        let url = raced == timeoutMarker ? nil : raced
        if url == nil {
            // Surface the plugin's own rejection reason — a bare timeout hides
            // everything from "all backends HTTP 500" to "threw TypeError".
            result.invokeMethod("catch", withArguments: [
                JSValue(object: { (err: JSValue) in
                    NSLog("[BM-Plugin] %@ rejected: %@", plugin.id,
                          err.objectForKeyedSubscript("message")?.toString() ?? err.toString() ?? "?")
                } as @convention(block) (JSValue) -> Void, in: plugin.context)!
            ])
        }
        guard let candidate = url else {
            // Timed out or the plugin rejected. A slow-but-healthy source must
            // not be benched, so this does not count toward its cooldown.
            NSLog("[BM-Plugin] %@ no URL within %.1fs", plugin.id, timeoutOverride ?? 12)
            return nil
        }
        guard isPlayableURL(candidate) else {
            markPluginFailed(plugin.id)
            return nil
        }
        if verify, !(await probeAudio(candidate)) {
            NSLog("[BM-Plugin] %@ returned a dead URL", plugin.id)
            markPluginFailed(plugin.id)
            return nil
        }
        pluginCooldown[plugin.id] = nil
        return candidate
    }

    /// Verify a candidate actually serves audio bytes (not HTML/404).
    /// `http://` is upgraded to `https://` first: QQ/kuwo CDNs serve the same
    /// signed URL over TLS, and this avoids depending on ATS exceptions.
    /// Internal so AppStore's cross-source fallback can validate URLs too.
    func probeAudio(_ urlString: String) async -> Bool {
        guard let url = URL(string: normalizeToHTTPS(urlString)) else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("bytes=0-2047", forHTTPHeaderField: "Range")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 8
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return false }
            guard (200..<400).contains(http.statusCode) else { return false }
            let mime = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            if mime.hasPrefix("audio/") || mime.contains("mpegurl") || mime.contains("octet-stream") { return true }
            let head = [UInt8](data.prefix(4))
            if head.count >= 4 {
                if head[0] == 0x49, head[1] == 0x44, head[2] == 0x33 { return true }       // ID3
                if head[0] == 0x66, head[1] == 0x4C, head[2] == 0x61, head[3] == 0x43 { return true } // fLaC
                if head[0] == 0x4F, head[1] == 0x67, head[2] == 0x67, head[3] == 0x53 { return true } // OggS
                if head[0] == 0x00, head[1] == 0x00, head[2] == 0x00 { return true }       // MP4 box
            }
            return false
        } catch {
            return false
        }
    }

    /// MusicInfo in the legacy lx shape plugins expect.
    /// 字段尽量补全（id/songId/mediaMid/rid/name/meta 等），不少后端靠这些
    /// 取正确 ID；缺失会让插件走错分支或直接失败。
    private func musicInfo(for song: Song, platform: String) -> [String: Any] {
        let mid = song.songmid.isEmpty ? song.songid : song.songmid
        let qualityKeys = ["128k", "320k", "flac", "flac24bit"]
        let types = qualityKeys.map { ["type": $0, "_": mid, "hash": mid] }
        var typesMap: [String: Any] = [:]
        for q in qualityKeys { typesMap[q] = ["type": q, "_": mid, "hash": mid] }
        let meta: [String: Any] = [
            "qq": ["mid": mid, "id": song.songid],
            "kw": ["rid": mid],
            "mg": ["hash": mid]
        ]
        return [
            "songmid": mid,
            "songId": song.songid,
            "id": mid,
            "hash": mid,
            "rid": mid,
            "hashid": mid,
            "mediaMid": mid,
            "strMediaMid": mid,
            "media_mid": mid,
            "title": song.title,
            "name": song.title,
            "songName": song.title,
            "artist": song.artist,
            "singer": song.artist,
            "album": song.album,
            "albumMid": "",
            "albumId": "",
            "sourceId": platform,
            "meta": meta,
            "types": types,
            "_types": typesMap
        ]
    }

    /// Await a JS Promise (or plain value) by attaching then/catch callbacks.
    private func awaitPromiseOrValue(_ value: JSValue, in context: JSContext) async -> String? {
        let isPromise = value.objectForKeyedSubscript("then")?.isObject == true
        if !isPromise {
            return value.isString ? value.toString() : nil
        }
        return await withCheckedContinuation { continuation in
            let resolved = Resolver(continuation: continuation)
            let thenBlock: @convention(block) (JSValue) -> Void = { result in
                let str = result.isString ? result.toString() : nil
                resolved.finish(str)
            }
            let catchBlock: @convention(block) (JSValue) -> Void = { _ in
                resolved.finish(nil)
            }
            // Set up callbacks BEFORE invoking then(), so a synchronously
            // resolved promise can still resume the continuation.
            resolved.arm()
            // MUST use invokeMethod: extracting `then` and calling it via
            // .call() loses the Promise `this` binding and throws
            // "TypeError: |this| is not a Promise", so the handler never fires.
            value.invokeMethod("then", withArguments: [
                JSValue(object: thenBlock, in: context)!,
                JSValue(object: catchBlock, in: context)!
            ])
        }
    }

    private final class Resolver {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<String?, Never>?
        private var pending: String?
        private var finished = false
        private var armed = false

        init(continuation: CheckedContinuation<String?, Never>) {
            self.continuation = continuation
        }
        func arm() {
            lock.lock()
            armed = true
            let value = pending
            let cont = continuation
            lock.unlock()
            if let value, let cont { cont.resume(returning: value) }
        }
        func finish(_ value: String?) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            if armed {
                continuation?.resume(returning: value)
                continuation = nil
            } else {
                pending = value
            }
            lock.unlock()
        }
    }

    func isPlayableURL(_ string: String?) -> Bool {
        guard let s = string, !s.isEmpty else { return false }
        return s.hasPrefix("http://") || s.hasPrefix("https://")
    }

    /// Upgrade plain http to https. QQ/kuwo CDNs accept the same signed path
    /// over TLS, so this avoids ATS blocking while keeping the signature valid.
    private func normalizeToHTTPS(_ urlString: String) -> String {
        guard urlString.hasPrefix("http://") else { return urlString }
        return "https://" + String(urlString.dropFirst("http://".count))
    }
}
