import AVFoundation
import SwiftUI
import UIKit

/// 盖在系统画面层上面的一层：画超分 / 插帧后的画面。没画出来之前完全透明。
struct DYEnhanceSurface: UIViewRepresentable {
    let player: AVPlayer
    let watch: FrameTap
    let mode: DYVideoEnhance.Mode
    let allowed: Bool

    func makeUIView(context: Context) -> DYEnhanceView { DYEnhanceView() }
    func updateUIView(_ view: DYEnhanceView, context: Context) {
        view.player = player
        view.watch = watch
        view.mode = mode
        view.setNeedsLayout()
        if allowed { DYVideoEnhancer.shared.claim(view) } else { DYVideoEnhancer.shared.release(view) }
    }
    static func dismantleUIView(_ view: DYEnhanceView, coordinator: ()) { DYVideoEnhancer.shared.release(view) }
}

final class DYEnhanceView: UIView {
    weak var player: AVPlayer?
    weak var watch: FrameTap?
    var mode = DYVideoEnhance.Mode()
    let canvas = CAMetalLayer()
    private var placed: (bounds: CGSize, video: CGSize)?
    private(set) var target: DYEnhanceTarget?
    /// 位置刚变过：下面的系统画面还在做移动动画，等它停稳再盖上去
    private var settleAt: CFTimeInterval = 0
    private var wantsShown = false

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = true
        backgroundColor = .clear
        canvas.device = DYEnhanceRenderer.device
        canvas.pixelFormat = DYEnhanceRenderer.format
        canvas.framebufferOnly = true
        canvas.colorspace = CGColorSpace(name: CGColorSpace.itur_709)
        canvas.isOpaque = true
        canvas.opacity = 0
        layer.addSublayer(canvas)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() { super.layoutSubviews(); place() }

    /// 返回 true = 位置或画布变了
    @discardableResult
    func place() -> Bool {
        guard let video = player?.currentItem?.presentationSize else { return false }
        let now = (bounds: bounds.size, video: video)
        if let placed, placed == now { return false }
        guard let l = DYVideoEnhance.layout(bounds: bounds.size, video: video, fill: false) else { return false }
        if placed != nil { settleAt = CACurrentMediaTime() + 0.4 }
        placed = now
        let scale = traitCollection.displayScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.frame = l.frame
        canvas.contentsScale = scale
        let pixels = CGSize(width: (l.frame.width * scale).rounded(), height: (l.frame.height * scale).rounded())
        canvas.drawableSize = pixels
        CATransaction.commit()
        target = DYEnhanceTarget(layer: canvas, pixels: pixels, crop: l.crop, video: video)
        updateVisibility()
        return true
    }

    func reveal() { wantsShown = true; updateVisibility() }
    func conceal() { wantsShown = false; updateVisibility() }
    func updateVisibility() {
        let on: Float = wantsShown && CACurrentMediaTime() >= settleAt ? 1 : 0
        guard canvas.opacity != on else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.opacity = on
        CATransaction.commit()
    }
}

/// 同一时间只处理一条视频：正在看的那条占着，划走就让出来。模型跨视频留着用，不必每条重新加载
@MainActor
final class DYVideoEnhancer {
    static let shared = DYVideoEnhancer()
    private weak var owner: DYEnhanceView?
    private weak var item: AVPlayerItem?
    /// 这条视频处理不了（HDR、带旋转），别再试
    private weak var rejected: AVPlayerItem?
    private var mode = DYVideoEnhance.Mode()
    private var link: CADisplayLink?
    private let pipeline = DYEnhancePipeline()
    private var ticks = 0, waited = 0
    private var resting = false
    private var observer: NSObjectProtocol?

    /// 设置页里显示的一句话
    var status: String {
        if resting { return "手机发热或开了低电量模式，已暂停" }
        return pipeline.status
    }

    private init() {
        observer = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sleep() }
        }
    }

    func claim(_ view: DYEnhanceView) {
        if owner !== view { owner?.conceal(); quit(); owner = view }
        guard link == nil else { return }
        let l = CADisplayLink(target: DYEnhanceTick(self), selector: #selector(DYEnhanceTick.tick(_:)))
        // 补完也就 60 帧，高刷屏不必跑满
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 48, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
    }

    func release(_ view: DYEnhanceView) {
        view.conceal()
        guard owner === view else { return }
        owner = nil
        quit()
    }

    private func quit() {
        link?.invalidate(); link = nil
        if item != nil { pipeline.stop() }
        item = nil; resting = false
    }

    private func sleep() {
        owner?.conceal()
        if item != nil { pipeline.stop() }
        item = nil
        pipeline.unloadNow()
    }

    fileprivate func tick(_ l: CADisplayLink) {
        guard let view = owner else { quit(); return }
        guard let player = view.player, let current = player.currentItem, let watch = view.watch,
              UIApplication.shared.applicationState != .background, current !== rejected else {
            view.conceal(); return
        }
        ticks &+= 1
        if ticks % 30 == 1 {
            let info = ProcessInfo.processInfo
            resting = DYVideoEnhance.mustRest(thermal: info.thermalState, lowPower: info.isLowPowerModeEnabled)
        }
        guard !resting else {
            if item != nil { pipeline.stop(); item = nil }
            view.conceal(); return
        }
        // 输出还没挂到这条视频上：等它
        guard watch.attachedItem === current else {
            waited += 1
            // 等了三分之一秒还没轮到：别让旧画面一直盖着，露出下面的
            if waited == 20 { view.conceal(); pipeline.rearm() }
            return
        }
        waited = 0
        // 暂停时画面不动，少跑一半
        if player.rate == 0, ticks % 2 == 0 { return }
        let moved = view.place()
        guard let target = view.target else { return }
        if item !== current || mode != view.mode {
            view.conceal()
            item = current; mode = view.mode
            pipeline.aim(target)
            pipeline.start(watch.output, mode: mode) { [weak self, weak view, weak current] event in
                Task { @MainActor in
                    guard let self, let view, let current, self.owner === view, self.item === current else { return }
                    self.handle(event, view, current)
                }
            }
        } else if moved {
            pipeline.aim(target)
        }
        view.updateVisibility()
        pipeline.tick(host: l.targetTimestamp, rate: Double(player.rate))
    }

    private func handle(_ event: DYEnhancePipeline.Event, _ view: DYEnhanceView, _ current: AVPlayerItem) {
        switch event {
        case .firstFrame: view.reveal()
        case .stale: view.conceal()
        case .unusable(let why):
            Log.note("DDENHANCE skip \(why)")
            rejected = current
            view.conceal()
        }
    }
}

/// CADisplayLink 会强引用 target
private final class DYEnhanceTick: NSObject {
    private weak var owner: DYVideoEnhancer?
    init(_ o: DYVideoEnhancer) { owner = o }
    @MainActor @objc func tick(_ l: CADisplayLink) {
        if let owner { owner.tick(l) } else { l.invalidate() }
    }
}

/// 从播放器取画面的口子。开了超分 / 插帧才挂，平时画面完全由系统显示，最省电
@MainActor
final class FrameTap {
    private(set) var output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
    private(set) weak var attachedItem: AVPlayerItem?

    func attach(_ item: AVPlayerItem?) {
        guard let item, attachedItem !== item else { return }
        detach()
        let format: [String: any Sendable] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
        ]
        output = AVPlayerItemVideoOutput(pixelBufferAttributes: format)
        item.add(output)
        attachedItem = item
    }

    func detach() {
        attachedItem?.remove(output)
        attachedItem = nil
    }
}
