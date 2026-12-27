import SwiftUI

extension CLIProxyAuthFile {
    var canStreamTest: Bool { !disabled || isAPIConfigRuntime }

    var supportsStreamTest: Bool {
        isAPIConfigRuntime || (!runtimeOnly && [
            "codex", "claude", "gemini", "gemini-cli", "antigravity", "xai", "kimi"
        ].contains(gatewayProviderID))
    }
}

struct GatewayStreamTestSheet: View {
    enum Target {
        case client(CLIProxyClientKeyEntry)
        case account(CLIProxyAuthFile)

        var title: String {
            switch self {
            case .client(let entry): "\(entry.displayTitle) · …\(entry.fingerprint)"
            case .account(let file): "\(gatewayProviderDisplayName(file.gatewayProviderID)) · \(file.displayLabel)"
            }
        }

        var icon: String {
            switch self {
            case .client: "cliproxyapi"
            case .account(let file): file.isOpenAICompatibleRuntime ? "openai" : file.gatewayProviderID
            }
        }

        var route: String {
            switch self {
            case .client: L("Via local CPA", "通过本机 CPA")
            case .account(let file): file.isAPIConfigRuntime
                ? L("Direct · upstream key", "直连所选上游密钥")
                : L("Direct · selected account", "直连所选账号")
            }
        }
    }

    @ObservedObject var manager: CLIProxyGatewayManager
    let target: Target
    @Environment(\.dismiss) private var dismiss
    @State private var model = ""
    private let prompt = L("Hello", "你好")
    @State private var models: [String] = []
    @State private var keys: [CLIProxyOpenAICompatibleProvider.APIKeyEntry] = []
    @State private var keyIndex = 0
    @State private var output = ""
    @State private var status = ""
    @State private var failed = false
    @State private var succeeded = false
    @State private var firstTextMS: Int?
    @State private var elapsedMS: Int?
    @State private var task: Task<Void, Never>?

    private var running: Bool { task != nil }

    private func keyLabel(_ key: String) -> String {
        key.count > 8 ? "…\(key.suffix(4))" : "••••"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ProviderIconView(gatewayIcon(target.icon), size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Send a test message", "发一条测试消息")).font(AppFont.heading)
                    Text(target.title + " · " + target.route).font(AppFont.note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(target.title)
                }
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text(L("Model", "模型")).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        AppField(prompt: L("Model name", "模型名称"), text: $model, isMonospaced: true).accessibilityLabel(L("Model", "模型"))
                        if !models.isEmpty {
                            Menu { ForEach(models, id: \.self) { id in Button(id) { model = id } } } label: { Image(systemName: "chevron.up.chevron.down") }
                                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(AppButtonStyle(isCompact: true)).fixedSize()
                                .help(L("Choose a model", "选择模型")).accessibilityLabel(L("Choose a model", "选择模型"))
                        }
                    }
                }
                if keys.count > 1 {
                    GridRow {
                        Text(L("Key", "密钥")).foregroundStyle(.secondary)
                        SettingsMenu(title: L("Key", "密钥"), selection: $keyIndex, options: keys.indices.map { ($0, "#\($0 + 1) · \(keyLabel(keys[$0].apiKey))") })
                    }
                }
            }
            .font(AppFont.body).disabled(running)
            .onChange(of: model) { reset() }
            .onChange(of: keyIndex) { reset() }
            result
            HStack(spacing: AppSpace.s) {
                Text(isPaused ? L("Uses quota. The account stays off.", "会消耗额度，账号保持停用。") : L("Uses a little quota.", "会消耗少量额度。")).font(AppFont.note).foregroundStyle(.secondary)
                Spacer()
                Button(L("Close", "关闭")) { task?.cancel(); dismiss() }.buttonStyle(AppButtonStyle()).keyboardShortcut(.cancelAction)
                if running {
                    Button(L("Stop", "停止")) { task?.cancel() }.buttonStyle(AppButtonStyle())
                } else {
                    Button(L("Send “Hello”", "发送「你好」")) { send() }.buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction).disabled(model.nilIfBlank == nil)
                }
            }
        }
        .padding(20).frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .task { await loadChoices() }
        .onDisappear { task?.cancel() }
    }

    private var isPaused: Bool { if case .account(let file) = target { file.disabled } else { false } }

    /// 回复、首字时间和总耗时。
    @ViewBuilder
    private var result: some View {
        if !status.isEmpty {
            let tint = failed ? AppSignal.short : succeeded ? AppSignal.good : Color.accentColor
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: AppSpace.s) {
                    if running { ProgressView().controlSize(.small) } else { Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(tint) }
                    Text(status).font(AppFont.body).fixedSize(horizontal: false, vertical: true)
                }
                if !output.isEmpty { Text(output).font(AppFont.body).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(4) }
                if firstTextMS != nil || elapsedMS != nil {
                    HStack(spacing: 24) {
                        if let firstTextMS { StatFigure(title: L("First token", "首字时间"), value: "\(formatNumber(firstTextMS)) ms") }
                        if let elapsedMS { StatFigure(title: L("Total", "总耗时"), value: "\(formatNumber(elapsedMS)) ms") }
                    }
                }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous))
        }
    }

    private func loadChoices() async {
        let catalog: [CLIProxyModel]
        switch target {
        case .client:
            if manager.availableModels.isEmpty { await manager.refreshAvailableModels() }
            catalog = manager.availableModels
        case .account(let file):
            if file.isOpenAICompatibleRuntime,
               let provider = manager.openAICompatibleProvider(named: file.displayLabel) {
                keys = provider.apiKeyEntries.filter {
                    $0.apiKey.nilIfBlank != nil && (file.authIndex == nil || $0.authIndex == file.authIndex)
                }
            }
            await manager.loadModels(for: file)
            catalog = manager.models(for: file)
        }
        models = catalog.map(\.id)
        if model.isEmpty && !running {
            model = models.first { id in
                !["image", "embedding", "video", "audio", "tts"].contains(where: id.lowercased().contains)
            } ?? models.first ?? ""
        }
    }

    private func probe() async throws -> CLIProxyStreamProbe {
        let runtime = manager.runtime
        guard runtime.state.isRunning else { throw CLIProxyStreamProbe.Failure.target }
        let proxy = runtime.settings.normalized.proxyURL
        switch target {
        case .client(let entry):
            guard let current = try runtime.loadClientKeyEntries().first(where: { $0.id == entry.id }),
                  current.key == entry.key else { throw CLIProxyStreamProbe.Failure.target }
            return try .client(baseURL: runtime.baseURL, entry: current)
        case .account(let file):
            guard manager.authFiles.contains(where: {
                $0.id == file.id && $0.name == file.name && $0.authIndex == file.authIndex && $0.disabled == file.disabled && $0.canStreamTest
            }) else { throw CLIProxyStreamProbe.Failure.target }
            if file.isOpenAICompatibleRuntime {
                guard keys.indices.contains(keyIndex),
                      let provider = manager.openAICompatibleProvider(named: file.displayLabel),
                      provider.disabled == file.disabled, provider.apiKeyEntries.contains(keys[keyIndex])
                else { throw CLIProxyStreamProbe.Failure.target }
                let key = keys[keyIndex]
                return try .upstream(kind: .openAICompatibility, baseURL: provider.baseURL, key: key.apiKey,
                                     headers: provider.headers ?? [:], proxy: key.proxyURL?.nilIfBlank ?? proxy,
                                     models: provider.models)
            }
            if let kind = file.keyedUpstreamKind {
                guard let entry = manager.keyedUpstream(for: file), entry.isDisabled == file.disabled
                else { throw CLIProxyStreamProbe.Failure.target }
                return try .upstream(kind: kind, baseURL: entry.baseURL, key: entry.apiKey,
                                     headers: entry.headers ?? [:], proxy: entry.proxyURL?.nilIfBlank ?? proxy,
                                     models: entry.models)
            }
            guard !file.runtimeOnly, let client = manager.managementClient() else {
                throw CLIProxyStreamProbe.Failure.target
            }
            let expected = manager.accountIdentity(for: file)
            let data = try await client.downloadAuthFile(name: file.name)
            return try .account(provider: file.gatewayProviderID, data: data, expected: expected, proxy: proxy)
        }
    }

    private func reset() {
        output = ""
        status = ""
        failed = false
        succeeded = false
        firstTextMS = nil
        elapsedMS = nil
    }

    private func send() {
        guard !running, let model = model.nilIfBlank else { return }
        reset()
        status = L("Waiting for reply…", "等待回复…")
        task = Task { @MainActor in
            let start = Date()
            defer {
                elapsedMS = Int(Date().timeIntervalSince(start) * 1000)
                task = nil
            }
            do {
                let test = try await probe()
                let result = try await test.run(model: model, prompt: prompt) { text in
                    await MainActor.run {
                        guard !Task.isCancelled else { return }
                        if firstTextMS == nil {
                            firstTextMS = Int(Date().timeIntervalSince(start) * 1000)
                            status = L("Receiving…", "接收中…")
                        }
                        output += text
                    }
                }
                try Task.checkCancellation()
                succeeded = true
                status = result == .preview ? L("Preview · stopped", "已收到 · 已截停") : L("Completed", "已完成")
            } catch {
                if Task.isCancelled { status = L("Stopped", "已停止"); return }
                failed = true
                if let failure = error as? CLIProxyStreamProbe.Failure {
                    status = failure.message
                } else if let failure = error as? URLError {
                    status = failure.code == .timedOut ? L("Timed out", "请求超时")
                        : L("Network error", "网络错误") + " (\(failure.errorCode))"
                } else {
                    status = L("Unable to read the target. Refresh CPA.", "无法读取测试目标，请刷新 CPA。")
                }
            }
        }
    }
}
