import AVFoundation
import Observation
import SwiftUI

enum StageMenu { case translate, display, enhance }

/// 播放页共用的状态
@MainActor @Observable
final class Stage {
    let feed: VideoFeed
    let hub = PlayerHub()
    let store = CommentStore()
    var speed: Float = 1
    /// 清屏：只留画面
    var clean = false
    /// 用户自己按的暂停
    var paused = false
    /// 设置小窗开着：先别连播，不然窗口跟着这条视频一起没了
    var menu: StageMenu?
    var typing = false
    var active = false
    var page = 0
    /// 划到哪条停稳了。换评论、备后面的数据等停稳再做，划动途中只管动画
    var landed = 0
    /// 画面里要让开的边
    var insets = EdgeInsets()
    /// 竖屏开着评论：画面只剩上面一条，按钮都收起来
    var mini = false
    @ObservationIgnored weak var pager: PagerView?
    /// 放完了、正翻去下一条的那条
    @ObservationIgnored private var leaving: String?
    @ObservationIgnored private var interrupted = false

    init(_ f: VideoFeed) {
        feed = f
        page = min(f.index, max(0, f.items.count - 1))
        landed = page
    }

    func item(_ i: Int) -> Aweme? { feed.items.indices.contains(i) ? feed.items[i] : nil }
    var current: Aweme? { item(page) }
    var spot: Aweme? { item(landed) ?? current }
    var running: Bool { active && app.nav.foreground && !paused }
    /// 正在写评论或看图时先不换视频，当前这条循环
    var hold: Bool {
        typing || menu != nil || app.nav.image != nil || spot.map { !store.of($0).draft.trimmingCharacters(in: .whitespaces).isEmpty } == true
    }

    /// 换到新的一条
    func enter() {
        feed.index = page
        paused = false; interrupted = false
        guard let a = current else { return }
        let s = hub.slot(a)
        if let r = feed.resume { if r.id == a.id { s.seek(r.at) }; feed.resume = nil }
        s.onEnded = { [weak self] in if !a.isGallery { self?.advance(a) } }
        Log.note("now page=\(page) id=\(a.id) \(a.isGallery ? "图文" : a.gears.first.map { "\($0.res)P" } ?? "默认")")
    }

    /// 这条放完了
    func advance(_ a: Aweme) {
        guard let from = feed.items.firstIndex(of: a), from == page else { return }
        guard let next = nextPage(from: from, last: feed.items.count - 1, autoNext: app.prefs.autoNext, hold: hold), pager?.go(next) == true else {
            hub.slots[a.id]?.replay(); return
        }
        leaving = a.id
    }

    func settled(_ p: Int) {
        if page != p { page = p }
        if landed != p { landed = p }
        // 翻页被手指打断又回到这条：接着放，别停在最后一帧
        if let l = leaving, l == current?.id { hub.slots[l]?.replay() }
        leaving = nil
    }

    /// 停稳后：前后各留一条播放器，再后一条也先备着开头
    func prepare() async {
        guard let a = spot else { hub.retain([]); return }
        guard landed == page else { return }
        hub.retain(Set([item(landed - 1), a, item(landed + 1), item(landed + 2)].compactMap { $0?.id }))
        hub.rewind(a.id)
        if landed >= feed.items.count - 4 { feed.more() }
        // 先让当前条起播，再给后面的备数据
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        if let n = item(landed + 1) { hub.slot(n) }
        try? await Task.sleep(for: .seconds(2))
        guard !Task.isCancelled else { return }
        if let n = item(landed + 2), !n.isGallery { hub.slot(n) }
    }

    func apply() {
        hub.activate(current?.id, running)
        if let a = current { hub.slots[a.id]?.speed(speed) }
        UIApplication.shared.isIdleTimerDisabled = running
    }

    /// 快放完时先把下一条的评论拉好，连播过去马上就有
    func prefetchComments() async {
        guard app.prefs.commentsOpen, app.prefs.autoNext, let a = spot else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard let s = hub.slots[a.id], s.duration > 0, s.duration - s.position < 4, !hold, let n = item(landed + 1) else { continue }
            let t = store.of(n)
            if !t.loaded { t.more() }
            return
        }
    }

    /// 来电、别的 App 抢声音、拔耳机
    func interruption(_ n: Notification) {
        guard active, let i = n.userInfo else { return }
        if let raw = i[AVAudioSessionInterruptionTypeKey] as? UInt, let t = AVAudioSession.InterruptionType(rawValue: raw) {
            if t == .began, !paused { paused = true; interrupted = true }
            else if t == .ended, interrupted, AVAudioSession.InterruptionOptions(rawValue: i[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0).contains(.shouldResume) { paused = false; interrupted = false }
        } else if let raw = i[AVAudioSessionRouteChangeReasonKey] as? UInt, raw == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { paused = true }
    }

    func close() {
        if let a = item(feed.index), let s = hub.slots[a.id] { feed.resume = (a.id, s.position) }
        hub.releaseAll()
        if active { UIApplication.shared.isIdleTimerDisabled = false }
    }
}

/**
 上下刷的视频 + 评论栏。推荐、关注、搜索和主页里点开的视频都用它。
 - 横屏、iPad：评论在右侧展开，视频让出宽度继续放；手机竖屏：评论在下面，视频缩到上面。
 - 评论栏开着照样连播、照样能划；评论区始终属于当前这条视频。
 */
struct StageView: View {
    let active: Bool
    let insets: EdgeInsets
    let back: Bool
    @State private var stage: Stage
    @State private var dragWidth: CGFloat?
    @State private var pull: CGFloat = 0

    init(feed: VideoFeed, active: Bool, insets: EdgeInsets, back: Bool = false) {
        self.active = active; self.insets = insets; self.back = back
        _stage = State(initialValue: Stage(feed))
    }

    private struct Run: Equatable { let id: String?, on: Bool, speed: Float }
    private struct Land: Equatable { let id: String?, count: Int }
    private struct Talk: Equatable { let id: String?, open: Bool }

    var body: some View {
        GeometryReader { g in
            let prefs = app.prefs, side = g.size.width >= 600, open = prefs.commentsOpen && stage.current != nil
            let limit = max(280, g.size.width * 0.5)
            let width = min(max(dragWidth ?? (prefs.panelWidth > 0 ? CGFloat(prefs.panelWidth) : min(max(g.size.width * 0.36, 300), 430)), 260), limit)
            let height = (g.size.height * 0.62).rounded()
            let panel = side ? CGSize(width: width, height: g.size.height) : CGSize(width: g.size.width, height: height)
            let video = side ? CGSize(width: g.size.width - (open ? width : 0), height: g.size.height)
                : CGSize(width: g.size.width, height: g.size.height - (open ? height - pull : 0))
            ZStack(alignment: .topLeading) {
                Pager(stage: stage, items: stage.feed.items).frame(width: video.width, height: video.height).clipped()
                if stage.feed.items.isEmpty {
                    Group { if let e = stage.feed.error { Problem(error: e) { stage.feed.more() } } else { Busy() } }.frame(width: video.width, height: video.height)
                }
                if let a = stage.spot, open {
                    CommentPanel(aweme: a, thread: stage.store.of(a), stage: stage, bottom: side ? insets.bottom : 0) { d in
                        // 竖屏时往下拖标题栏，评论栏跟着手指收下去
                        guard !side else { return }
                        switch d {
                        case .moved(let y): pull = min(max(0, y), height)
                        case .ended(let y):
                            withAnimation(.smooth(duration: 0.3)) { if y > height * 0.25 { prefs.commentsOpen = false }; pull = 0 }
                        }
                    }
                    .padding(.top, side ? insets.top : 0).padding(.trailing, side ? insets.trailing : 0)
                    .frame(width: panel.width, height: panel.height).background(Color.panel)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: side ? 0 : 14, topTrailingRadius: side ? 0 : 14))
                    .overlay(alignment: .leading) { if side { handle(width, limit) } }
                    .offset(x: g.size.width - panel.width, y: g.size.height - panel.height + (side ? 0 : pull))
                    .transition(.move(edge: side ? .trailing : .bottom))
                }
                if let m = stage.menu { menu(m, video) }
                if back {
                    Button { app.nav.back() } label: { Image(systemName: "chevron.left").font(.system(size: 20, weight: .semibold)).frame(width: 44, height: 44).shadow(color: .black.opacity(0.5), radius: 3) }
                        .buttonStyle(Tappable()).padding(.top, insets.top).padding(.leading, insets.leading + 4).accessibilityLabel("返回").accessibilityIdentifier("back")
                }
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
            .animation(.smooth(duration: 0.32), value: open)
            .onChange(of: inner(side, open), initial: true) { _, v in stage.insets = v }
            .onChange(of: !side && open, initial: true) { _, v in withAnimation(.smooth(duration: 0.2)) { stage.mini = v } }
        }
        .background(Color.black)
        .onChange(of: active, initial: true) { stage.active = active }
        .onChange(of: stage.current?.id, initial: true) { stage.enter(); stage.apply() }
        .onChange(of: Run(id: stage.current?.id, on: stage.running, speed: stage.speed), initial: true) { stage.apply() }
        .task(id: Land(id: stage.spot?.id, count: stage.feed.items.count)) { await stage.prepare() }
        .task(id: Talk(id: stage.spot?.id, open: app.prefs.commentsOpen)) {
            guard app.prefs.commentsOpen, let a = stage.spot else { return }
            // 划得快时停下来的那条才去拉
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            let t = stage.store.of(a)
            if !t.loaded { t.more() }
            await stage.prefetchComments()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: RunLoop.main)) { stage.interruption($0) }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: RunLoop.main)) { stage.interruption($0) }
        .onDisappear { stage.close() }
    }

    private func inner(_ side: Bool, _ open: Bool) -> EdgeInsets {
        EdgeInsets(top: insets.top, leading: insets.leading, bottom: insets.bottom, trailing: side && open ? 0 : insets.trailing)
    }

    /// 左边缘可以拖，调评论栏宽度
    private func handle(_ width: CGFloat, _ limit: CGFloat) -> some View {
        Capsule().fill(.white.opacity(0.25)).frame(width: 3, height: 44).padding(.leading, 3).frame(width: 16, alignment: .leading).frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .onChanged { v in
                    let start = app.prefs.panelWidth > 0 ? CGFloat(app.prefs.panelWidth) : width
                    if dragWidth == nil { app.prefs.panelWidth = Int(start) }
                    dragWidth = min(max(start - v.translation.width, 260), limit)
                }
                .onEnded { _ in if let d = dragWidth { app.prefs.panelWidth = Int(d) }; dragWidth = nil })
    }

    /// 贴着下栏上方的小窗，边调边看效果
    private func menu(_ m: StageMenu, _ video: CGSize) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Color.black.opacity(0.001).onTapGesture { stage.menu = nil }.accessibilityLabel("关闭小窗").accessibilityIdentifier("closeMenu")
            VStack(alignment: .leading, spacing: 2) {
                switch m {
                case .translate: TranslateSettings(full: false)
                case .display: DisplayMenu()
                case .enhance: EnhanceSettings()
                }
            }
            .environment(\.compact, true)
            .padding(.horizontal, 14).padding(.vertical, 12).frame(width: min(304, video.width - 24))
            .background(Color.panel.opacity(0.94), in: RoundedRectangle(cornerRadius: 16)).overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.line))
            .padding(.trailing, 12 + stage.insets.trailing).padding(.bottom, 66 + stage.insets.bottom)
        }
        .frame(width: video.width, height: video.height)
    }
}
