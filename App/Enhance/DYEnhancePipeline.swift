import AVFoundation
import Foundation
import QuartzCore

/// 取帧 → 补帧 / 放大 → 按时间显示。除了几个入口，都在自己的队列上跑，不占主线程。
final class DYEnhancePipeline: @unchecked Sendable {
    enum Event: Sendable {
        case firstFrame
        /// 视频在走，却取不到新画面：先撤掉，别让旧画面盖在上面
        case stale
        case unusable(String)
    }

    private enum Slot<S> { case empty, loading, ready(S), failed }

    private let queue = DispatchQueue(label: "toklite.enhance", qos: .userInteractive)
    /// 加载模型要几百毫秒，单独一条队列
    private let loader = DispatchQueue(label: "toklite.enhance.load", qos: .userInitiated)
    private let lock = NSLock()
    private var ticking = false
    private var statusText = ""

    // 以下只在 queue 上访问
    private var generation = 0
    private var output: AVPlayerItemVideoOutput?
    private var mode = DYVideoEnhance.Mode()
    private var target: DYEnhanceTarget?
    private var event: (@Sendable (Event) -> Void)?
    private lazy var renderer = DYEnhanceRenderer()
    private var transfer: DYPixelTransfer?
    private var plainPool: (pool: CVPixelBufferPool, width: Int, height: Int)?
    private var timeline = DYFrameTimeline()
    private var score = DYFrameScore()
    private var frames: [DYEnhancedFrame] = []
    private var shown: DYEnhancedFrame?
    private var redraw = false
    private var announced = false
    private var previous: (full: CVPixelBuffer, low: CVPixelBuffer)?
    private var computing = false
    private var clock: (item: Double, host: CFTimeInterval, rate: Double) = (0, 0, 0)
    private var size = (width: 0, height: 0)
    private var interpolator = Slot<DYFrameInterpolator>.empty
    private var upscaler = Slot<DYFrameUpscaler>.empty
    private var slowUntil: CFTimeInterval = 0
    private var upscaleSlowUntil: CFTimeInterval = 0
    private var failures = 0

    /// 设置页里显示的一句话：最近一条视频处理得怎么样
    var status: String { lock.withLock { statusText } }

    // MARK: 入口（主线程）

    func start(_ output: AVPlayerItemVideoOutput, mode: DYVideoEnhance.Mode, event: @escaping @Sendable (Event) -> Void) {
        queue.async { [self] in
            generation += 1
            self.output = output; self.mode = mode; self.event = event
            timeline.restart(); score = .init()
            frames = []; shown = nil; previous = nil; computing = false; announced = false; failures = 0
        }
    }

    func aim(_ target: DYEnhanceTarget) {
        queue.async { [self] in self.target = target; redraw = true }
    }

    /// 画面被撤下来过：下一帧画好时再通知一次
    func rearm() { queue.async { [self] in announced = false; redraw = true } }

    func stop() {
        queue.async { [self] in
            generation += 1
            output = nil; event = nil; target = nil
            frames = []; shown = nil; previous = nil; computing = false
            let g = generation
            // 划到下一条马上还要用：模型先留着，过一会儿没人用再放掉
            queue.asyncAfter(deadline: .now() + 12) { [self] in if g == generation { unload() } }
        }
    }

    func unloadNow() { queue.async { [self] in unload() } }

    func tick(host: CFTimeInterval, rate: Double) {
        let busy = lock.withLock { () -> Bool in defer { ticking = true }; return ticking }
        guard !busy else { return }
        queue.async { [self] in
            step(host: host, rate: rate)
            lock.withLock { ticking = false }
        }
    }

    // MARK: 每次屏幕刷新

    private func step(host: CFTimeInterval, rate: Double) {
        guard let output, let target else { return }
        let now = output.itemTime(forHostTime: host).seconds
        guard now.isFinite else { return }
        clock = (now, host, rate)
        pull(output, now: now, rate: rate)
        present(now: now, rate: rate, on: target)
        if announced, rate > 0, frames.isEmpty, let shown, now - shown.time > 0.5 * max(1, rate) {
            announced = false
            event?(.stale)
        }
    }

    private func pull(_ output: AVPlayerItemVideoOutput, now: Double, rate: Double) {
        // 补帧要等后一帧：解码器手里有就提前拿，画面就不用往后拖
        let ahead = mode.interpolate && timeline.canInterpolate(rate: rate) ? (timeline.period ?? 0) * 1.2 : 0
        let ask = CMTime(seconds: now + ahead, preferredTimescale: 90_000)
        guard output.hasNewPixelBuffer(forItemTime: ask) else { return }
        var at = CMTime.invalid
        guard let raw = output.copyPixelBuffer(forItemTime: ask, itemTimeForDisplay: &at) else { return }
        guard let buffer = usable(raw) else { return }
        let time = at.isNumeric ? at.seconds : now
        let link = timeline.arrived(time)
        if link == .restart { frames = []; shown = nil; previous = nil }
        let clean = Self.clean(raw)
        accept(DYEnhancedFrame(time: time, buffer: buffer, clean: clean), link: link, rate: rate)
    }

    private func usable(_ raw: CVPixelBuffer) -> CVPixelBuffer? {
        let w = CVPixelBufferGetWidth(raw), h = CVPixelBufferGetHeight(raw)
        guard DYEnhanceRenderer.plainColor(raw) else { giveUp("HDR 视频用系统画面"); return nil }
        guard let target, DYVideoEnhance.sameShape(pixels: CGSize(width: w, height: h), video: target.video) else {
            giveUp("带旋转的视频用系统画面"); return nil
        }
        if (w, h) != size { unload(); size = (w, h) }
        let format = CVPixelBufferGetPixelFormatType(raw)
        if format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange { return raw }
        // 播到一半才打开开关：取到的是系统内部格式，先转一次
        if plainPool == nil || plainPool!.width != w || plainPool!.height != h {
            plainPool = DYFrameProcessors.makePool([kCVPixelBufferPixelFormatTypeKey as String:
                NSNumber(value: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)], width: w, height: h).map { (pool: $0, width: w, height: h) }
        }
        if transfer == nil { transfer = DYPixelTransfer() }
        guard let pool = plainPool?.pool, let out = transfer?.convert(raw, to: pool) else { giveUp("画面格式不支持"); return nil }
        return out
    }

    private static func clean(_ b: CVPixelBuffer) -> CGSize {
        let r = CVImageBufferGetCleanRect(b), w = CGFloat(CVPixelBufferGetWidth(b)), h = CGFloat(CVPixelBufferGetHeight(b))
        guard r.width > 0, r.height > 0, w > 0, h > 0 else { return CGSize(width: 1, height: 1) }
        return CGSize(width: min(1, r.width / w), height: min(1, r.height / h))
    }

    private func accept(_ frame: DYEnhancedFrame, link: DYFrameTimeline.Link, rate: Double) {
        let wantsMiddle = mode.interpolate && CACurrentMediaTime() >= slowUntil
        if wantsMiddle, rate == 0 || timeline.period == nil || timeline.canInterpolate(rate: rate) {
            // 帧率还没摸清时先把模型备好
            guard let s = readyInterpolator(), let low = s.prepare(frame.buffer) else { previous = nil; insert(frame); return }
            if case .follows(let mid) = link, let previous, rate > 0 { fill(s, previous, (frame.buffer, low), at: mid, clean: frame.clean) }
            previous = (frame.buffer, low)
            insert(frame)
            return
        }
        previous = nil
        guard mode.upscale, CACurrentMediaTime() >= upscaleSlowUntil, let s = readyUpscaler() else { insert(frame); return }
        if computing {
            score.pair(); score.miss()
            insert(frame)
            judge(interpolating: false)
        } else {
            enlarge(s, frame)
        }
    }

    private func fill(_ s: DYFrameInterpolator, _ a: (full: CVPixelBuffer, low: CVPixelBuffer), _ b: (full: CVPixelBuffer, low: CVPixelBuffer),
                      at mid: Double, clean: CGSize) {
        score.pair()
        guard !computing else { score.miss(); judge(interpolating: true); return }
        computing = true
        let g = generation, began = CACurrentMediaTime()
        let detail = s.native ? nil : DYEnhancedFrame.Detail(previous: a.full, current: b.full, previousLow: a.low, currentLow: b.low)
        s.run(a.low, b.low) { [weak self] result in
            self?.queue.async {
                guard let self, g == self.generation else { return }
                self.computing = false
                guard let result else { self.sessionFailed(interpolating: true); return }
                self.score.took((CACurrentMediaTime() - began) * 1000)
                self.finished(DYEnhancedFrame(time: mid, buffer: result, detail: detail, made: true, clean: clean))
                self.judge(interpolating: true)
            }
        }
    }

    private func enlarge(_ s: DYFrameUpscaler, _ frame: DYEnhancedFrame) {
        score.pair()
        computing = true
        let g = generation, began = CACurrentMediaTime()
        s.run(frame.buffer) { [weak self] result in
            self?.queue.async {
                guard let self, g == self.generation else { return }
                self.computing = false
                guard let result else { self.sessionFailed(interpolating: false); self.insert(frame); return }
                self.score.took((CACurrentMediaTime() - began) * 1000)
                self.finished(DYEnhancedFrame(time: frame.time, buffer: result, made: true, clean: frame.clean))
                self.judge(interpolating: false)
            }
        }
    }

    /// 算好了一帧：晚了就记下来，以后整体多等一点
    private func finished(_ frame: DYEnhancedFrame) {
        let elapsed = min(0.1, max(0, CACurrentMediaTime() - clock.host))
        let now = clock.item + elapsed * clock.rate
        let late = clock.rate > 0 ? (now - frame.time) / clock.rate - timeline.delay : 0
        if late > 0 { timeline.late(by: late) }
        guard shown.map({ $0.time < frame.time }) ?? true else { score.miss(); return }
        insert(frame)
    }

    private func insert(_ frame: DYEnhancedFrame) {
        let at = frames.firstIndex { $0.time > frame.time } ?? frames.count
        frames.insert(frame, at: at)
        if frames.count > 8 { frames.removeFirst(frames.count - 8) }
    }

    private func present(now: Double, rate: Double, on target: DYEnhanceTarget) {
        // 差不到两毫秒就算到点，免得来回差一次刷新
        let limit = now - timeline.delay * rate + 0.002
        let index = frames.lastIndex { $0.time <= limit }
        guard let frame = index.map({ frames[$0] }) ?? (redraw ? shown : nil) else { return }
        guard let renderer else { giveUp("图形接口不可用"); return }
        let first = !announced
        let g = generation
        let drawn = renderer.draw(frame, on: target, upscale: mode.upscale) { [weak self] in
            guard first else { return }
            self?.queue.async { if let self, g == self.generation { self.event?(.firstFrame) } }
        }
        guard drawn else { return }
        announced = true; redraw = false
        shown = frame
        if let index { frames.removeFirst(index + 1) }
    }

    // MARK: 太慢 / 出错

    private func judge(interpolating: Bool) {
        note()
        guard score.tooSlow() else { return }
        Log.note("DDENHANCE slow \(status)")
        // 十分钟内不再试；画面照常走普通显示
        let until = CACurrentMediaTime() + 600
        if interpolating { slowUntil = until; endInterpolator(.failed) } else { upscaleSlowUntil = until; endUpscaler(.failed) }
        previous = nil
        setStatus("这台设备跟不上，已先停用：\(size.width)×\(size.height)，每帧要 \(Int(score.milliseconds)) 毫秒")
    }

    private func sessionFailed(interpolating: Bool) {
        failures += 1
        guard failures >= 3 else { return }
        if interpolating { endInterpolator(.failed) } else { endUpscaler(.failed) }
        previous = nil
        setStatus("系统处理这条视频时出错，已改用普通显示")
    }

    private func giveUp(_ why: String) {
        output = nil
        setStatus(why)
        event?(.unusable(why))
    }

    private func note() {
        guard score.totalPairs % 30 == 0, score.totalPairs > 0 else { return }
        var parts = ["\(size.width)×\(size.height)"]
        if case .ready(let s) = interpolator {
            parts.append("插帧运行中" + (s.native ? "" : "（按 \(s.width)×\(s.height) 计算）"))
        } else if case .ready(let s) = upscaler {
            parts.append("超分运行中（放大 \(s.factor.formatted()) 倍）")
        }
        parts.append("每帧 \(Int(score.milliseconds.rounded())) 毫秒")
        parts.append("\(score.totalPairs) 帧里 \(score.totalMissed) 帧没赶上")
        setStatus(parts.joined(separator: "，"))
    }

    private func setStatus(_ s: String) {
        lock.withLock { statusText = s }
    }

    // MARK: 模型

    private func readyInterpolator() -> DYFrameInterpolator? {
        switch interpolator {
        case .ready(let s): return s
        case .loading, .failed: return nil
        case .empty:
            interpolator = .loading
            let (w, h) = size
            loader.async { [weak self] in
                let s = DYFrameProcessors.makeInterpolator(width: w, height: h)
                guard let self else { s?.end(); return }
                self.queue.async {
                    guard case .loading = self.interpolator, self.size == (w, h) else { s?.end(); return }
                    self.interpolator = s.map { .ready($0) } ?? .failed
                    if s == nil { self.setStatus("系统不支持给 \(w)×\(h) 的视频插帧") }
                    Log.note("DDENHANCE interpolate \(w)x\(h) -> \(s.map { "\($0.width)x\($0.height)" } ?? "none")")
                }
            }
            return nil
        }
    }

    private func readyUpscaler() -> DYFrameUpscaler? {
        switch upscaler {
        case .ready(let s): return s
        case .loading, .failed: return nil
        case .empty:
            upscaler = .loading
            let (w, h) = size
            loader.async { [weak self] in
                let s = DYFrameProcessors.makeUpscaler(width: w, height: h)
                guard let self else { s?.end(); return }
                self.queue.async {
                    guard case .loading = self.upscaler, self.size == (w, h) else { s?.end(); return }
                    self.upscaler = s.map { .ready($0) } ?? .failed
                    if s == nil { self.setStatus("\(w)×\(h)，用 MetalFX 放大到屏幕尺寸") }
                    Log.note("DDENHANCE upscale \(w)x\(h) -> \(s.map { "x\($0.factor)" } ?? "metalfx")")
                }
            }
            return nil
        }
    }

    private func endInterpolator(_ next: Slot<DYFrameInterpolator>) {
        if case .ready(let s) = interpolator { loader.async { s.end() } }
        interpolator = next
    }
    private func endUpscaler(_ next: Slot<DYFrameUpscaler>) {
        if case .ready(let s) = upscaler { loader.async { s.end() } }
        upscaler = next
    }

    private func unload() {
        endInterpolator(.empty); endUpscaler(.empty)
        size = (0, 0)
        previous = nil; computing = false; plainPool = nil
        generation += 1
        renderer?.releaseTextures()
    }
}
