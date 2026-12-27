import Foundation

/// Grok Build 的网页令牌只有一小时有效。浏览器会自动换新，存下来的那份不会。
/// App 为每个网页登录的账号留着登录时的浏览器环境，令牌失效时用它走一遍网站自己的续期。
/// 后端不依赖 WebKit，由 App 启动时装上实现；QuotaServer 和测试里没有，就等于不能续期。
public enum WebSessionRenewal {
    /// 凭据元数据里的浏览器环境编号。
    public static let storeKey = "webStore"
    public typealias Renewer = @Sendable (AccountCredential) async -> String?

    private static let lock = NSLock()
    private static var renewer: Renewer?

    public static func install(_ renewer: Renewer?) {
        lock.withLock { self.renewer = renewer }
    }

    /// 换不到新的，或换来的是别的账号时返回 nil。
    static func renew(_ credential: AccountCredential) async -> String? {
        guard credential.authMethod == .webSession, credential.metadata[storeKey] != nil,
              let renewer = lock.withLock({ self.renewer }),
              let cookie = await renewer(credential),
              CursorProvider.isRenewedSession(cookie, from: credential.credential) else { return nil }
        return cookie
    }
}
