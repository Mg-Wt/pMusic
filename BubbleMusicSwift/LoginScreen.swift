import SwiftUI
import WebKit

/// QQ 音乐 OAuth 登录（对齐 RN LoginModal 流程）：
/// PC UA 打开 y.qq.com，用户扫码/登录后从 WKWebView 的 HTTPCookieStore
/// 读取 cookie，满足「uin + 任一鉴权 token」即判定登录成功。
/// 敏感 cookie 存 Keychain（RN 存 SecureStore），只把非敏感信息放 state。
struct LoginScreen: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var theme: Theme
    @Environment(\.dismiss) private var dismiss
    @State private var loading = true
    @State private var errored = false
    @State private var hasLoggedIn = false

    var body: some View {
        NavigationView {
            ZStack {
                theme.page.ignoresSafeArea()
                VStack(spacing: 0) {
                    if errored {
                        errorView
                    } else {
                        QQLoginWebView(
                            loading: $loading,
                            errored: $errored,
                            onCookie: { cookie in
                                handleCookie(cookie)
                            }
                        )
                        .ignoresSafeArea()
                    }
                }
                if loading && !errored {
                    ProgressView().tint(theme.accent)
                }
            }
            .navigationTitle("登录账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").foregroundColor(theme.text)
                    }
                }
            }
        }
    }

    private var errorView: some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark").font(.system(size: 40)).foregroundColor(theme.textMuted)
            Text("登录页加载失败").font(.system(size: 15)).foregroundColor(theme.text)
            Button("重试") {
                errored = false
                loading = true
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(theme.onAccent)
            .padding(.horizontal, 24).padding(.vertical, 9)
            .background(theme.accent).clipShape(Capsule())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 判定登录态：uin 为纯数字且 token 长度 > 10（与 RN handleLoginSuccess 一致）。
    private func handleCookie(_ cookieStr: String) {
        // 调试：把 WebView 回传的原始 cookie 落盘（仅 DEBUG）。
        #if DEBUG
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let stamped = "\(Date())\n\(cookieStr)\n\n"
        let path = docs.appendingPathComponent("cookie-raw.log")
        if let handle = try? FileHandle(forWritingTo: path) {
            handle.seekToEndOfFile()
            handle.write(stamped.data(using: .utf8)!)
            try? handle.close()
        } else {
            try? stamped.write(to: path, atomically: true, encoding: .utf8)
        }
        #endif
        guard !hasLoggedIn else { return }
        var cookies: [String: String] = [:]
        for pair in cookieStr.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            if parts.count == 2 {
                cookies[String(parts[0]).trimmingCharacters(in: .whitespaces)] =
                    String(parts[1]).trimmingCharacters(in: .whitespaces)
            }
        }
        let rawUin = cookies["uin"] ?? cookies["wxuin"] ?? cookies["p_uin"] ?? ""
        let clean = rawUin.replacingOccurrences(of: "^o", with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "^[a-zA-Z]+", with: "", options: .regularExpression)
        let uinNum = Int(clean) ?? 0
        guard uinNum > 0 else { return }

        let token = cookies["qm_keyst"] ?? cookies["qqmusic_key"] ?? cookies["p_skey"] ?? cookies["skey"] ?? ""
        guard token.count > 10 else { return }

        hasLoggedIn = true
        store.login(cookie: cookieStr, uin: String(uinNum), token: token)
        NotificationCenter.default.post(name: .bubbleUserLoggedIn, object: nil)
        dismiss()
    }
}

// MARK: - WebView (PC UA + periodic cookie polling via JS injection, same as RN)

struct QQLoginWebView: UIViewRepresentable {
    @Binding var loading: Bool
    @Binding var errored: Bool
    let onCookie: (String) -> Void

    /// 与 RN 相同的注入脚本：每 1.5s 把 document.cookie 发出来。
    /// （WKWebView 的 HTTPCookieStore 只能拿到主域 cookie，注入 JS 可以读到
    /// document.cookie 的全部非 HttpOnly cookie —— 与 RN 行为一致。）
    private static let injectedJS = """
    (function() {
      if (window.__qqmusic_injected__) return;
      window.__qqmusic_injected__ = true;
      function sendCookie() {
        if (document.cookie && window.webkit) {
          window.webkit.messageHandlers.qqCookie.postMessage(document.cookie);
        }
      }
      sendCookie();
      setInterval(sendCookie, 1500);
    })();
    """

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()

        let script = WKUserScript(source: Self.injectedJS, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        cfg.userContentController.addUserScript(script)

        let handler = CookieScriptHandler(onCookie: onCookie)
        cfg.userContentController.add(handler, name: "qqCookie")

        let webView = WKWebView(frame: .zero, configuration: cfg)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        // PC 端 UA：QQ 音乐只在 PC UA 下展示扫码登录。必须用 customUserAgent
        // 整体替换（applicationNameForUserAgent 只追加尾缀，会拼出畸形 UA）。
        webView.customUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
        webView.load(URLRequest(url: URL(string: "https://y.qq.com/")!))
        context.coordinator.webView = webView
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    class Coordinator: NSObject, WKNavigationDelegate {
        var parent: QQLoginWebView
        var webView: WKWebView?

        init(_ parent: QQLoginWebView) { self.parent = parent }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.loading = false
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            // NSURLErrorCancelled (-999): superseded by a new navigation — not a real failure.
            let nsError = error as NSError
            guard nsError.code != NSURLErrorCancelled else { return }
            parent.loading = false
            parent.errored = true
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsError = error as NSError
            guard nsError.code != NSURLErrorCancelled else { return }
            parent.loading = false
            parent.errored = true
        }

        /// 重试：reload
        func retry() { webView?.reload() }
    }

    /// JS message handler → cookie 上抛
    class CookieScriptHandler: NSObject, WKScriptMessageHandler {
        let onCookie: (String) -> Void
        init(onCookie: @escaping (String) -> Void) { self.onCookie = onCookie }
        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            if message.name == "qqCookie", let cookie = message.body as? String {
                onCookie(cookie)
            }
        }
    }
}
