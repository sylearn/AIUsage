import SwiftUI
import WebKit
import QuotaBackend

/// Embedded WebView for logging into provider websites.
/// Captures session cookies after successful login and stores them as credentials.
struct WebLoginView: View {
    let providerId: String
    let loginURL: URL
    let cookieDomains: [String]
    let cookieNames: Set<String>?
    /// 登录后还要靠它续期的，用这份独立环境；其余用完即弃。
    var dataStore: WKWebsiteDataStore?
    let onComplete: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject var appState: AppState
    @State private var isLoading = true
    @State private var currentURL: URL?
    @State private var capturedCookie: String?
    @State private var pageTitle: String = ""
    @State private var failure: String?
    @State private var attempt = 0
    private var canConnectCapturedAccount: Bool {
        guard capturedCookie != nil else { return false }
        return ProviderLoginURLs.isReadyToUseCapturedAccount(for: providerId, currentURL: currentURL)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ProviderIconView(providerId, size: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .frame(width: 22, height: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Sign in to \(providerId.capitalized)", "登录 \(providerId.capitalized)"))
                        .font(.headline)
                    if !pageTitle.isEmpty {
                        Text(pageTitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                }

                if canConnectCapturedAccount {
                    Button(L("Use This Account", "使用此账号")) {
                        if let cookie = capturedCookie {
                            onComplete(cookie)
                            dismiss()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                Button(L("Cancel", "取消")) {
                    dismiss()
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(AppSurface.toolbar(colorScheme))

            Divider()

            WebViewRepresentable(
                providerId: providerId,
                url: loginURL,
                cookieDomains: cookieDomains,
                cookieNames: cookieNames,
                dataStore: dataStore,
                attempt: attempt,
                isLoading: $isLoading,
                currentURL: $currentURL,
                pageTitle: $pageTitle,
                capturedCookie: $capturedCookie,
                failure: $failure
            )
            .overlay { if let failure { failed(failure) } }
        }
        .frame(width: 900, height: 680)
    }

    private func failed(_ reason: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark").font(.system(size: 30)).foregroundStyle(.secondary)
            Text(L("The sign-in page didn't load", "登录网页没有打开")).font(.headline)
            Text(reason).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            Button(L("Try Again", "重试")) { attempt += 1 }.controlSize(.large).padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppSurface.toolbar(colorScheme))
    }
}

// MARK: - NSViewRepresentable WebKit Wrapper

private struct WebViewRepresentable: NSViewRepresentable {
    let providerId: String
    let url: URL
    let cookieDomains: [String]
    let cookieNames: Set<String>?
    let dataStore: WKWebsiteDataStore?
    /// 每点一次「重试」加一。
    let attempt: Int
    @Binding var isLoading: Bool
    @Binding var currentURL: URL?
    @Binding var pageTitle: String
    @Binding var capturedCookie: String?
    @Binding var failure: String?

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore ?? .nonPersistent()

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        guard context.coordinator.attempt != attempt else { return }
        context.coordinator.attempt = attempt
        nsView.load(URLRequest(url: context.coordinator.failedURL ?? url))
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    class Coordinator: NSObject, WKNavigationDelegate {
        let parent: WebViewRepresentable
        var attempt: Int
        private(set) var failedURL: URL?

        init(parent: WebViewRepresentable) {
            self.parent = parent
            attempt = parent.attempt
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.parent.isLoading = true
                self.parent.failure = nil
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { report(error) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { report(error) }

        private func report(_ error: Error) {
            let error = error as NSError
            // 还没打开完就跳去下一页也会报错，那不算失败：-999 是取消，102 是改由别处处理。
            guard !(error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled),
                  !(error.domain == "WebKitErrorDomain" && error.code == 102) else { return }
            failedURL = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL
            DispatchQueue.main.async {
                self.parent.isLoading = false
                self.parent.failure = error.localizedDescription
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
                self.parent.currentURL = webView.url
                self.parent.pageTitle = webView.title ?? ""
            }
            checkForSessionCookies(in: webView)
        }

        private func checkForSessionCookies(in webView: WKWebView) {
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                guard let header = ProviderLoginURLs.cookieHeader(
                    from: cookies, domains: self.parent.cookieDomains,
                    names: self.parent.cookieNames, providerId: self.parent.providerId
                ) else { return }

                DispatchQueue.main.async {
                    self.parent.capturedCookie = header
                }
            }
        }
    }
}

// MARK: - Provider Login URLs

enum ProviderLoginURLs {
    static func loginURL(for providerId: String) -> URL? {
        switch providerId {
        case "cursor":
            return URL(string: "https://cursor.com/login")
        case "droid":
            return URL(string: "https://app.factory.ai")
        default:
            return nil
        }
    }

    static func cookieDomains(for providerId: String) -> [String] {
        switch providerId {
        case "cursor":
            return ["cursor.com", "www.cursor.com", "cursor.sh"]
        case "droid":
            return ["factory.ai", ".factory.ai", "app.factory.ai", "auth.factory.ai", "api.factory.ai"]
        default:
            return []
        }
    }

    static func cookieNames(for providerId: String) -> Set<String>? {
        switch providerId {
        case "cursor":
            return ["WorkosCursorSessionToken", "__Secure-next-auth.session-token", "next-auth.session-token", "wos-session", "__Secure-wos-session"]
        case "droid":
            return [
                "wos-session",
                "__Secure-next-auth.session-token",
                "next-auth.session-token",
                "__Secure-authjs.session-token",
                "__Host-authjs.csrf-token",
                "authjs.session-token",
                "session",
                "access-token"
            ]
        default:
            return nil
        }
    }

    static func isReadyToUseCapturedAccount(for providerId: String, currentURL: URL?) -> Bool {
        guard let currentURL else { return true }

        let host = currentURL.host?.lowercased() ?? ""
        let absolute = currentURL.absoluteString.lowercased()

        switch providerId {
        case "cursor":
            if absolute.contains("/login") || absolute.contains("/signin") || absolute.contains("/auth") {
                return false
            }
            return true
        case "droid":
            guard host == "app.factory.ai" else { return false }
            if absolute.contains("/login") || absolute.contains("/signin") || absolute.contains("/sign-in") || absolute.contains("/auth/") {
                return false
            }
            return true
        default:
            return true
        }
    }

    static func cookieDomainPriority(for providerId: String, cookie: HTTPCookie) -> Int {
        let domain = cookie.domain.lowercased()

        switch providerId {
        case "droid":
            switch domain {
            case "app.factory.ai": return 0
            case ".factory.ai": return 1
            case "factory.ai": return 2
            case "api.factory.ai": return 3
            case "auth.factory.ai": return 4
            default:
                if domain.hasSuffix(".factory.ai") { return 5 }
                return 10
            }
        default:
            return 10
        }
    }

    static var webLoginProviders: Set<String> { ["cursor", "droid"] }

    /// 从浏览器的全部 Cookie 里挑出这个网站的会话。
    static func cookieHeader(
        from cookies: [HTTPCookie], domains: [String], names: Set<String>?, providerId: String
    ) -> String? {
        let matching = cookies.filter { cookie in
            guard domains.contains(where: { cookie.domain == $0 || cookie.domain.hasSuffix(".\($0)") }) else { return false }
            if let names, !names.isEmpty { return names.contains(cookie.name) }
            let name = cookie.name.lowercased()
            return name.contains("session") || name.contains("token") || name.contains("auth")
        }
        return buildCookieHeader(from: matching, providerId: providerId).nilIfBlank
    }

    private static func buildCookieHeader(from cookies: [HTTPCookie], providerId: String) -> String {
        let ordered = cookies.sorted { lhs, rhs in
            if lhs.name != rhs.name {
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }

            let lhsPriority = cookieDomainPriority(for: providerId, cookie: lhs)
            let rhsPriority = cookieDomainPriority(for: providerId, cookie: rhs)
            if lhsPriority != rhsPriority {
                return lhsPriority < rhsPriority
            }

            let lhsExpires = lhs.expiresDate ?? .distantPast
            let rhsExpires = rhs.expiresDate ?? .distantPast
            if lhsExpires != rhsExpires {
                return lhsExpires > rhsExpires
            }

            if lhs.domain.count != rhs.domain.count {
                return lhs.domain.count > rhs.domain.count
            }

            if lhs.path.count != rhs.path.count {
                return lhs.path.count > rhs.path.count
            }

            return lhs.value.count > rhs.value.count
        }

        var selectedByName: [String: HTTPCookie] = [:]
        for cookie in ordered where selectedByName[cookie.name] == nil {
            selectedByName[cookie.name] = cookie
        }

        return selectedByName
            .values
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
    }}
