import SwiftUI
import UIKit

/// 上下翻页。用系统的分页滚动，手感和系统一致；只留当前页和前后各一页，尺寸变化时停在原来那条上。
struct Pager: UIViewRepresentable {
    let stage: Stage
    let items: [Aweme]
    func makeUIView(context: Context) -> PagerView { PagerView(stage) }
    func updateUIView(_ v: PagerView, context: Context) { v.sync(items) }
    static func dismantleUIView(_ v: PagerView, coordinator: ()) { v.close() }
}

final class PagerView: UIScrollView, UIScrollViewDelegate {
    private unowned let stage: Stage
    private var items: [Aweme] = []
    private var hosts: [String: UIHostingController<VideoPage>] = [:]
    private var size = CGSize.zero
    private var resizing = false
    private(set) var page = 0

    init(_ s: Stage) {
        stage = s
        super.init(frame: .zero)
        delegate = self
        isPagingEnabled = true
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        scrollsToTop = false
        backgroundColor = .black
        accessibilityIdentifier = "feed"
        page = s.page
        s.pager = self
    }
    required init?(coder: NSCoder) { fatalError() }

    func close() { delegate = nil; hosts.values.forEach(drop); hosts = [:] }

    func sync(_ new: [Aweme]) {
        guard new.count != items.count || new.first?.id != items.first?.id else { return }
        let restart = new.isEmpty || (!items.isEmpty && new.first?.id != items.first?.id)
        items = new
        page = restart ? 0 : min(page, new.count - 1)
        place()
        build()
        // 正在更新界面，页码等这一轮过了再报
        if restart { Task { self.settle() } }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != size { size = bounds.size; place(); build() }
    }

    private func place() {
        guard size.height > 0 else { return }
        resizing = true
        contentSize = CGSize(width: size.width, height: size.height * CGFloat(items.count))
        contentOffset = CGPoint(x: 0, y: size.height * CGFloat(page))
        for (i, a) in items.enumerated() { hosts[a.id]?.view.frame = frame(i) }
        resizing = false
    }
    private func frame(_ i: Int) -> CGRect { CGRect(x: 0, y: size.height * CGFloat(i), width: size.width, height: size.height) }

    private func build() {
        guard size.height > 0 else { return }
        let near = items.indices.filter { abs($0 - page) <= 1 }
        let keep = Set(near.map { items[$0].id })
        for id in hosts.keys where !keep.contains(id) { hosts.removeValue(forKey: id).map(drop) }
        near.forEach(ensure)
    }
    private func ensure(_ i: Int) {
        guard items.indices.contains(i), hosts[items[i].id] == nil else { return }
        let h = UIHostingController(rootView: VideoPage(a: items[i], stage: stage))
        h.safeAreaRegions = []
        h.view.backgroundColor = .clear
        h.view.frame = frame(i)
        let parent = sequence(first: self as UIResponder, next: \.next).lazy.compactMap { $0 as? UIViewController }.first
        parent?.addChild(h)
        addSubview(h.view)
        if parent != nil { h.didMove(toParent: parent) }
        hosts[items[i].id] = h
    }
    private func drop(_ h: UIHostingController<VideoPage>) {
        h.willMove(toParent: nil); h.view.removeFromSuperview(); h.removeFromParent()
    }

    /// 自动翻到某一条；手指正按着就不翻
    func go(_ i: Int) -> Bool {
        guard items.indices.contains(i), !isTracking, !isDragging, !isDecelerating, size.height > 0 else { return false }
        ensure(i)
        setContentOffset(CGPoint(x: 0, y: size.height * CGFloat(i)), animated: true)
        return true
    }

    func scrollViewDidScroll(_ s: UIScrollView) {
        guard !resizing, size.height > 0, !items.isEmpty else { return }
        let at = contentOffset.y / size.height
        ensure(Int(at.rounded(.down))); ensure(Int(at.rounded(.up)))
        // 划过一半就让新的这条开始放
        let p = min(max(0, Int(at.rounded())), items.count - 1)
        if p != page { page = p; stage.page = p }
    }
    func scrollViewDidEndDecelerating(_ s: UIScrollView) { settle() }
    func scrollViewDidEndScrollingAnimation(_ s: UIScrollView) { settle() }
    func scrollViewDidEndDragging(_ s: UIScrollView, willDecelerate: Bool) { if !willDecelerate { settle() } }

    private func settle() { build(); stage.settled(page) }
}

/// 视频上的手势：单击、双击、长按、横划。只有明显横着划才接管，竖着划留给翻页。
struct Gestures: UIViewRepresentable {
    var tap: () -> Void
    var double: (CGPoint) -> Void
    var press: (Bool) -> Void
    var pan: (UIGestureRecognizer.State, CGFloat, CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIView {
        let v = UIView(), c = context.coordinator
        let two = UITapGestureRecognizer(target: c, action: #selector(Coordinator.double(_:)))
        two.numberOfTapsRequired = 2
        let one = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tap(_:)))
        one.require(toFail: two)
        let long = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.press(_:)))
        long.minimumPressDuration = 0.35
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = c
        [two, one, long, pan].forEach(v.addGestureRecognizer)
        v.isAccessibilityElement = true
        v.accessibilityIdentifier = "video"
        v.accessibilityLabel = "视频画面，点一下暂停或播放"
        return v
    }
    func updateUIView(_ v: UIView, context: Context) { context.coordinator.g = self }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var g: Gestures
        init(_ g: Gestures) { self.g = g }
        @objc func tap(_ r: UITapGestureRecognizer) { g.tap() }
        @objc func double(_ r: UITapGestureRecognizer) { g.double(r.location(in: r.view)) }
        @objc func press(_ r: UILongPressGestureRecognizer) {
            if r.state == .began { g.press(true) } else if r.state != .changed { g.press(false) }
        }
        @objc func pan(_ r: UIPanGestureRecognizer) { g.pan(r.state, r.translation(in: r.view).x, r.velocity(in: r.view).x) }
        func gestureRecognizerShouldBegin(_ r: UIGestureRecognizer) -> Bool {
            guard let p = r as? UIPanGestureRecognizer else { return true }
            let v = p.velocity(in: p.view)
            return abs(v.x) > abs(v.y) * 1.4
        }
    }
}
