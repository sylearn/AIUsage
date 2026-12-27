import AppKit
import Combine
import Foundation
import QuotaBackend

private final class WeakCodexCoordinatorBox: @unchecked Sendable {
    weak var value: CodexLoginCoordinator?

    init(_ value: CodexLoginCoordinator) {
        self.value = value
    }
}

@MainActor
final class CodexLoginCoordinator: ObservableObject {
    @Published private(set) var phase: LoginPhase = .idle
    @Published private(set) var authURL: URL?
    @Published private(set) var callbackURL: URL?
    // 仅内部记录人类可读进度，UI 不直接展示；保持普通存储属性避免无谓的视图重渲染。
    private var outputSummary: String?
    @Published private(set) var importedAuthFileURL: URL?

    private var process: Process?
    private var stdoutPipe: Pipe?
    private var outputBuffer = ""
    private var sessionDirectoryURL: URL?
    private var completionTask: Task<Void, Never>?
    private var hasCompletedLogin = false
    private var loginStartedAt: Date?
    private var baselineCandidateSignatures: Set<String> = []

    var isRunning: Bool {
        switch phase {
        case .launching, .waitingForBrowser, .waitingForCompletion:
            return true
        case .idle, .succeeded, .failed:
            return false
        }
    }

    /// `executable` 由连接弹窗在检测阶段解析好传入，避免点击登录时再跑一次登录 shell。
    func start(executable: String? = nil) {
        cancel()

        phase = .launching
        authURL = nil
        callbackURL = nil
        outputSummary = nil
        importedAuthFileURL = nil
        outputBuffer = ""
        hasCompletedLogin = false
        loginStartedAt = Date()
        baselineCandidateSignatures = Set(ProviderAuthManager.codexCandidates().map(Self.candidateSignature(for:)))
        completionTask?.cancel()
        completionTask = nil

        let fileManager = FileManager.default
        let sessionDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("aiusage-codex-login-\(UUID().uuidString)", isDirectory: true)

        do {
            try fileManager.createDirectory(at: sessionDirectory, withIntermediateDirectories: true)
        } catch {
            phase = .failed("Failed to prepare a secure Codex login session: \(SensitiveDataRedactor.redactedMessage(for: error))")
            return
        }

        sessionDirectoryURL = sessionDirectory

        guard let codexExecutable = executable ?? aiusageCodexExecutable() else {
            cleanup(removeArtifacts: true)
            phase = .failed(L(
                "AIUsage could not find Codex. Install the Codex CLI or the ChatGPT desktop app first.",
                "未找到 Codex。请先安装 Codex CLI 或 ChatGPT 桌面版。"
            ))
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        process.arguments = ["-q", "/dev/null", codexExecutable, "login"]
        process.standardInput = FileHandle(forReadingAtPath: "/dev/null")

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        var environment = ProcessInfo.processInfo.environment
        environment["CODEX_HOME"] = sessionDirectory.path
        environment["TERM"] = "xterm-256color"
        environment["PATH"] = [
            environment["PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank,
            aiusageDefaultCLIPath()
        ]
        .compactMap { $0 }
        .joined(separator: ":")
        process.environment = environment

        // 盒子里已经是弱引用；闭包要强持有盒子，否则它在这个方法返回时就没了，后面的输出和退出都收不到。
        let box = WeakCodexCoordinatorBox(self)

        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            // 空数据即 EOF，必须注销，否则会被无限回调。
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async {
                box.value?.consumeOutput(text, session: sessionDirectory)
            }
        }

        process.terminationHandler = { terminated in
            DispatchQueue.main.async {
                box.value?.finish(status: terminated.terminationStatus, session: sessionDirectory)
            }
        }

        do {
            try process.run()
            self.process = process
            self.stdoutPipe = pipe
            outputSummary = "Codex login started."
            beginWaitingForAuthFile()
        } catch {
            cleanup(removeArtifacts: true)
            phase = .failed("Failed to start Codex login: \(SensitiveDataRedactor.redactedMessage(for: error))")
        }
    }

    func cancel() {
        completionTask?.cancel()
        completionTask = nil
        hasCompletedLogin = false
        loginStartedAt = nil
        baselineCandidateSignatures = []
        if let process, process.isRunning {
            process.terminate()
        }
        cleanup(removeArtifacts: true)
        phase = .idle
    }

    func discardImportedSession() {
        cleanup(removeArtifacts: true)
    }

    private func consumeOutput(_ text: String, session: URL) {
        // 取消或重新开始后，上一次的输出还可能排在后面。
        guard sessionDirectoryURL == session, isRunning else { return }
        outputBuffer += text
        // 输出是分段到的，只认已经换行的部分，否则会截到半个链接。
        let sanitized = Self.sanitizedOutput(outputBuffer.lastIndex(where: \.isNewline).map { String(outputBuffer[...$0]) } ?? "")

        if callbackURL == nil {
            callbackURL = Self.firstURL(in: sanitized, matchingHost: "localhost")
        }
        if authURL == nil, let url = Self.firstURL(in: sanitized, matchingHost: "auth.openai.com") {
            // Codex 自己会打开浏览器，这里只留着链接给「复制链接」和「重新打开浏览器」，再开一次就成了两个标签页。
            authURL = url
            phase = .waitingForBrowser
        }
        if let callbackURL, Self.isSuccessfulCallbackURL(callbackURL) {
            phase = .waitingForCompletion
            outputSummary = "Codex login approved. Finalizing account…"
            beginWaitingForAuthFile()
        }
        if let summary = Self.humanSummary(from: sanitized) {
            outputSummary = summary
        }
    }

    func reopenInBrowser() {
        guard let authURL else { return }
        NSWorkspace.shared.open(authURL)
    }

    private func finish(status: Int32, session: URL) {
        guard sessionDirectoryURL == session else { return }
        completionTask?.cancel()
        completionTask = nil

        if hasCompletedLogin {
            cleanup(removeArtifacts: false)
            return
        }

        let sanitized = Self.sanitizedOutput(outputBuffer)
        let authFileURL = currentAuthFileURL()
        cleanup(removeArtifacts: status == 0 && authFileURL != nil ? false : true)

        if status == 0 {
            guard let authFileURL else {
                if let callbackURL, Self.isSuccessfulCallbackURL(callbackURL) {
                    phase = .waitingForCompletion
                    outputSummary = "Codex login approved. Finalizing account…"
                    beginWaitingForAuthFileAfterExit()
                    return
                }

                phase = .failed(L("Codex finished signing in, but AIUsage couldn't find the new account. Try again.", "Codex 已完成登录，但没有找到新账号，请重试。"))
                outputSummary = Self.humanSummary(from: sanitized)
                    ?? "Codex login finished, but no auth file was produced."
                return
            }
            importedAuthFileURL = authFileURL
            phase = .succeeded
            outputSummary = Self.humanSummary(from: sanitized) ?? "Codex login completed."
            return
        }

        if let callbackURL, Self.isSuccessfulCallbackURL(callbackURL) {
            phase = .waitingForCompletion
            outputSummary = "Codex login approved. Finalizing account…"
            beginWaitingForAuthFileAfterExit()
            return
        }

        let message = Self.failureMessage(from: sanitized)
            ?? L("The sign-in was closed before it finished. Try again.", "登录还没完成就结束了，请重试。")
        phase = .failed(message)
        outputSummary = message
    }

    private func beginWaitingForAuthFile() {
        guard completionTask == nil, !hasCompletedLogin else { return }

        completionTask = Task { [weak self] in
            guard let self else { return }

            for _ in 0..<600 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { return }

                // 登录写在单独的目录里。这时不看 ~/.codex/auth.json：Codex 或额度刷新随时会改写它，那是旧账号。
                if let authFileURL = Self.locateAuthFile(in: self.sessionDirectoryURL) {
                    self.completeLogin(with: authFileURL)
                    return
                }
            }
        }
    }

    private func beginWaitingForAuthFileAfterExit() {
        guard completionTask == nil, !hasCompletedLogin else { return }

        completionTask = Task { [weak self] in
            guard let self else { return }

            for _ in 0..<40 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }

                if let authFileURL = self.currentAuthFileURL() {
                    self.completeLogin(with: authFileURL)
                    return
                }
            }

            self.phase = .failed(L("Codex finished signing in, but AIUsage couldn't find the new account. Try again.", "Codex 已完成登录，但没有找到新账号，请重试。"))
            self.outputSummary = "Codex login finished, but the refreshed auth file never appeared."
        }
    }

    /// 登录进程结束后才用：个别版本不认 CODEX_HOME，会直接写进 ~/.codex/auth.json。
    private func currentAuthFileURL() -> URL? {
        if let isolatedAuthFile = Self.locateAuthFile(in: sessionDirectoryURL) {
            return isolatedAuthFile
        }

        guard let loginStartedAt else { return nil }
        let threshold = loginStartedAt.addingTimeInterval(-1)
        let defaultPath = NSString(string: "~/.codex/auth.json").expandingTildeInPath

        let candidates = ProviderAuthManager.codexCandidates()
            .filter { candidate in
                guard candidate.sourcePath == defaultPath else { return false }
                if !baselineCandidateSignatures.contains(Self.candidateSignature(for: candidate)) {
                    return true
                }
                return (candidate.modifiedAt ?? .distantPast) >= threshold
            }

        guard let sourcePath = candidates.first?.sourcePath?.nilIfBlank else { return nil }
        return URL(fileURLWithPath: sourcePath)
    }

    private func completeLogin(with authFileURL: URL) {
        guard !hasCompletedLogin else { return }

        hasCompletedLogin = true
        importedAuthFileURL = authFileURL
        phase = .succeeded
        outputSummary = outputSummary ?? "Codex login completed."

        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stdoutPipe = nil

        if let process, process.isRunning {
            process.terminate()
        }
    }

    private func cleanup(removeArtifacts: Bool) {
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stdoutPipe = nil
        process = nil
        if removeArtifacts, let sessionDirectoryURL {
            try? FileManager.default.removeItem(at: sessionDirectoryURL)
            self.sessionDirectoryURL = nil
            importedAuthFileURL = nil
        }
    }

    private static func sanitizedOutput(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\u{8}", with: "")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("^D") }
            .joined(separator: "\n")
    }

    private static func firstURL(in text: String, matchingHost host: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return detector
            .matches(in: text, options: [], range: range)
            .compactMap(\.url)
            .first(where: { $0.host?.contains(host) == true })
    }

    private static func humanSummary(from text: String) -> String? {
        let lines = text.components(separatedBy: .newlines)
        if let line = lines.first(where: { $0.localizedCaseInsensitiveContains("Starting local login server") }) {
            return line
        }
        if let line = lines.first(where: { $0.localizedCaseInsensitiveContains("If your browser did not open") }) {
            return line
        }
        return lines.last
    }

    private static func failureMessage(from text: String) -> String? {
        // 最后一行常常是授权链接或提示语，只取真正说明错误的一行。
        text.components(separatedBy: .newlines).last { line in
            !line.contains("://") && ["error", "fail", "denied", "expired", "in use"].contains { line.localizedCaseInsensitiveContains($0) }
        }
    }

    private static func isSuccessfulCallbackURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(),
              host.contains("localhost") || host.contains("127.0.0.1") else {
            return false
        }

        let path = url.path.lowercased()
        if path.contains("success") || path.contains("callback") {
            return true
        }

        let queryNames = Set((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map {
            $0.name.lowercased()
        })
        return queryNames.contains("id_token")
            || queryNames.contains("access_token")
            || queryNames.contains("code")
    }

    private static func locateAuthFile(in directory: URL?) -> URL? {
        guard let directory else { return nil }
        let fileManager = FileManager.default

        let directFile = directory.appendingPathComponent("auth.json")
        if fileManager.fileExists(atPath: directFile.path) {
            return directFile
        }

        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        return enumerator
            .compactMap { $0 as? URL }
            .filter { $0.lastPathComponent == "auth.json" }
            .sorted { lhs, rhs in
                let leftDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rightDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return leftDate > rightDate
            }
            .first
    }

    private static func candidateSignature(for candidate: ProviderAuthCandidate) -> String {
        [
            candidate.sourcePath ?? candidate.sourceIdentifier,
            candidate.sessionFingerprint ?? "",
            String(Int(candidate.modifiedAt?.timeIntervalSince1970 ?? 0))
        ].joined(separator: "|")
    }

    var startedAt: Date? {
        loginStartedAt
    }
}
