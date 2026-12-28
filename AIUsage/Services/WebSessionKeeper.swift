import Foundation
import os.log
import QuotaBackend
import WebKit

private let webSessionLog = Logger(subsystem: "com.aiusage.desktop", category: "WebSession")

/// 每个 Grok Build 网页登录各有一份浏览器环境。cursor.com 的令牌一小时就过期，到期后用这份环境
/// 在后台打开一次网站，由网站自己完成续期，和日常用的浏览器一样；这里不接触密码，也不调用登录接口。
@MainActor
final class WebSessionKeeper {
    struct Site {
        /// 未登录时会跳去登录，登录服务还认得这个浏览器就直接带着新令牌回来。
        let home: URL
        let cookieDomains: [String]
        let cookieNames: Set<String>?
        /// 只活到退出为止的 Cookie 也留下来，免得重启 AIUsage 就要重新登录。仅限网站和它的登录服务，
        /// Google、GitHub 等第三方登录的不延长。
        let signInDomains: [String]

        static let cursor = Site(
            home: URL(string: "https://cursor.com/dashboard")!,
            cookieDomains: ProviderLoginURLs.cookieDomains(for: "cursor"),
            cookieNames: ProviderLoginURLs.cookieNames(for: "cursor"),
            signInDomains: ["cursor.com", "cursor.sh", "workos.com", "spacexsi.com", "x.ai"]
        )
    }

    static let shared = WebSessionKeeper(site: .cursor)
    private static let keepSignedIn: TimeInterval = 30 * 86_400
    /// 续不上时依次等这么久再试（分钟），避免一直打开网页，也不拖慢其他账号的刷新。
    private static let retryMinutes = [5.0, 10, 20, 40, 60]
    /// 有没有用过网页登录。没用过的人启动时不必为清理加载 WebKit。
    private static let usedKey = "webSessions.used"

    private let site: Site
    private let timeout: TimeInterval
    /// 正在登录、还没存进账号的环境，清理时跳过。
    private var pending: Set<UUID> = []
    /// 一直持有到不用为止：对象一释放，还没写进磁盘的 Cookie 就丢了，刚登录完关窗时正好如此。
    private var stores: [UUID: WKWebsiteDataStore] = [:]
    private var running: [UUID: Task<String?, Never>] = [:]
    private var failures: [UUID: (count: Int, retryAfter: Date)] = [:]

    init(site: Site, timeout: TimeInterval = 20) {
        self.site = site
        self.timeout = timeout
    }

    func activate() {
        WebSessionRenewal.install { credential in await WebSessionKeeper.shared.renew(credential) }
        accountsDidChange()
    }

    /// 账号删除后调用。
    func accountsDidChange() {
        guard UserDefaults.standard.bool(forKey: Self.usedKey) else { return }
        Task { await removeUnusedStores() }
    }

    // MARK: - Sign-in

    func beginSignIn() -> UUID {
        let id = UUID()
        pending.insert(id)
        UserDefaults.standard.set(true, forKey: Self.usedKey)
        return id
    }

    /// 登录已存进账号，或者取消了。没有账号在用的环境随即删除。
    func endSignIn(_ id: UUID) {
        pending.remove(id)
        Task { await removeUnusedStores() }
    }

    func store(_ id: UUID) -> WKWebsiteDataStore {
        if let store = stores[id] { return store }
        let store = WKWebsiteDataStore(forIdentifier: id)
        stores[id] = store
        return store
    }

    // MARK: - Renewal

    func renew(_ credential: AccountCredential) async -> String? {
        guard let id = credential.metadata[WebSessionRenewal.storeKey].flatMap(UUID.init(uuidString:)) else { return nil }
        if let task = running[id] { return await task.value }
        if let failure = failures[id], failure.retryAfter > Date() { return nil }

        let task = Task { await loadRenewedSession(id, old: credential.credential) }
        running[id] = task
        let cookie = await task.value
        running[id] = nil
        if cookie == nil {
            let count = failures[id]?.count ?? 0
            let minutes = Self.retryMinutes[min(count, Self.retryMinutes.count - 1)]
            failures[id] = (count + 1, Date().addingTimeInterval(minutes * 60))
        } else {
            failures[id] = nil
        }
        webSessionLog.notice("Web session renewal \(cookie == nil ? "failed" : "succeeded", privacy: .public)")
        return cookie
    }

    private func loadRenewedSession(_ id: UUID, old: String) async -> String? {
        let store = store(id)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        // 没有显示在窗口里的网页默认会被暂停，跳转就走不完。
        configuration.preferences.inactiveSchedulingPolicy = .none
        let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 1_024, height: 768), configuration: configuration)
        page.load(URLRequest(url: site.home))
        defer { page.stopLoading() }

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let cookie = await sessionCookie(in: store), CursorProvider.isRenewedSession(cookie, from: old) {
                await keepSessionCookies(in: store)
                return cookie
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return nil
    }

    private func sessionCookie(in store: WKWebsiteDataStore) async -> String? {
        ProviderLoginURLs.cookieHeader(
            from: await store.httpCookieStore.allCookies(), domains: site.cookieDomains, names: site.cookieNames, providerId: "cursor")
    }

    func keepSessionCookies(in store: WKWebsiteDataStore) async {
        for cookie in await store.httpCookieStore.allCookies() where cookie.isSessionOnly && cookie.isFrom(site.signInDomains) {
            var properties = cookie.properties ?? [:]
            properties[.discard] = nil
            properties[.expires] = Date().addingTimeInterval(Self.keepSignedIn)
            if let kept = HTTPCookie(properties: properties) { await store.httpCookieStore.setCookie(kept) }
        }
    }

    // MARK: - Cleanup

    /// 账号删除、换成另一次登录或登录取消后，留下的浏览器环境里还有登录信息，一并删掉。
    func removeUnusedStores() async {
        let credentials = AccountCredentialStore.shared.loadCredentials(for: "cursor")
        // 账号库暂时读不到时看起来也是空的，那时不能删。
        guard AccountCredentialStore.shared.isAvailable else { return }
        let used = Set(credentials.compactMap { $0.metadata[WebSessionRenewal.storeKey].flatMap(UUID.init(uuidString:)) })
        // 列出浏览器环境的接口自己不会初始化 WebKit，启动后直接调用会在它的后台线程崩溃，先建一个对象。
        _ = WKWebsiteDataStore.nonPersistent()
        for id in await WKWebsiteDataStore.allDataStoreIdentifiers where !used.contains(id) && !pending.contains(id) && running[id] == nil {
            await remove(id)
        }
        if used.isEmpty, pending.isEmpty { UserDefaults.standard.set(false, forKey: Self.usedKey) }
    }

    private func remove(_ id: UUID) async {
        failures[id] = nil
        // 刚用过的环境一时删不掉（系统仍算作使用中），先清空，登录信息立即失效。
        await stores.removeValue(forKey: id)?.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        for attempt in 1...3 {
            do { return try await WKWebsiteDataStore.remove(forIdentifier: id) }
            catch where attempt < 3 { try? await Task.sleep(for: .seconds(1)) }
            catch { webSessionLog.notice("An emptied web session will be removed at the next launch: \(error.localizedDescription, privacy: .public)") }
        }
    }
}

private extension HTTPCookie {
    func isFrom(_ domains: [String]) -> Bool {
        let host = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        return domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}
