import AppKit
import SwiftUI

/// 表示「正在进行」的呼吸圆点。动画交给 Core Animation，在系统的渲染进程里运行。
/// 不要改成 SwiftUI 的 `repeatForever`：那会让整个窗口每帧重新布局，实测一个圆点就能占满主线程。
struct PulsingDot: NSViewRepresentable {
    let color: Color
    var isPulsing = true

    func makeNSView(context: Context) -> DotView { DotView() }

    func updateNSView(_ view: DotView, context: Context) {
        view.update(color: NSColor(color).cgColor, isPulsing: isPulsing)
    }

    final class DotView: NSView {
        private let dot = CALayer()
        private var isPulsing = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.addSublayer(dot)
            setAccessibilityHidden(true)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dot.frame = bounds
            dot.cornerRadius = min(bounds.width, bounds.height) / 2
            CATransaction.commit()
        }

        /// 窗口被移走再放回时，系统会清掉图层上的动画。
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyPulse()
        }

        func update(color: CGColor, isPulsing: Bool) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dot.backgroundColor = color
            CATransaction.commit()
            guard self.isPulsing != isPulsing else { return }
            self.isPulsing = isPulsing
            applyPulse()
        }

        private func applyPulse() {
            guard isPulsing, window != nil else { dot.removeAnimation(forKey: "pulse"); return }
            guard dot.animation(forKey: "pulse") == nil else { return }
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.3
            pulse.duration = 0.9
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            pulse.isRemovedOnCompletion = false
            dot.add(pulse, forKey: "pulse")
        }
    }
}
