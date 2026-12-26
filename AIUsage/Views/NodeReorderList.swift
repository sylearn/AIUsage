import AppKit
import Combine
import SwiftUI

// MARK: - Node Reorder List
// 手势驱动的「拖拽实时让位」列表，代理节点、Codex 账号与 API 提供商共用。
// 行内容自行摆放 NodeDragHandle；松手后把新顺序一次性交给调用方持久化。

/// 拖拽状态。手柄只持有这个引用，行视图被 Equatable 跳过重绘时回调依然有效。
@MainActor
final class NodeReorderModel: ObservableObject {
    @Published fileprivate(set) var draggingID: String?
    @Published fileprivate(set) var translation: CGFloat = 0
    @Published fileprivate(set) var dropCount = 0
    fileprivate var heights: [String: CGFloat] = [:]

    fileprivate func drag(_ id: String, by offset: CGFloat) {
        if draggingID != id { draggingID = id }
        translation = offset
    }

    fileprivate func drop() { dropCount += 1 }

    fileprivate func reset() {
        draggingID = nil
        translation = 0
        heights.removeAll()
    }
}

struct NodeDragHandle: View {
    let id: String
    let model: NodeReorderModel
    let isEnabled: Bool

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.quaternary)
            .frame(width: 14, height: 30)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0)
            .onHover { hovering in
                guard isEnabled else { return }
                // set 不入栈：视图在悬停中消失时，不会残留抓手光标。
                (hovering ? NSCursor.openHand : NSCursor.arrow).set()
            }
            .gesture(
                // 被拖行自身在位移，局部坐标会随行移动产生抖动，必须用全局坐标。
                DragGesture(minimumDistance: 3, coordinateSpace: .global)
                    .onChanged { model.drag(id, by: $0.translation.height) }
                    .onEnded { _ in model.drop() },
                including: isEnabled ? .all : .none
            )
            .help(isEnabled ? L("Drag to reorder", "拖动可排序") : "")
            .accessibilityHidden(true)
    }
}

struct NodeReorderList<Item: Identifiable, Row: View>: View where Item.ID == String {
    let items: [Item]
    var spacing: CGFloat = 8
    /// 筛选或搜索时应关闭，避免用部分列表重写整表顺序。
    var isEnabled = true
    var onBegin: () -> Void = {}
    /// 参数为完整的新顺序与被移动的条目。
    let onReorder: (_ ids: [String], _ moved: String) -> Void
    @ViewBuilder let row: (Item, NodeDragHandle) -> Row

    @StateObject private var drag = NodeReorderModel()
    private let fallbackHeight: CGFloat = 60

    var body: some View {
        let ids = items.map(\.id)
        let source = drag.draggingID.flatMap(ids.firstIndex(of:))
        let target = source.map { landingIndex(ids: ids, source: $0) }
        LazyVStack(spacing: spacing) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let isDragging = drag.draggingID == item.id
                row(item, NodeDragHandle(id: item.id, model: drag, isEnabled: isEnabled && items.count > 1))
                    .background {
                        if drag.draggingID != nil {
                            GeometryReader { geo in
                                Color.clear.preference(key: NodeRowHeightKey.self, value: [item.id: geo.size.height])
                            }
                        }
                    }
                    .offset(y: offset(index: index, id: item.id, source: source, target: target))
                    .scaleEffect(isDragging ? 1.015 : 1)
                    .shadow(color: .black.opacity(isDragging ? 0.2 : 0), radius: isDragging ? 9 : 0, y: isDragging ? 5 : 0)
                    .zIndex(isDragging ? 1 : 0)
                    .animation(.interactiveSpring(response: 0.28, dampingFraction: 0.82), value: target)
                    .animation(.interactiveSpring(response: 0.30, dampingFraction: 0.85), value: drag.draggingID)
                    .accessibilityAction(named: L("Move up", "上移")) { step(item.id, by: -1) }
                    .accessibilityAction(named: L("Move down", "下移")) { step(item.id, by: 1) }
            }
        }
        .onPreferenceChange(NodeRowHeightKey.self) { heights in
            guard drag.draggingID != nil else { return }
            drag.heights = heights
        }
        .onChange(of: drag.draggingID) { _, id in
            if id != nil { onBegin() }
        }
        .onChange(of: drag.dropCount) { commit() }
    }

    private func height(_ id: String) -> CGFloat { drag.heights[id] ?? fallbackHeight }

    /// 被拖行中心越过相邻行中心时换位，支持不同高度的行。
    private func landingIndex(ids: [String], source: Int) -> Int {
        var centers: [CGFloat] = []
        var top: CGFloat = 0
        for id in ids {
            centers.append(top + height(id) / 2)
            top += height(id) + spacing
        }
        let center = centers[source] + drag.translation
        var target = source
        while target < ids.count - 1, center > centers[target + 1] { target += 1 }
        while target > 0, center < centers[target - 1] { target -= 1 }
        return target
    }

    private func offset(index: Int, id: String, source: Int?, target: Int?) -> CGFloat {
        guard let dragged = drag.draggingID else { return 0 }
        if id == dragged { return drag.translation }
        guard let source, let target else { return 0 }
        let stride = height(dragged) + spacing
        if target > source, index > source, index <= target { return -stride }
        if target < source, index >= target, index < source { return stride }
        return 0
    }

    private func commit() {
        defer { drag.reset() }
        let ids = items.map(\.id)
        guard let id = drag.draggingID, let source = ids.firstIndex(of: id) else { return }
        move(id, from: source, to: landingIndex(ids: ids, source: source), in: ids)
    }

    private func step(_ id: String, by delta: Int) {
        let ids = items.map(\.id)
        guard isEnabled, let source = ids.firstIndex(of: id) else { return }
        move(id, from: source, to: source + delta, in: ids)
    }

    private func move(_ id: String, from source: Int, to target: Int, in ids: [String]) {
        guard target != source, ids.indices.contains(target) else { return }
        var order = ids
        order.remove(at: source)
        order.insert(id, at: target)
        withAnimation(.interactiveSpring(response: 0.32, dampingFraction: 0.85)) { onReorder(order, id) }
    }
}

private struct NodeRowHeightKey: PreferenceKey {
    static let defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}
