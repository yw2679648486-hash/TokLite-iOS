import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// 系统自带的插帧和放大（iOS 26 的 VideoToolbox，跑在神经网络引擎上）。模拟器没有。
enum DYFrameProcessors {
    #if targetEnvironment(simulator)
    static let interpolationSupported = false
    static let upscaleSupported = false
    static func makeInterpolator(width: Int, height: Int) -> DYFrameInterpolator? { nil }
    static func makeUpscaler(width: Int, height: Int) -> DYFrameUpscaler? { nil }
    #else
    static let interpolationSupported = VTLowLatencyFrameInterpolationConfiguration.isSupported
    static let upscaleSupported = VTLowLatencySuperResolutionScalerConfiguration.isSupported

    /// 加载模型比一帧的时间长，只能在后台线程调用
    static func makeInterpolator(width: Int, height: Int) -> DYFrameInterpolator? {
        guard interpolationSupported else { return nil }
        for size in DYVideoEnhance.interpolationSizes(width: width, height: height) {
            guard let c = VTLowLatencyFrameInterpolationConfiguration(frameWidth: size.width, frameHeight: size.height,
                                                                      numberOfInterpolatedFrames: 1) else { continue }
            if let s = SystemInterpolator(c, width: size.width, height: size.height, native: size.width == width) { return s }
        }
        return nil
    }

    static func makeUpscaler(width: Int, height: Int) -> DYFrameUpscaler? {
        guard upscaleSupported else { return nil }
        // 超过 720p 的画面已经够细，再翻倍放大又慢又看不出来
        guard width * height <= 1280 * 720,
              let factor = VTLowLatencySuperResolutionScalerConfiguration
                .supportedScaleFactors(frameWidth: width, frameHeight: height).filter({ $0 > 1 && $0 <= 2 }).max() else { return nil }
        let c = VTLowLatencySuperResolutionScalerConfiguration(frameWidth: width, frameHeight: height, scaleFactor: factor)
        return SystemUpscaler(c, width: width, height: height, factor: Double(factor))
    }
    #endif

    // MARK: 像素缓冲

    static func makePool(_ base: [String: Any], width: Int, height: Int) -> CVPixelBufferPool? {
        var a = base
        let format = kCVPixelBufferPixelFormatTypeKey as String
        // 系统给的是一组可选格式，得挑一个
        if let list = a[format] as? [NSNumber] {
            let wanted = [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            let pick = wanted.first { w in list.contains { $0.uint32Value == w } }
            guard let chosen = pick.map({ NSNumber(value: $0) }) ?? list.first else { return nil }
            a[format] = chosen
        }
        a[kCVPixelBufferWidthKey as String] = width
        a[kCVPixelBufferHeightKey as String] = height
        a[kCVPixelBufferMetalCompatibilityKey as String] = true
        a[kCVPixelBufferIOSurfacePropertiesKey as String] = [String: Any]()
        var pool: CVPixelBufferPool?
        return CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, a as CFDictionary, &pool) == kCVReturnSuccess ? pool : nil
    }

    static func buffer(from pool: CVPixelBufferPool, like source: CVPixelBuffer) -> CVPixelBuffer? {
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out)
        // 颜色标记照抄，转换时才不会偏色
        if let out { CVBufferPropagateAttachments(source, out) }
        return out
    }
}

/// 系统给的结果不一定是能直接画的格式：能画就原样给，不能就转成 420v
final class DYDrawableOutput {
    private let transfer = DYPixelTransfer()
    private var pool: CVPixelBufferPool?
    func make(_ b: CVPixelBuffer) -> CVPixelBuffer? {
        let format = CVPixelBufferGetPixelFormatType(b)
        if format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange { return b }
        if pool == nil {
            pool = DYFrameProcessors.makePool([kCVPixelBufferPixelFormatTypeKey as String:
                NSNumber(value: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)],
                width: CVPixelBufferGetWidth(b), height: CVPixelBufferGetHeight(b))
        }
        return pool.flatMap { transfer?.convert(b, to: $0) }
    }
}

/// 换格式 / 缩放。一个实例只在一个线程上用
final class DYPixelTransfer {
    private let session: VTPixelTransferSession
    init?() {
        var s: VTPixelTransferSession?
        guard VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &s) == noErr, let s else { return nil }
        session = s
    }
    deinit { VTPixelTransferSessionInvalidate(session) }
    func convert(_ source: CVPixelBuffer, to pool: CVPixelBufferPool) -> CVPixelBuffer? {
        guard let out = DYFrameProcessors.buffer(from: pool, like: source) else { return nil }
        return VTPixelTransferSessionTransferImage(session, from: source, to: out) == noErr ? out : nil
    }
}

protocol DYFrameInterpolator: AnyObject {
    /// 送进去的就是原尺寸；false = 缩小过，画的时候要把原画面的细节补回来
    var native: Bool { get }
    var width: Int { get }
    var height: Int { get }
    func prepare(_ buffer: CVPixelBuffer) -> CVPixelBuffer?
    /// 在任意线程回调；算不出来给 nil
    func run(_ previous: CVPixelBuffer, _ current: CVPixelBuffer, done: @escaping (CVPixelBuffer?) -> Void)
    func end()
}

protocol DYFrameUpscaler: AnyObject {
    var factor: Double { get }
    func run(_ buffer: CVPixelBuffer, done: @escaping (CVPixelBuffer?) -> Void)
    func end()
}

#if !targetEnvironment(simulator)
private final class SystemInterpolator: DYFrameInterpolator {
    let native: Bool, width: Int, height: Int
    private let processor = VTFrameProcessor()
    private let sources: CVPixelBufferPool, results: CVPixelBufferPool
    private let transfer: DYPixelTransfer
    private let output = DYDrawableOutput()
    private var number: Int64 = 0

    init?(_ c: VTLowLatencyFrameInterpolationConfiguration, width: Int, height: Int, native: Bool) {
        guard let sources = DYFrameProcessors.makePool(c.sourcePixelBufferAttributes.mapValues { $0 as Any }, width: width, height: height),
              let results = DYFrameProcessors.makePool(c.destinationPixelBufferAttributes.mapValues { $0 as Any }, width: width, height: height),
              let transfer = DYPixelTransfer() else { return nil }
        self.sources = sources; self.results = results; self.transfer = transfer
        self.width = width; self.height = height; self.native = native
        do { try processor.startSession(configuration: c) } catch { return nil }
    }

    func prepare(_ buffer: CVPixelBuffer) -> CVPixelBuffer? { transfer.convert(buffer, to: sources) }

    func run(_ previous: CVPixelBuffer, _ current: CVPixelBuffer, done: @escaping (CVPixelBuffer?) -> Void) {
        number += 1
        // 只看先后顺序，具体数值不重要
        func at(_ v: Int64) -> CMTime { CMTime(value: v, timescale: 60) }
        guard let out = DYFrameProcessors.buffer(from: results, like: current),
              let a = VTFrameProcessorFrame(buffer: previous, presentationTimeStamp: at(number * 2 - 2)),
              let b = VTFrameProcessorFrame(buffer: current, presentationTimeStamp: at(number * 2)),
              let mid = VTFrameProcessorFrame(buffer: out, presentationTimeStamp: at(number * 2 - 1)),
              let p = VTLowLatencyFrameInterpolationParameters(sourceFrame: b, previousFrame: a,
                                                               interpolationPhase: [0.5], destinationFrames: [mid])
        else { done(nil); return }
        let output = output
        processor.process(parameters: p) { _, error in done(error == nil ? output.make(out) : nil) }
    }

    func end() { processor.endSession() }
}

private final class SystemUpscaler: DYFrameUpscaler {
    let factor: Double
    private let processor = VTFrameProcessor()
    private let sources: CVPixelBufferPool, results: CVPixelBufferPool
    private let transfer: DYPixelTransfer
    private let output = DYDrawableOutput()
    private var number: Int64 = 0

    init?(_ c: VTLowLatencySuperResolutionScalerConfiguration, width: Int, height: Int, factor: Double) {
        guard let sources = DYFrameProcessors.makePool(c.sourcePixelBufferAttributes.mapValues { $0 as Any }, width: width, height: height),
              let results = DYFrameProcessors.makePool(c.destinationPixelBufferAttributes.mapValues { $0 as Any },
                                                       width: Int(Double(width) * factor), height: Int(Double(height) * factor)),
              let transfer = DYPixelTransfer() else { return nil }
        self.sources = sources; self.results = results; self.transfer = transfer; self.factor = factor
        do { try processor.startSession(configuration: c) } catch { return nil }
    }

    func run(_ buffer: CVPixelBuffer, done: @escaping (CVPixelBuffer?) -> Void) {
        number += 1
        let time = CMTime(value: number, timescale: 60)
        guard let input = transfer.convert(buffer, to: sources),
              let out = DYFrameProcessors.buffer(from: results, like: buffer),
              let a = VTFrameProcessorFrame(buffer: input, presentationTimeStamp: time),
              let b = VTFrameProcessorFrame(buffer: out, presentationTimeStamp: time) else { done(nil); return }
        let p = VTLowLatencySuperResolutionScalerParameters(sourceFrame: a, destinationFrame: b)
        let output = output
        processor.process(parameters: p) { _, error in done(error == nil ? output.make(out) : nil) }
    }

    func end() { processor.endSession() }
}
#endif
