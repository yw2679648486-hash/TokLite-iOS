import CoreGraphics
import Foundation

/// 超分和插帧的开关与规则。只处理正在看的这一条；用不了时自动露出下面系统原本的画面。
enum DYVideoEnhance {
    struct Mode: Equatable, Sendable {
        var interpolate = false
        var upscale = false
        var isOff: Bool { !interpolate && !upscale }
    }

    /// 发热或低电量时先停：补帧和放大是锦上添花，不值得让手机更烫
    static func mustRest(thermal: ProcessInfo.ThermalState, lowPower: Bool) -> Bool {
        lowPower || thermal == .serious || thermal == .critical
    }

    /// 系统插帧对尺寸有上限，1080p 放不进去：依次试原尺寸和缩小后的尺寸（宽高都取偶数）
    static func interpolationSizes(width: Int, height: Int) -> [(width: Int, height: Int)] {
        [1, 0.75, 2.0 / 3, 0.5].map { s in
            (Int((Double(width) * s / 2).rounded()) * 2, Int((Double(height) * s / 2).rounded()) * 2)
        }
    }

    /// 画面在视图里的位置，以及只露出画面的哪一部分（0–1）。规则与系统画面层的 aspectFill / aspectFit 相同
    static func layout(bounds: CGSize, video: CGSize, fill: Bool) -> (frame: CGRect, crop: CGRect)? {
        guard bounds.width > 1, bounds.height > 1, video.width > 1, video.height > 1 else { return nil }
        let sx = bounds.width / video.width, sy = bounds.height / video.height
        if fill {
            let s = max(sx, sy), w = video.width * s, h = video.height * s
            return (CGRect(origin: .zero, size: bounds),
                    CGRect(x: (w - bounds.width) / 2 / w, y: (h - bounds.height) / 2 / h,
                           width: bounds.width / w, height: bounds.height / h))
        }
        let s = min(sx, sy), w = video.width * s, h = video.height * s
        return (CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h),
                CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// 像素和画面方向对不上 = 文件里写了旋转，自己画会躺倒，交回给系统画面层
    static func sameShape(pixels: CGSize, video: CGSize) -> Bool {
        guard pixels.width > 0, pixels.height > 0, video.width > 0, video.height > 0 else { return false }
        let a = pixels.width / pixels.height, b = video.width / video.height
        return abs(a / b - 1) < 0.05
    }
}

/// 每一帧该在什么时候显示。时间都是视频自己的时间（秒），不碰系统接口，脚本可测。
struct DYFrameTimeline {
    enum Link: Equatable {
        /// 开头、拖过进度、换了视频：前面排着的都作废
        case restart
        /// 接着上一帧，但还不能在中间补（帧率没摸清，或中间丢了帧）
        case single
        /// 紧接上一帧，中间那帧该在 mid 显示
        case follows(mid: Double)
    }

    /// 画面最多比声音晚这么多秒；人要到 45 毫秒以上才觉得出来
    static let maxDelay = 0.045
    /// 一秒 18–48 帧才补；再低补出来会糊，再高没有必要
    static let realPeriods = (1.0 / 48)...(1.0 / 18)

    private(set) var period: Double?
    /// 实际秒数：算不过来时画面整体晚一点放，补的帧才赶得上
    private(set) var delay = 0.0
    private(set) var last: Double?
    private var gaps: [Double] = []

    mutating func arrived(_ t: Double) -> Link {
        guard let last, t > last, t - last <= 0.25 else {
            self.last = t; gaps = []; period = nil
            return .restart
        }
        let gap = t - last
        self.last = t
        gaps.append(gap)
        if gaps.count > 8 { gaps.removeFirst() }
        guard gaps.count >= 4 else { return .single }
        let median = gaps.sorted()[gaps.count / 2]
        period = median
        return gap < median * 1.5 ? .follows(mid: t - gap / 2) : .single
    }

    func canInterpolate(rate: Double) -> Bool {
        guard let period, rate > 0 else { return false }
        return Self.realPeriods.contains(period / rate)
    }

    /// 补出来的帧晚了这么多秒：以后整体多等一点
    mutating func late(by seconds: Double) {
        delay = min(Self.maxDelay, delay + max(seconds, 0) + 0.003)
    }

    /// 换视频时保留学到的等待时间，省得每条都从头卡一下
    mutating func restart() { last = nil; gaps = []; period = nil }
}

/// 赶不赶得上的统计：四成以上没赶上就别补了
struct DYFrameScore {
    static let window = 120
    private(set) var pairs = 0, missed = 0
    private(set) var totalPairs = 0, totalMissed = 0
    private(set) var milliseconds = 0.0

    mutating func pair() { pairs += 1; totalPairs += 1 }
    mutating func miss() { missed += 1; totalMissed += 1 }
    mutating func took(_ ms: Double) { milliseconds += milliseconds == 0 ? ms : (ms - milliseconds) * 0.1 }

    /// 每满一窗判一次；true = 太慢
    mutating func tooSlow() -> Bool {
        guard pairs >= Self.window else { return false }
        defer { pairs = 0; missed = 0 }
        return missed * 5 > pairs * 2
    }
}
