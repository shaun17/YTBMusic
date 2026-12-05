import SwiftUI
import WebKit

/// Signs in to Google in a web view: once YouTube has the account's
/// cookies, they are taken and the sheet closes.
struct LoginView: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var verifying = false
    @State private var showsPaste = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            LoginWebView { cookies in await finish(cookies) }
                .ignoresSafeArea(edges: .bottom)
                .overlay {
                    if verifying {
                        ProgressView("正在登录…")
                            .padding(20)
                            .glassEffect(.regular, in: .rect(cornerRadius: 16))
                    }
                }
                .navigationTitle("登录 YouTube")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button("粘贴 Cookie 登录", systemImage: "doc.on.clipboard") { showsPaste = true }
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                    }
                }
                .sheet(isPresented: $showsPaste) {
                    PasteCookieView { cookies in
                        let ok = await finish(cookies)
                        if !ok { failure = "这串 Cookie 里没有可用的登录信息" }
                        return ok
                    }
                }
                .alert("登录失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                    Button("好") {}
                } message: {
                    Text(failure ?? "")
                }
        }
    }

    @discardableResult
    private func finish(_ cookies: String) async -> Bool {
        guard !verifying else { return false }
        verifying = true
        defer { verifying = false }
        let ok = await session.signIn(cookies: cookies)
        if ok {
            showsPaste = false
            dismiss()
        }
        return ok
    }
}

struct LoginWebView: UIViewRepresentable {
    /// Takes the cookies YouTube has after a navigation, and says whether
    /// they signed someone in.
    let onCookies: (String) async -> Bool

    /// What Safari on this iPhone adds to the web view's own user agent: a
    /// bare web view names no browser, which Google won't sign in, and one
    /// that claims another version than its engine looks like a bot to it.
    private static var safariSuffix: String {
        let v = UIDevice.current.systemVersion.split(separator: ".").prefix(2).joined(separator: ".")
        return "Version/\(v) Mobile/15E148 Safari/604.1"
    }

    func makeCoordinator() -> Coordinator { Coordinator(onCookies: onCookies) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.applicationNameForUserAgent = Self.safariSuffix
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: Auth.loginURL))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let onCookies: (String) async -> Bool
        private var busy = false
        private var done = false

        init(onCookies: @escaping (String) async -> Bool) {
            self.onCookies = onCookies
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let host = webView.url?.host, host.hasSuffix("youtube.com"), !busy, !done else { return }
            busy = true
            let store = webView.configuration.websiteDataStore.httpCookieStore
            Task {
                defer { busy = false }
                let cookies = await store.allCookies().filter { $0.domain.hasSuffix("youtube.com") }
                guard cookies.contains(where: { $0.name == "SAPISID" || $0.name == "__Secure-3PAPISID" }) else { return }
                // One of each, the one for all of youtube.com first.
                var byName: [String: HTTPCookie] = [:]
                for c in cookies where byName[c.name] == nil || c.domain == ".youtube.com" {
                    byName[c.name] = c
                }
                let header = byName.values.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                done = await onCookies(header)
            }
        }
    }
}

/// The way in when Google won't sign in inside the app: the Cookie header
/// of a request a signed-in browser made to music.youtube.com.
struct PasteCookieView: View {
    let submit: (String) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var working = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .font(.footnote.monospaced())
                        .frame(minHeight: 180)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } footer: {
                    Text("在电脑浏览器登录 music.youtube.com，打开开发者工具的「网络」，选任意一个发往 music.youtube.com 的请求，复制它请求头里 Cookie 的值，粘贴到这里。")
                }
            }
            .navigationTitle("粘贴 Cookie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("登录") {
                        working = true
                        Task {
                            _ = await submit(text.trimmingCharacters(in: .whitespacesAndNewlines))
                            working = false
                        }
                    }
                    .disabled(text.isEmpty || working)
                }
            }
        }
    }
}
