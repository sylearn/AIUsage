import AppKit
import Combine
import SwiftUI

// 菜单栏面板的尺寸和动效，用真的弹窗跑一遍：
// 换页时窗口只朝一个方向走，顶栏不离开上沿，最后停在该有的高度；关掉之后内容要释放。
// 0.21.4 及以前窗口和内容各动各的，切换客户端时顶栏会先飞出窗口。

private enum Page: String, Hashable { case overview, short, tall, list }

@MainActor private final class Model: ObservableObject {
    @Published var page = Page.overview
    @Published var isOpen = false
    /// 顶栏上沿离窗口上沿的距离，每次变化都记下来。
    var barTops: [CGFloat] = []
}

private struct Panel: View {
    @ObservedObject var model: Model
    let sizer: MenuBarPanelSizer
    static let chrome: CGFloat = 70 + 42
    static let heights: [Page: CGFloat] = [.overview: 460, .short: 120, .tall: 300, .list: 200]

    var body: some View {
        VStack(spacing: 0) {
            Color.blue.frame(height: 70)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { model.barTops.append($0) }
            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    Color.gray.frame(height: 460)
                    if model.isOpen { Color.orange.frame(height: 80) }
                }
                .modifier(PanelReveal())
                .modifier(MenuBarMeasuredPage(page: Page.overview, sizer: sizer))
                .modifier(MenuBarKeptPage(isCurrent: model.page == .overview))
                if model.page != .overview {
                    Group {
                        if model.page == .list {
                            FittingScrollView(maxHeight: 200) { VStack(spacing: 0) { ForEach(0..<30, id: \.self) { Text("\($0)").frame(height: 20) } } }
                        } else {
                            FittingScrollView(maxHeight: 400) { Color.green.frame(height: Self.heights[model.page]) }
                        }
                    }
                    .modifier(MenuBarMeasuredPage(page: model.page, sizer: sizer))
                    .id(model.page)
                    .transition(.menuBarPage(forward: true))
                }
            }
            .frame(height: 900, alignment: .top)
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .clipped()
            Color.red.frame(height: 42)
        }
        .frame(width: 300)
        .modifier(MenuBarPanelFill(sizer: sizer))
        .onChange(of: model.page, initial: true) { sizer.show(model.page, chrome: Self.chrome) }
    }
}

private struct Weak { weak var view: NSView? }

/// 构建机可能开着「减弱动态效果」，测试自己决定开还是关。
@MainActor private func setReducedMotion(_ isReduced: Bool) {
    guard let getter = class_getInstanceMethod(NSWorkspace.self, #selector(getter: NSWorkspace.accessibilityDisplayShouldReduceMotion)) else { return }
    let value: @convention(block) (NSWorkspace) -> Bool = { _ in isReduced }
    method_setImplementation(getter, imp_implementationWithBlock(value))
}

@main @MainActor
struct MenuBarPanelRegression {
    static var failures = 0
    static func check(_ ok: Bool, _ what: String) {
        print(ok ? "PASS" : "FAIL", what)
        if !ok { failures += 1 }
    }

    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            glides()
            await popover()
            print(failures == 0 ? "Menu bar panel regression passed" : "\(failures) check(s) failed")
            exit(failures == 0 ? 0 : 1)
        }
        app.run()
    }

    static func isOneWay(_ heights: [CGFloat]) -> Bool {
        let steps = zip(heights.dropFirst(), heights).map { $0 - $1 }.filter { abs($0) > 0.01 }
        return steps.allSatisfy { $0 > 0 } || steps.allSatisfy { $0 < 0 }
    }

    static func glides() {
        for (from, to) in [(700.0, 440.0), (300, 780), (500, 499.5)] {
            var glide = PanelGlide(at: from), path = [CGFloat(from)], frame = 0.0
            glide.head(to: to, now: 0)
            while !glide.isDone, frame < 200 {
                glide.step(from: frame / 60, to: (frame + 1) / 60)
                path.append(glide.value)
                frame += 1
            }
            check(isOneWay(path) && path.last == to && frame < 40, "\(Int(from)) to \(Int(to)): no overshoot, \(path.count) frames")
        }
        var glide = PanelGlide(at: 700)
        glide.head(to: 440, now: 0)
        for frame in 0..<6 { glide.step(from: Double(frame) / 60, to: Double(frame + 1) / 60) }
        let before = glide.value
        glide.head(to: 300, now: 6.0 / 60)
        glide.step(from: 6.0 / 60, to: 7.0 / 60)
        check(before - glide.value > 8, "a new target mid-way keeps the speed")
        glide.head(to: 700, now: 7.0 / 60)
        for frame in 7..<60 { glide.step(from: Double(frame) / 60, to: Double(frame + 1) / 60) }
        check(glide.value == 700, "turning back ends at the new target")
    }

    static func popover() async {
        guard let screen = NSScreen.main else { return check(false, "no screen") }
        let isAwake = CGDisplayIsAsleep(CGMainDisplayID()) == 0
        if !isAwake { print("The display is asleep: only the final heights are checked") }
        print("Screen \(screen.visibleFrame.size), \(screen.maximumFramesPerSecond) Hz, reduced motion \(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)")
        setReducedMotion(false)
        let anchor = NSWindow(contentRect: NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.maxY - 22, width: 40, height: 22),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        anchor.isReleasedWhenClosed = false
        anchor.orderFrontRegardless()
        let model = Model(), panel = MenuBarPopover()
        var limit: CGFloat = 0
        panel.show(from: anchor.contentView!, width: 300, behavior: .applicationDefined) { sizer in
            let _ = limit = sizer.limit
            Panel(model: model, sizer: sizer)
        }
        guard let window = panel.contentView?.window else { return check(false, "the popover did not open") }

        var frames: [NSRect] = [window.frame]
        let token = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: nil) { _ in
            MainActor.assumeIsolated { frames.append(window.frame) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        func height() -> CGFloat { panel.contentView?.frame.height ?? 0 }
        func settle() async { try? await Task.sleep(for: .milliseconds(isAwake ? 700 : 1_300)) }

        await settle()
        // 屏幕小的机器上，面板到上限为止。
        func fitted(_ content: CGFloat) -> CGFloat { min(limit, content + Panel.chrome) }
        check(height() == fitted(460) && frames.count == 1, "opens at its final height (\(height())), then stays")

        func move(_ name: String, to expected: CGFloat, _ change: () -> Void) async {
            frames = [window.frame]
            model.barTops = []
            change()
            await settle()
            let heights = frames.map(\.height), tops = Set(frames.map { $0.maxY.rounded() })
            check(height() == fitted(expected), "\(name): ends at \(fitted(expected)) (\(height()))")
            check(isOneWay(heights) && tops.count == 1, "\(name): one direction, top edge fixed")
            check(model.barTops.allSatisfy { abs($0) < 0.5 }, "\(name): the bar never leaves the top \(model.barTops)")
            if isAwake, !PanelMotion.isReduced { check(heights.count > 6, "\(name): moves frame by frame (\(heights.count))") }
        }
        await move("overview to short", to: 120) { withAnimation(PanelMotion.resize) { model.page = .short } }
        await move("short to tall", to: 300) { withAnimation(PanelMotion.resize) { model.page = .tall } }
        await move("tall to a list at its limit", to: 200) { withAnimation(PanelMotion.resize) { model.page = .list } }
        await move("back to the overview", to: 460) { withAnimation(PanelMotion.resize) { model.page = .overview } }
        await move("open a section", to: 540) { withAnimation(PanelMotion.resize) { model.isOpen = true } }
        await move("close it", to: 460) { withAnimation(PanelMotion.resize) { model.isOpen = false } }

        for page in [Page.short, .tall, .list, .overview, .tall, .short, .overview, .list] {
            withAnimation(PanelMotion.resize) { model.page = page }
            try? await Task.sleep(for: .milliseconds(60))
        }
        await settle()
        check(height() == fitted(200), "eight quick clicks end at the last page (\(height()))")

        setReducedMotion(true)
        await move("reduced motion", to: 120) { withAnimation(PanelMotion.resize) { model.page = .short } }
        check(Set(frames.map(\.height)).count == 2, "reduced motion moves in one step")
        setReducedMotion(false)

        let content = Weak(view: panel.contentView)
        withAnimation(PanelMotion.resize) { model.page = .overview }
        try? await Task.sleep(for: .milliseconds(60))
        // 息屏时系统的淡出动画走不完，弹窗关不掉。
        guard isAwake else { return }
        panel.close()
        try? await Task.sleep(for: .seconds(1))
        check(!panel.isShown && content.view == nil, "closing half-way releases the content")
    }
}
