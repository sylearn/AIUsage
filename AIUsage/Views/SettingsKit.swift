import AppKit
import SwiftUI

// MARK: - Settings Kit
// 设置页和 CPA 网关设置共用：分组、行、输入框和复制按钮。
// 一行只讲一件事：左边是名称和一句说明，右边是控件。

/// 一组设置：标题在外，内容放在同一块面板里。
struct SettingsGroup<Content: View, Accessory: View>: View {
    let title: String
    var note: String?
    @ViewBuilder let content: () -> Content
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: AppSpace.s) {
                Text(title).font(AppFont.bodyStrong).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                accessory()
            }
            // 有没有按钮都一样高，并排的两栏才能对齐。
            .padding(.horizontal, 4).frame(minHeight: 26)
            // 每行底部都有分隔线，最后一条藏到面板外。
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.bottom, -1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous))
                .appPanel()
            if let note {
                Text(note).font(AppFont.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            }
        }
    }
}

extension SettingsGroup where Accessory == EmptyView {
    init(_ title: String, note: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, note: note, content: content, accessory: { EmptyView() })
    }
}

struct SettingsRow<Control: View>: View {
    let title: String
    var note: String?
    var noteTint: Color?
    var icon: AnyView?
    @ViewBuilder let control: () -> Control

    init(_ title: String, note: String? = nil, noteTint: Color? = nil, icon: AnyView? = nil, @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.note = note
        self.noteTint = noteTint
        self.icon = icon
        self.control = control
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppSpace.m) {
                if let icon { icon.frame(width: 20) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(AppFont.body)
                    if let note {
                        Text(note).font(AppFont.note).foregroundStyle(noteTint ?? .secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: 460, alignment: .leading)
                Spacer(minLength: AppSpace.m)
                control().layoutPriority(1)
            }
            .padding(.horizontal, 16).padding(.vertical, note == nil ? 7 : 10).frame(minHeight: 44)
            Divider().padding(.leading, icon == nil ? 16 : 48)
        }
        .modifier(SettingsAnchor(title: title))
    }
}

/// 让搜索能滚动到这一行，并短暂标出来。
struct SettingsAnchor: ViewModifier {
    let title: String
    @Environment(\.settingsHighlight) private var highlight
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.background(highlight == title ? AppSurface.selection(scheme) : .clear).id(title)
    }
}

/// 开关行：点标题也能切换。
struct SettingsToggle: View {
    let title: String
    var note: String?
    var noteTint: Color?
    var icon: AnyView?
    @Binding var isOn: Bool

    init(_ title: String, note: String? = nil, noteTint: Color? = nil, icon: AnyView? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.note = note
        self.noteTint = noteTint
        self.icon = icon
        _isOn = isOn
    }

    var body: some View {
        SettingsRow(title, note: note, noteTint: noteTint, icon: icon) {
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .contentShape(Rectangle())
        .onTapGesture { isOn.toggle() }
    }
}

/// 占满整行的自定义内容。
struct SettingsBlock<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            content().frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 12)
            Divider().padding(.leading, 16)
        }
    }
}

/// 下拉选择，右对齐。
struct SettingsMenu<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, title: String)]

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(options, id: \.value) { Text($0.title).tag($0.value) }
        }
        .labelsHidden().pickerStyle(.menu).fixedSize()
    }
}

// MARK: - Fields

/// 单行输入框。按回车、离开输入框或离开页面时提交：点按钮不会让输入框失去焦点，只等失焦会丢输入。
struct AppField: View {
    let prompt: String
    @Binding var text: String
    var width: CGFloat?
    var isMonospaced = false
    var isSecure = false
    var alignment = TextAlignment.leading
    var isInvalid = false
    var onCommit: () -> Void = {}
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
        Group { if isSecure { SecureField(prompt, text: $text) } else { TextField(prompt, text: $text) } }
            .textFieldStyle(.plain)
            .font(isMonospaced ? .system(size: 12, design: .monospaced) : AppFont.body)
            .multilineTextAlignment(alignment).lineLimit(1)
            .focused($focused)
            .onSubmit(onCommit)
            .onChange(of: focused) { if !focused { onCommit() } }
            .onDisappear(perform: onCommit)
            .padding(.horizontal, 9).frame(width: width, height: 28).frame(maxWidth: width == nil ? .infinity : nil)
            .background(AppSurface.page(scheme), in: shape)
            .overlay(shape.strokeBorder(isInvalid ? AppSignal.short : focused ? AppAccent.control(scheme).opacity(0.7) : AppStroke.card(scheme)).allowsHitTesting(false))
    }
}

/// 整数输入框：停下来就生效，不用按回车；超出范围或不是数字时，离开后恢复成有效值。
struct AppNumberField: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    var width: CGFloat = 76
    var label = ""
    @State private var text = ""

    var body: some View {
        AppField(prompt: "\(value)", text: $text, width: width, alignment: .trailing, onCommit: commit)
            .monospacedDigit()
            .accessibilityLabel(label)
            .onAppear { text = "\(value)" }
            .onChange(of: value) { if Int(text) != value { text = "\(value)" } }
            .task(id: text) {
                guard let number = Int(text), number != value, range.contains(number) else { return }
                try? await Task.sleep(for: .milliseconds(700))
                if !Task.isCancelled { value = number }
            }
    }

    private func commit() {
        if let number = Int(text.trimmingCharacters(in: .whitespaces)) {
            let next = min(max(number, range.lowerBound), range.upperBound)
            if next != value { value = next }
        }
        text = "\(value)"
    }
}

// MARK: - Copy

@MainActor enum AppPasteboard {
    /// 密钥复制后一分钟自动从剪贴板清掉，期间复制了别的内容就不动。
    static func copy(_ value: String, isSecret: Bool = false) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        guard isSecret else { return }
        Task {
            try? await Task.sleep(for: .seconds(60))
            guard NSPasteboard.general.string(forType: .string) == value else { return }
            NSPasteboard.general.clearContents()
        }
    }
}

/// 复制按钮，复制后短暂显示对勾。
struct AppCopyButton: View {
    let value: String
    var title: String?
    var help = L("Copy", "复制")
    var isSecret = false
    var kind = AppButtonStyle.Kind.quiet
    var onCopy: () -> Void = {}
    @State private var copied = false

    var body: some View {
        Button {
            AppPasteboard.copy(value, isSecret: isSecret)
            onCopy()
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.4))
                copied = false
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 12, weight: .medium)).frame(width: 14)
                if let title { Text(copied ? L("Copied", "已复制") : title) }
            }
        }
        .buttonStyle(AppButtonStyle(kind: kind, isCompact: true))
        .help(copied ? L("Copied", "已复制") : help)
        .accessibilityLabel(copied ? L("Copied", "已复制") : help)
    }
}
