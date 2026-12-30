import AppKit
import QuotaBackend
import SwiftUI

// MARK: - Upstream Identity
// 按上游地址或名称识别服务商，让用户扫一眼图标就能认出节点。

struct UpstreamIdentity: Equatable {
    let asset: String?
    let monogram: String
    let hue: Double

    private static let brands: [(keys: [String], asset: String)] = [
        (["deepseek"], "dsh"), (["anthropic", "claude"], "claude"), (["openai", "chatgpt"], "openai"),
        (["moonshot", "kimi"], "kimi"), (["gemini", "googleapis"], "gemini"), (["minimax"], "minimax"),
        (["opencode"], "opencode"), (["copilot"], "copilot"), (["cliproxy", "cpa"], "cliproxyapi")
    ]

    static func resolve(name: String, baseURL: String) -> Self {
        let host = URL(string: baseURL)?.host?.lowercased() ?? ""
        let label = name.lowercased()
        func match(_ text: String) -> String? {
            brands.first { $0.keys.contains(where: text.contains) }?.asset
        }
        let asset = ProviderPresetCatalog.preset(owning: baseURL)?.logoAsset ?? match(host) ?? match(label)
        let source = name.nilIfBlank ?? host
        // String.hashValue 每次启动都会变，颜色需要跨启动稳定。
        let seed = source.unicodeScalars.reduce(UInt32(7)) { ($0 &* 31) &+ $1.value }
        return Self(asset: asset, monogram: source.first.map { String($0).uppercased() } ?? "?",
                    hue: Double(seed % 360) / 360)
    }
}

struct UpstreamIcon: View {
    let name: String
    let baseURL: String
    var size: CGFloat = 34
    /// 右下角状态点；nil 表示不显示。
    var status: Color?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let identity = UpstreamIdentity.resolve(name: name, baseURL: baseURL)
        let tint = Color(hue: identity.hue, saturation: scheme == .dark ? 0.45 : 0.62, brightness: scheme == .dark ? 0.92 : 0.55)
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(identity.asset == nil ? tint.opacity(0.16) : Color.primary.opacity(0.055))
            if let asset = identity.asset {
                ProviderIconView(asset, size: size * 0.62)
            } else {
                Text(identity.monogram).font(.system(size: size * 0.44, weight: .bold, design: .rounded)).foregroundStyle(tint)
            }
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) {
            if let status {
                Circle().fill(status).frame(width: 9, height: 9)
                    .overlay(Circle().strokeBorder(AppSurface.page(scheme), lineWidth: 1.5).padding(-1.5))
                    .offset(x: 2, y: 2)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Row Parts

struct ProxyNodeBadge: Identifiable, Equatable {
    let text: String
    let tint: Color
    var isPending = false
    var help = ""
    var id: String { text }
}

struct ProxyNodeMetric: Identifiable, Equatable {
    let value: String
    let label: String
    var tint: Color = .primary
    var help = ""
    var id: String { label }
}

/// 列对齐的数值，多行之间可以直接上下比较。
struct ProxyMetricColumns: View {
    let metrics: [ProxyNodeMetric]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(metrics) { item in
                VStack(alignment: .trailing, spacing: 2) {
                    Text(item.value).font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit().foregroundStyle(item.tint)
                    Text(item.label).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(width: 58, alignment: .trailing)
                .help(item.help)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// 行内次要操作：单色、悬停提亮。破坏性操作只放在菜单里，避免与编辑相邻误触。
struct ProxyIconButton: View {
    let systemImage: String
    let help: String
    var tint: Color = .secondary
    var isBusy = false
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Group {
                if isBusy { ProgressView().controlSize(.small) }
                else { Image(systemName: systemImage).font(.system(size: 13, weight: .medium)) }
            }
            .foregroundStyle(tint)
            .frame(width: 28, height: 28)
            .background(Color.primary.opacity(hovered && isEnabled ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
            .opacity(isEnabled || isBusy ? 1 : 0.35)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

struct ProxyRowMenu<Items: View>: View {
    @ViewBuilder let items: () -> Items
    @State private var hovered = false

    var body: some View {
        Menu { items() } label: {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(hovered ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .onHover { hovered = $0 }
        .help(L("More actions", "更多操作"))
        .accessibilityLabel(L("More actions", "更多操作"))
    }
}

/// 直接在行上切换模型。能向接口要列表的，打开时再读出其余模型，选中就用；否则只有一个模型时退化为纯文本。
struct ProxyModelMenu: View {
    let models: [String]
    let current: String?
    let placeholder: String
    var isDisabled = false
    /// 接口提供、但客户端配置里还没写的模型。
    var offered: [String] = []
    /// 向接口要一次完整列表，结果进 offered；nil 表示只能在 models 里选。
    var fetch: (() async throws -> Void)?
    let onSelect: (String) -> Void
    /// 再多就放不进系统菜单，改用能搜索的列表。
    private static let menuLimit = 24
    @State private var isSearching = false
    @State private var query = ""
    @State private var isFetching = false
    @State private var problem: String?

    var body: some View {
        if fetch != nil || models.count > 1 || (current == nil && !models.isEmpty) {
            Group {
                if fetch != nil || models.count > Self.menuLimit {
                    Button { query = ""; isSearching = true } label: { capsule }
                        .buttonStyle(.plain).popover(isPresented: $isSearching, arrowEdge: .bottom) { searchList }
                } else {
                    Menu {
                        ForEach(models, id: \.self) { model in
                            Button { onSelect(model) } label: {
                                if model == current { Label(model, systemImage: "checkmark") } else { Text(model) }
                            }
                        }
                    } label: { capsule }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                }
            }
            .disabled(isDisabled)
            .help(current.map { L("Switch the model", "切换模型") + "\n" + $0 } ?? L("Choose a model", "选择模型"))
            .accessibilityLabel(L("Default model", "默认模型"))
            .accessibilityValue(current ?? placeholder)
        } else if let current {
            Text(current).lineLimit(1).truncationMode(.middle)
        }
    }

    private var capsule: some View {
        HStack(spacing: 4) {
            Text(current ?? placeholder).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(Color.primary.opacity(0.055), in: Capsule())
        .contentShape(Capsule())
    }

    private func matching(_ list: [String]) -> [String] {
        query.nilIfBlank.map { text in list.filter { $0.localizedCaseInsensitiveContains(text.trimmingCharacters(in: .whitespaces)) } } ?? list
    }

    private var searchList: some View {
        let own = matching(models), others = matching(offered.filter { !models.contains($0) })
        // 接口不提供列表时，也能直接写模型名。
        let typed = fetch == nil ? nil : query.nilIfBlank?.trimmingCharacters(in: .whitespaces)
        let custom = typed.flatMap { name in name.contains(where: \.isWhitespace) || (models + offered).contains(name) ? nil : name }
        return VStack(spacing: 0) {
            TextField(fetch == nil ? L("Filter models", "筛选模型") : L("Search, or enter a model name", "搜索，或直接输入模型名"), text: $query).textFieldStyle(.roundedBorder).padding(10)
                .onSubmit { if let first = own.first ?? others.first ?? custom { pick(first) } }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(own, id: \.self, content: choice)
                    if !others.isEmpty {
                        Text(L("More from this endpoint", "接口里的其他模型")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 12).padding(.top, own.isEmpty ? 4 : 10).padding(.bottom, 3)
                        ForEach(others, id: \.self, content: choice)
                    }
                    if let custom {
                        Button { pick(custom) } label: {
                            Label(L("Use “\(custom)”", "使用「\(custom)」"), systemImage: "plus").padding(.horizontal, 12).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if isFetching {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text(L("Reading the model list…", "正在读取模型列表…")) }.foregroundStyle(.secondary).padding(12)
                    } else if let problem {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(problem).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Button(L("Retry", "重试")) { Task { await loadOffered() } }.controlSize(.small)
                        }.padding(12)
                    } else if own.isEmpty, others.isEmpty, custom == nil { Text(L("No matching models", "没有匹配的模型")).foregroundStyle(.secondary).padding(12) }
                }
                .padding(.vertical, 6)
            }
            .frame(height: 280)
        }
        .font(.callout).frame(width: 340)
        .task { await loadOffered() }
    }

    /// 名字很长时换行，不截断。
    private func choice(_ model: String) -> some View {
        Button { pick(model) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).opacity(model == current ? 1 : 0)
                Text(model).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 5).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func loadOffered() async {
        guard let fetch, !isFetching else { return }
        isFetching = true
        problem = nil
        defer { isFetching = false }
        do { try await fetch() } catch is CancellationError {} catch { problem = error.localizedDescription }
    }

    private func pick(_ model: String) {
        isSearching = false
        onSelect(model)
    }
}

// MARK: - Connectivity

/// 连通性结果。成功显示状态码与耗时，失败可展开查看完整报文并重试。
struct NodeConnectivityLine: View {
    let state: ProxyConnectivityTestState?
    var isBusy = false
    let retry: () -> Void
    @State private var showsDetail = false

    var body: some View {
        if let state, !state.isTesting, let succeeded = state.lastSucceeded {
            if succeeded {
                line(state, color: .green, icon: "checkmark.circle.fill",
                     text: [state.statusCode.map(String.init), state.latencyMs.map { "\($0) ms" }]
                        .compactMap { $0 }.joined(separator: " · ").nilIfBlank ?? L("OK", "正常"))
                    .padding(.top, 5)
            } else {
                Button { showsDetail = true } label: {
                    HStack(spacing: 4) {
                        line(state, color: .red, icon: "exclamationmark.circle.fill",
                             text: state.statusCode.map { "HTTP \($0)" } ?? L("Failed", "测试失败"))
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 5)
                .help(L("View error details", "查看错误详情"))
                .popover(isPresented: $showsDetail, arrowEdge: .bottom) { detail(state) }
            }
        }
    }

    private func line(_ state: ProxyConnectivityTestState, color: Color, icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).fontWeight(.medium).monospacedDigit()
            if let date = state.testedAt {
                Text(formatRelativeRefreshTime(date, language: AppSettings.shared.language)).foregroundStyle(.secondary)
            }
        }
        .font(.caption).lineLimit(1)
    }

    private func detail(_ state: ProxyConnectivityTestState) -> some View {
        let message = state.message?.nilIfBlank ?? L("Unknown error", "未知错误")
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(L("Connectivity Test Failed", "连通性测试失败"), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(.red)
                Spacer()
                if let code = state.statusCode {
                    Text("HTTP \(code)").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
            Divider()
            ScrollView {
                Text(message).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
            HStack {
                Spacer()
                Button(L("Copy", "复制"), systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(message, forType: .string)
                }
                Button(L("Retry", "重试"), systemImage: "arrow.clockwise") { showsDetail = false; retry() }
                    .disabled(isBusy)
            }
            .controlSize(.small)
        }
        .padding(14).frame(width: 360)
    }
}

// MARK: - Row

/// 四个代理页共用的节点行。右侧开关始终表示「客户端是否正在使用它」，其余操作降级为图标和菜单。
struct ProxyNodeRow<MenuItems: View, Detail: View>: View {
    struct Content {
        var name: String
        var upstream: String
        var endpoint: String
        var protocolName: String
        var protocolTint: Color
        var badges: [ProxyNodeBadge] = []
        var metrics: [ProxyNodeMetric] = []
        var models: [String] = []
        /// 接口提供、但客户端配置里还没写的模型。
        var offeredModels: [String] = []
        var currentModel: String?
        var tint: Color
        var status: Color?
        var isOn = false
        var isBusy = false
        var isToggleDisabled = false
        var toggleHelp = ""
        var connectivity: ProxyConnectivityTestState?
        var balance: APIKeyBalanceTarget?
        var isExpanded = false
    }

    let content: Content
    var handle: NodeDragHandle?
    let onToggle: () -> Void
    let onSelectModel: (String) -> Void
    /// 向接口要全部模型，见 ProxyModelMenu。
    var fetchModels: (() async throws -> Void)?
    var onTest: (() -> Void)?
    var onEdit: (() -> Void)?
    var onExpand: (() -> Void)?
    @ViewBuilder let menu: () -> MenuItems
    @ViewBuilder let detail: () -> Detail

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false
    @State private var width: CGFloat = 900

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                handle
                UpstreamIcon(name: content.name, baseURL: content.upstream, status: content.status)
                identity.frame(maxWidth: .infinity, alignment: .leading)
                // 窄窗口先收起次要数值，把宽度留给名称、地址和模型。
                ProxyMetricColumns(metrics: Array(content.metrics.prefix(width >= 780 ? 3 : (width >= 600 ? 2 : 1))))
                controls
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            if content.isExpanded {
                Divider()
                detail().padding(.leading, handle == nil ? 0 : 24)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AppSurface.card(scheme))
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(content.isOn ? content.tint.opacity(0.07) : Color.primary.opacity(hovered ? 0.02 : 0))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(content.isOn ? content.tint.opacity(0.55) : AppStroke.card(scheme), lineWidth: content.isOn ? 1.5 : 1)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture { onExpand?() }
        .contextMenu { menu() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(content.name)
    }

    // 间距写在各行自身：没有测试结果和余额时，前两行仍然垂直居中。
    private var identity: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(content.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    .help(content.name).layoutPriority(1)
                ForEach(content.badges) { badge in
                    HStack(spacing: 3) {
                        if badge.isPending { Image(systemName: "clock").font(.system(size: 8, weight: .bold)) }
                        Text(badge.text)
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(badge.isPending ? Color.orange : badge.tint)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background((badge.isPending ? Color.orange : badge.tint).opacity(0.13), in: Capsule())
                    .fixedSize().help(badge.help)
                }
            }
            HStack(spacing: 6) {
                Text(content.protocolName).fontWeight(.semibold).foregroundStyle(content.protocolTint).fixedSize()
                Text(content.endpoint.nilIfBlank ?? L("Address not set", "未设置地址")).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(content.upstream)
                ProxyModelMenu(models: content.models, current: content.currentModel,
                               placeholder: L("Choose model", "选择模型"), isDisabled: content.isBusy,
                               offered: content.offeredModels, fetch: fetchModels, onSelect: onSelectModel)
                    .layoutPriority(1)
            }
            .font(.caption)
            .padding(.top, 4)
            HStack(spacing: 10) {
                NodeConnectivityLine(state: content.connectivity, isBusy: content.isBusy) { onTest?() }
                NodeBalanceLine(target: content.balance, topPadding: 4)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            if let onExpand {
                ProxyIconButton(systemImage: content.isExpanded ? "chevron.up" : "chevron.down",
                                help: content.isExpanded ? L("Hide details", "收起详情") : L("Show details", "查看详情"),
                                action: onExpand)
            }
            if let onTest {
                ProxyIconButton(systemImage: "bolt.horizontal.circle", help: L("Test connectivity", "测试连通性"),
                                isBusy: content.connectivity?.isTesting == true, action: onTest)
                    .disabled(content.isBusy || content.connectivity?.isTesting == true)
            }
            if let onEdit {
                ProxyIconButton(systemImage: "square.and.pencil", help: L("Edit", "编辑"), action: onEdit)
                    .disabled(content.isBusy)
            }
            ProxyRowMenu(items: menu)
            Toggle(content.toggleHelp, isOn: Binding(get: { content.isOn }, set: { if $0 != content.isOn { onToggle() } }))
                .labelsHidden()
                .toggleStyle(ProxyActivationToggleStyle(brandColor: content.tint, isBusy: content.isBusy))
                .disabled(content.isBusy || content.isToggleDisabled)
                .opacity(content.isToggleDisabled && !content.isOn ? 0.45 : 1)
                .help(content.toggleHelp)
                .padding(.leading, 8)
        }
        .fixedSize()
    }
}

/// 展开区的键值行，值可选中复制。
struct ProxyDetailGrid: View {
    let rows: [(label: String, value: String)]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
            ForEach(rows.indices, id: \.self) { index in
                GridRow {
                    Text(rows[index].label).foregroundStyle(.secondary)
                    Text(rows[index].value).textSelection(.enabled).lineLimit(1).truncationMode(.middle).help(rows[index].value)
                }
            }
        }
        .font(.caption)
    }
}

/// 协议在所有页面使用同一组简称，完整名称见详情。
enum ProxyProtocolName {
    static let chat = "Chat"
    static let responses = "Responses"
    static let anthropic = "Anthropic"
}

/// 列表副标题用的主机名，本机地址保留端口。
func proxyHostLabel(_ address: String) -> String {
    guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), let host = url.host else { return address }
    return url.port.map { "\(host):\($0)" } ?? host
}
