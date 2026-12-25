import AVFoundation
import Observation
import SwiftUI

/// 取视频要配上网页发的 tt_chain_token 才给下；只带这一项，登录信息不外带
@MainActor
enum Media {
    static func options(_ url: URL, video: Bool) -> [String: Any] {
        var o: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": ["Referer": "\(SITE)/", "User-Agent": USER_AGENT]]
        if video { o[AVURLAssetOverrideMIMETypeKey] = "video/mp4" }
        if url.host?.hasSuffix("tiktok.com") == true, let t = app.cookies.value("tt_chain_token"),
           let c = HTTPCookie(properties: [.domain: ".tiktok.com", .path: "/", .name: "tt_chain_token", .value: t, .secure: "TRUE"]) {
            o[AVURLAssetHTTPCookiesKey] = [c]
        }
        return o
    }
}

/// 一条作品对应的播放器。图文放背景音乐，画面由界面自己翻。
@MainActor @Observable
final class Slot {
    let aweme: Aweme
    let player = AVPlayer()
    let tap = FrameTap()
    private(set) var firstFrame = false
    private(set) var playing = false
    private(set) var buffering = true
    private(set) var failed = false
    /// 跳过几次进度：暂停时拖动，时间也要跟着变
    private(set) var jumps = 0
    private(set) var aspect: CGFloat
    @ObservationIgnored var onEnded: (() -> Void)?

    @ObservationIgnored private var sources: [Source] = []
    @ObservationIgnored private var index = 0
    @ObservationIgnored private var wants = false
    @ObservationIgnored private var rate: Float = 1
    @ObservationIgnored private var watch: [NSKeyValueObservation] = []
    @ObservationIgnored private var itemWatch: [NSKeyValueObservation] = []
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var guardian: Task<Void, Never>?

    init(_ a: Aweme) {
        aweme = a
        aspect = a.width > 0 && a.height > 0 ? CGFloat(a.width) / CGFloat(a.height) : 9 / 16
        player.actionAtItemEnd = .pause
        watch = [player.observe(\.timeControlStatus) { [weak self] _, _ in Task { @MainActor in self?.statusChanged() } }]
        pick(); load(0)
    }

    var position: Double { let s = player.currentTime().seconds; return s.isFinite ? max(0, s) : 0 }
    var duration: Double { player.currentItem.map { $0.duration.seconds }.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? aweme.seconds }

    private func pick() {
        sources = aweme.isGallery ? aweme.musicUrl.map { [Source(url: $0, avc: false)] } ?? [] : aweme.sources(app.prefs.maxRes)
        index = 0
    }

    private func load(_ at: Double) {
        itemWatch = []; dropTokens()
        tap.detach()
        guard index < sources.count, let url = URL(string: sources[index].url) else {
            player.replaceCurrentItem(with: nil)
            buffering = false; failed = !aweme.isGallery
            return
        }
        failed = false; buffering = true
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: Media.options(url, video: !aweme.isGallery)))
        // 还没轮到放的只存开头几秒：划走的视频不白下载
        item.preferredForwardBufferDuration = wants ? 20 : 4
        if !app.prefs.enhance.isOff && !aweme.isGallery { tap.attach(item) }
        itemWatch = [
            item.observe(\.status) { [weak self] i, _ in Task { @MainActor in if i.status == .failed { self?.recover(i, i.error) } } },
            item.observe(\.presentationSize) { [weak self] i, _ in Task { @MainActor in self?.sized(i) } },
        ]
        let c = NotificationCenter.default
        tokens = [
            c.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.ended() } },
            c.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self, weak item] n in
                let e = n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
                MainActor.assumeIsolated { if let item { self?.recover(item, e) } }
            },
        ]
        player.replaceCurrentItem(with: item)
        if at > 0.3 { player.seek(to: CMTime(seconds: at, preferredTimescale: 600)) }
        if wants { start() }
    }
    private func dropTokens() { tokens.forEach(NotificationCenter.default.removeObserver); tokens = [] }

    private func sized(_ i: AVPlayerItem) {
        let s = i.presentationSize
        guard i === player.currentItem, s.width > 0, s.height > 0 else { return }
        if abs(aspect - s.width / s.height) > 0.001 { aspect = s.width / s.height }
    }
    private func statusChanged() {
        playing = player.timeControlStatus == .playing
        buffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
    }
    private func ended() {
        guard wants else { return }
        Log.note("play \(aweme.id) ended")
        // 图文的音乐一直循环，翻完图才算放完
        if aweme.isGallery { replay() } else { onEnded?() }
    }

    /// 地址不通换下一个；解不了就直接跳到 H.264
    private func recover(_ i: AVPlayerItem, _ e: Error?) {
        guard i === player.currentItem else { return }
        let n = e as NSError?
        Log.note("play \(aweme.id) src=\(index + 1)/\(sources.count) \(n?.domain ?? "-") \(n?.code ?? 0) / \((n?.userInfo[NSUnderlyingErrorKey] as? NSError)?.code ?? 0)")
        let decode = n?.domain == AVFoundationErrorDomain && [-11821, -11833, -11839, -11855].contains(n?.code ?? 0)
        skip(decode: decode || n == nil)
    }
    private func skip(decode: Bool) {
        let at = position
        if decode, !sources[index].avc, let next = sources.indices.first(where: { $0 > index && sources[$0].avc }) { index = next } else { index += 1 }
        load(at)
    }

    private func start() {
        player.defaultRate = rate
        player.play()
        guard !aweme.isGallery else { return }
        guardian?.cancel()
        // 有的 H.265 时间照走、声音也有，就是不出画面：一秒多还没有尺寸就换 H.264
        guardian = Task { [weak self] in
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self, self.wants, let i = self.player.currentItem else { return }
                if i.presentationSize.width > 0 { return }
                if self.playing, self.position > 1.2 { Log.note("play \(self.aweme.id) no picture"); self.skip(decode: true); return }
            }
        }
    }

    func set(playing on: Bool) {
        guard on != wants || on && player.rate == 0 else { return }
        wants = on
        if on { player.currentItem?.preferredForwardBufferDuration = 20; start() } else { guardian?.cancel(); player.pause() }
    }
    func seek(_ s: Double) {
        let near = CMTime(seconds: 0.1, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: s, preferredTimescale: 600), toleranceBefore: near, toleranceAfter: near) { [weak self] _ in Task { @MainActor in self?.jumps += 1 } }
    }
    func replay() { player.seek(to: .zero); if wants { start() } }
    func speed(_ v: Float) {
        guard v != rate else { return }
        rate = v; player.defaultRate = v
        if wants { player.rate = v }
    }
    func shown() { if !firstFrame { firstFrame = true; Log.note("play \(aweme.id) first frame") } }

    func retry() { let at = position; pick(); load(at) }
    /// 换清晰度：接着原来的位置放
    func reselect() { if !aweme.isGallery { retry() } }
    /// 播到一半打开超分 / 插帧：补挂取画面的口子
    func tapIfNeeded() { tap.attach(player.currentItem) }

    func release() {
        onEnded = nil; wants = false
        guardian?.cancel()
        watch = []; itemWatch = []; dropTokens()
        tap.detach()
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}

/// 当前条和前后几条的播放器。屏外的只缓冲不出声，划过去或连播时直接起播。
@MainActor @Observable
final class PlayerHub {
    private(set) var slots: [String: Slot] = [:]

    @discardableResult
    func slot(_ a: Aweme) -> Slot {
        if let s = slots[a.id] { return s }
        let s = Slot(a)
        slots[a.id] = s
        return s
    }
    /// 只留窗口里的
    func retain(_ ids: Set<String>) { for k in slots.keys where !ids.contains(k) { slots.removeValue(forKey: k)?.release() } }
    /// 同一时间只让一条出声：先停别的再开这条
    func activate(_ id: String?, _ play: Bool) {
        for (k, s) in slots where k != id { s.set(playing: false) }
        if let id { slots[id]?.set(playing: play) }
    }
    /// 划走的回到开头
    func rewind(_ id: String?) { for (k, s) in slots where k != id && s.position > 0 { s.seek(0) } }
    func reselect() { slots.values.forEach { $0.reselect() } }
    func releaseAll() { slots.values.forEach { $0.release() }; slots = [:] }
}

/// 系统画面层：硬件直接叠上去，最省电，HDR 也原样显示
struct PlayerSurface: UIViewRepresentable {
    let slot: Slot
    func makeUIView(context: Context) -> PlayerLayerView { PlayerLayerView() }
    func updateUIView(_ v: PlayerLayerView, context: Context) { v.bind(slot) }
    static func dismantleUIView(_ v: PlayerLayerView, coordinator: ()) { v.unbind() }
}

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    private weak var slot: Slot?
    private var watch: NSKeyValueObservation?

    init() { super.init(frame: .zero); isUserInteractionEnabled = false; playerLayer.videoGravity = .resizeAspect }
    required init?(coder: NSCoder) { fatalError() }

    func bind(_ s: Slot) {
        guard slot !== s else { return }
        slot = s
        playerLayer.player = s.player
        watch = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak s] l, _ in
            let ready = l.isReadyForDisplay
            Task { @MainActor in if ready { s?.shown() } }
        }
    }
    func unbind() { watch = nil; playerLayer.player = nil; slot = nil }
}
