import AppKit
import QuotaBackend
import WebKit

/// 网页登录过的人重新打开 AIUsage：这时还没有任何 WebKit 对象，清理旧的浏览器环境不能崩溃，也不能删错。
/// 要分两次启动才测得到，第一次留下两个环境，第二次只有一个还属于账号。
@main
@MainActor
enum WebSessionStartupRegression {
    static func main() async {
        signal(SIGSEGV) { _ in
            let message: StaticString = "FAIL: WebKit crashed while old browser sessions were being cleaned up\n"
            _ = message.withUTF8Buffer { write(STDOUT_FILENO, $0.baseAddress, $0.count) }
            _exit(1)
        }
        NSApplication.shared.setActivationPolicy(.prohibited)

        let arguments = CommandLine.arguments
        guard arguments.count >= 4, let kept = UUID(uuidString: arguments[2]), let unused = UUID(uuidString: arguments[3]) else {
            fail("usage: <prepare|launch> <kept UUID> <unused UUID>")
        }
        switch arguments[1] {
        case "prepare": await prepare(kept, unused)
        default: await launch(kept, unused)
        }
    }

    private static func prepare(_ kept: UUID, _ unused: UUID) async {
        for id in [kept, unused] { await signIn(in: WebSessionKeeper.shared.store(id)) }
        let saved = Set(await WKWebsiteDataStore.allDataStoreIdentifiers)
        guard saved.isSuperset(of: [kept, unused]) else { fail("the two browser sessions were not saved") }
        print("PASS: two browser sessions saved")
        exit(0)
    }

    private static func launch(_ kept: UUID, _ unused: UUID) async {
        do {
            try AccountCredentialStore.shared.saveCredential(AccountCredential(
                id: "kept", providerId: "cursor", accountLabel: nil, authMethod: .webSession,
                credential: "session", metadata: [WebSessionRenewal.storeKey: kept.uuidString]))
        } catch { fail("could not save the test account: \(error)") }

        // 和 AppState 启动时一样。在它之前不要碰 WebKit，否则测不出来。
        WebSessionKeeper.shared.activate()

        var left: Set<UUID> = []
        for _ in 0..<50 {
            try? await Task.sleep(for: .milliseconds(200))
            left = Set(await WKWebsiteDataStore.allDataStoreIdentifiers)
            if !left.contains(unused) { break }
        }
        guard !left.contains(unused) else { fail("the unused browser session is still there") }
        guard left.contains(kept) else { fail("the account lost its browser session") }
        let cookies = await WebSessionKeeper.shared.store(kept).httpCookieStore.allCookies()
        guard cookies.contains(where: { $0.name == "signed-in" }) else { fail("the account lost its sign-in") }
        print("PASS: a fresh launch removes the unused session and keeps the account signed in")
        exit(0)
    }

    private static func signIn(in store: WKWebsiteDataStore) async {
        guard let cookie = HTTPCookie(properties: [
            .domain: "cursor.com", .path: "/", .name: "signed-in", .value: "1",
            .expires: Date().addingTimeInterval(86_400)
        ]) else { fail("could not create the test cookie") }
        await store.httpCookieStore.setCookie(cookie)
    }

    private static func fail(_ message: String) -> Never {
        print("FAIL: \(message)")
        exit(1)
    }
}
