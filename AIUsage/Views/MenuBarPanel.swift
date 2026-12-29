import AppKit
import Combine
import SwiftUI

// MARK: - Menu Bar Panel · 尺寸与动效
// 面板的高度只有一个来源：当前页量出自己要多高，弹窗每次屏幕刷新向它走一步，不来回。
// 内容始终按窗口此刻的大小排版：顶栏贴着上沿，底栏贴着下沿，中间露出多少算多少。
// 不要让 NSHostingController 自己定弹窗尺寸：它会让窗口第一帧就跳到终点，里面的内容却还在动，
// 0.21.4 及以前切换客户端时，顶栏因此先飞出窗口再滑回来。
// 这个文件不引用应用里的其他类型，scripts/run_menu_bar_panel_regression.sh 会单独编译它。

@MainActor
enum PanelMotion {
    static var isReduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// 窗口高度和面板里的展开、收起共用这一条，两边同时走同时停。不带回弹，免得弹窗先长后短。
    static let spring = Spring(duration: 0.3, bounce: 0)
    static var resize: Animation? { isReduced ? nil : .spring(spring) }
    /// 选中块在客户端之间滑动。
    static var slide: Animation? { isReduced ? nil : .smooth(duration: 0.26) }
    /// 旧页先退，新页后到，两页的文字不会叠在一起。
    static let leave = Animation.easeOut(duration: 0.08)
    static let enter = Animation.easeOut(duration: 0.2).delay(0.05)
}

/// 决定面板多高。各页只管报自己的高度，只有正在看的那一页算数。
@MainActor
final class MenuBarPanelSizer: ObservableObject {
    @Published private(set) var height: CGFloat = 0
    /// 面板最高能到多少，由所在屏幕决定。
    var limit: CGFloat = 1_200
    /// 目标高度变了。
    var onChange: ((CGFloat) -> Void)?

    private var page: AnyHashable?
    private var chrome: CGFloat = 0
    private var pages: [AnyHashable: CGFloat] = [:]

    /// chrome：顶栏加底栏的高度。
    func show(_ page: AnyHashable, chrome: CGFloat) {
        self.page = page
        self.chrome = chrome
        settle()
    }

    func measured(_ page: AnyHashable, _ height: CGFloat) {
        pages[page] = height
        if page == self.page { settle() }
    }

    private func settle() {
        // 新页还没量好时保持原样，量好的那一刻再动，不会先缩成一条。
        guard let page, let content = pages[page], content > 0 else { return }
        let next = min(limit, chrome + content)
        guard abs(next - height) > 0.25 else { return }
        height = next
        onChange?(next)
    }
}

struct MenuBarMeasuredPage: ViewModifier {
    let page: AnyHashable
    let sizer: MenuBarPanelSizer

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sizer.measured(page, $0) }
    }
}

/// 占满窗口、贴着上沿。单独渲染面板时（没有窗口定高度）用量好的高度。
struct MenuBarPanelFill: ViewModifier {
    @ObservedObject var sizer: MenuBarPanelSizer

    func body(content: Content) -> some View {
        content.frame(idealHeight: sizer.height > 0 ? sizer.height : nil, maxHeight: .infinity, alignment: .top)
    }
}

/// 一个会走向目标的数值。中途改目标时从当前位置、带着当前速度继续，连点几下也不会顿。
struct PanelGlide {
    private(set) var value: CGFloat
    private(set) var target: CGFloat
    private var origin: CGFloat
    private var pace: CGFloat = 0
    private var start: TimeInterval?

    init(at value: CGFloat) { self.value = value; target = value; origin = value }

    var isDone: Bool { value == target }

    mutating func jump(to next: CGFloat) { self = PanelGlide(at: next) }

    mutating func head(to next: CGFloat, now: TimeInterval) {
        pace = start.map { PanelMotion.spring.velocity(fromValue: origin, toValue: target, initialVelocity: pace, time: max(0, now - $0)) } ?? 0
        origin = value
        target = next
        start = nil
    }

    /// 从第一帧开始计时：点击那一下要现建页面，这段时间不能算进动画里。
    mutating func step(from now: TimeInterval, to next: TimeInterval) {
        guard !isDone else { return }
        let begun = start ?? now
        start = begun
        let time = max(0, next - begun)
        value = PanelMotion.spring.value(fromValue: origin, toValue: target, initialVelocity: pace, time: time)
        let speed = PanelMotion.spring.velocity(fromValue: origin, toValue: target, initialVelocity: pace, time: time)
        if abs(value - target) < 0.3, abs(speed) < 12 || time > 1 { jump(to: target) }
    }
}

// MARK: - Page transitions

extension AnyTransition {
    /// 从点击的方向滑进来一小段，离开时原地淡出。
    @MainActor
    static func menuBarPage(forward: Bool) -> AnyTransition {
        let shift: CGFloat = PanelMotion.isReduced ? 0 : forward ? 14 : -14
        return .asymmetric(insertion: .offset(x: shift).combined(with: .opacity).animation(PanelMotion.enter),
                           removal: .opacity.animation(PanelMotion.leave))
    }
}

/// 总览一直留着，返回时不用重建整个账号列表，滚动位置和展开的账号也还在。
struct MenuBarKeptPage: ViewModifier {
    let isCurrent: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isCurrent ? 1 : 0)
            .offset(x: isCurrent || PanelMotion.isReduced ? 0 : -14)
            .animation(isCurrent ? PanelMotion.enter : PanelMotion.leave, value: isCurrent)
            .allowsHitTesting(isCurrent)
            .accessibilityHidden(!isCurrent)
    }
}

/// 可展开的一段：里面的内容跟着标题一起移动，收起时从下沿收进去，不和下面的内容叠在一起。
struct PanelReveal: ViewModifier {
    func body(content: Content) -> some View { content.clipped().geometryGroup() }
}

// MARK: - Fitting scroll view

/// 高度跟着内容走，超过上限或者放不下时才滚动。
/// 一次排版就得出高度，不靠量完再改：那样每次出现都会先是一条线，再撑开。
struct FittingScrollView<Content: View>: View {
    var maxHeight: CGFloat = .infinity
    @ViewBuilder let content: () -> Content

    var body: some View {
        FittingHeight(maxHeight: maxHeight) {
            ScrollView { content() }.scrollBounceBehavior(.basedOnSize)
        }
    }
}

private struct FittingHeight: Layout {
    let maxHeight: CGFloat
    /// 再挤也留出两三行，不然就没法滚动了。
    private let minHeight: CGFloat = 96

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let scroll = subviews.first else { return .zero }
        let natural = scroll.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let room = max(minHeight, proposal.height ?? .infinity)
        return CGSize(width: proposal.width ?? natural.width, height: min(natural.height, maxHeight, room))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

// MARK: - Popover

/// 菜单栏图标下面的弹窗。
@MainActor
final class MenuBarPopover: NSObject, NSPopoverDelegate {
    private var popover: NSPopover?
    private var width: CGFloat = 0
    private var glide = PanelGlide(at: 0)
    private var link: CADisplayLink?

    var isShown: Bool { popover?.isShown == true }
    var contentView: NSView? { popover?.contentViewController?.view }

    func close() { popover?.performClose(nil) }

    func show(from anchor: NSView, width: CGFloat, behavior: NSPopover.Behavior = .transient, @ViewBuilder content: (MenuBarPanelSizer) -> some View) {
        let sizer = MenuBarPanelSizer()
        sizer.limit = Self.room(below: anchor)
        let host = NSHostingController(rootView: content(sizer))
        host.sizingOptions = []

        let popover = NSPopover()
        popover.behavior = behavior
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = host
        self.popover = popover
        self.width = width
        jump(to: min(620, sizer.limit))

        // 先排好版再显示，一出现就是对的高度；之后的变化才走动画。
        sizer.onChange = { [weak self] in self?.jump(to: $0) }
        host.view.layoutSubtreeIfNeeded()
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        host.view.layoutSubtreeIfNeeded()
        sizer.onChange = { [weak self] in self?.head(to: $0) }
    }

    /// 图标下沿到屏幕可用区域底部能放多高。超出去系统会把弹窗往上推，底栏也会掉到屏幕外。
    private static func room(below anchor: NSView) -> CGFloat {
        guard let window = anchor.window, let screen = window.screen ?? NSScreen.main else { return 700 }
        let bottom = window.convertToScreen(anchor.convert(anchor.bounds, to: nil)).minY
        // 箭头和弹窗边缘约占 26 点，再留一点空。
        return max(360, min(bottom, screen.visibleFrame.maxY) - screen.visibleFrame.minY - 34)
    }

    // MARK: Height

    private func jump(to height: CGFloat) {
        stop()
        glide.jump(to: height)
        resize()
    }

    private func head(to height: CGFloat) {
        guard !PanelMotion.isReduced, let view = contentView, view.window != nil else { return jump(to: height) }
        glide.head(to: height, now: CACurrentMediaTime())
        // 息屏或合盖时收不到刷新回调，到点直接到位。
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(land), object: nil)
        perform(#selector(land), with: nil, afterDelay: 1)
        guard link == nil else { return }
        let link = view.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        glide.step(from: link.timestamp, to: link.targetTimestamp)
        resize()
        if glide.isDone { stop() }
    }

    @objc private func land() { jump(to: glide.target) }

    private func stop() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(land), object: nil)
        link?.invalidate()
        link = nil
    }

    private func resize() {
        guard let popover, glide.value > 0 else { return }
        let scale = contentView?.window?.backingScaleFactor ?? 2
        let size = NSSize(width: width, height: (glide.value * scale).rounded() / scale)
        guard popover.contentSize != size else { return }
        // 这里已经是逐帧的高度，不要系统再补一层自己的动画。
        let animates = popover.animates
        popover.animates = false
        popover.contentSize = size
        popover.animates = animates
    }

    /// 关掉就释放内容：否则它会一直留在内存里，跟着每次额度刷新重新计算布局。
    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover else { return }
        closed.contentViewController = nil
        if closed === popover { stop(); popover = nil }
    }
}
