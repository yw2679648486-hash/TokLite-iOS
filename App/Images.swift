import CoreImage
import ImageIO
import SwiftUI
import UIKit

/// 图片：按要显示的大小解码，内存和磁盘各缓存一份
final class ImageStore: @unchecked Sendable {
    static let shared = ImageStore()
    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession
    private let context = CIContext(options: [.cacheIntermediates: false])

    private init() {
        memory.totalCostLimit = 90 << 20
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 300 << 20)
        c.requestCachePolicy = .returnCacheDataElseLoad
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 15
        c.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: c)
    }

    private func key(_ url: String, _ pixels: CGFloat, _ soft: Bool) -> NSString { "\(soft ? "soft" : "\(Int(pixels))")|\(url)" as NSString }
    func cached(_ url: String, pixels: CGFloat, soft: Bool) -> UIImage? { memory.object(forKey: key(url, pixels, soft)) }

    func load(_ url: String, pixels: CGFloat, soft: Bool, token: String?) async -> UIImage? {
        if let i = cached(url, pixels: pixels, soft: soft) { return i }
        guard let u = URL(string: url) else { return nil }
        var r = URLRequest(url: u)
        r.setValue("\(SITE)/", forHTTPHeaderField: "Referer")
        r.setValue(USER_AGENT, forHTTPHeaderField: "User-Agent")
        if let token, u.host?.hasSuffix(".tiktok.com") == true { r.setValue("tt_chain_token=\(token)", forHTTPHeaderField: "Cookie") }
        for n in 0..<2 {
            if n > 0 { try? await Task.sleep(for: .milliseconds(500)) }
            if Task.isCancelled { return nil }
            guard let (data, resp) = try? await session.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { continue }
            guard let i = soft ? blurred(data) : decode(data, pixels) else { return nil }
            let frames = i.images?.count ?? 1
            memory.setObject(i, forKey: key(url, pixels, soft), cost: Int(i.size.width * i.scale * i.size.height * i.scale) * 4 * frames)
            return i
        }
        return nil
    }

    private func thumb(_ s: CGImageSource, _ i: Int, _ pixels: CGFloat) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(s, i, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: pixels] as CFDictionary)
    }
    private func decode(_ data: Data, _ pixels: CGFloat) -> UIImage? {
        guard let s = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let n = CGImageSourceGetCount(s), type = CGImageSourceGetType(s) as String? ?? ""
        // 动图表情；HEIC 里的多张不是动画
        if n > 1, type.contains("gif") || type.contains("webp") || type.contains("png") {
            var frames: [UIImage] = [], total = 0.0
            for i in 0..<min(n, 60) {
                guard let c = thumb(s, i, min(pixels, 320)) else { continue }
                frames.append(UIImage(cgImage: c))
                let p = CGImageSourceCopyPropertiesAtIndex(s, i, nil) as? [CFString: Any]
                let g = (p?[kCGImagePropertyGIFDictionary] ?? p?[kCGImagePropertyWebPDictionary] ?? p?[kCGImagePropertyPNGDictionary]) as? [CFString: Any]
                let d = (g?["UnclampedDelayTime" as CFString] ?? g?["DelayTime" as CFString]) as? Double ?? 0.1
                total += d < 0.02 ? 0.1 : d
            }
            if frames.count > 1 { return UIImage.animatedImage(with: frames, duration: total) }
        }
        return thumb(s, 0, pixels).map { UIImage(cgImage: $0) }
    }
    /// 虚化的封面底图：只解一张小图、模糊一次，之后放大了贴上去。实时模糊每一帧都要整屏算一遍，很费电。
    private func blurred(_ data: Data) -> UIImage? {
        guard let s = CGImageSourceCreateWithData(data as CFData, nil), let c = thumb(s, 0, 72) else { return nil }
        let i = CIImage(cgImage: c)
        let b = i.clampedToExtent().applyingGaussianBlur(sigma: 4).cropped(to: i.extent)
        return context.createCGImage(b, from: i.extent).map { UIImage(cgImage: $0) }
    }

    var diskBytes: Int { session.configuration.urlCache?.currentDiskUsage ?? 0 }
    func clear() { memory.removeAllObjects(); session.configuration.urlCache?.removeAllCachedResponses() }
}

struct RemoteImage: View {
    let url: String?
    var fill = true
    /// 最长边最多多少像素
    var pixels: CGFloat = 500
    var soft = false
    @State private var shown: (url: String, image: UIImage)?

    var body: some View {
        let image = shown.flatMap { $0.url == url ? $0.image : nil } ?? url.flatMap { ImageStore.shared.cached($0, pixels: pixels, soft: soft) }
        Color.clear
            .overlay {
                if let image {
                    if image.images != nil { Moving(image: image, fill: fill) }
                    else { Image(uiImage: image).resizable().aspectRatio(contentMode: fill ? .fill : .fit) }
                }
            }
            .clipped()
            .task(id: url) {
                guard let url, shown?.url != url else { return }
                if let i = await ImageStore.shared.load(url, pixels: pixels, soft: soft, token: app.cookies.value("tt_chain_token")) { shown = (url, i) }
            }
    }
}

private struct Moving: UIViewRepresentable {
    let image: UIImage
    let fill: Bool
    func makeUIView(context: Context) -> UIImageView {
        let v = UIImageView()
        v.clipsToBounds = true
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return v
    }
    func updateUIView(_ v: UIImageView, context: Context) { v.contentMode = fill ? .scaleAspectFill : .scaleAspectFit; if v.image !== image { v.image = image } }
    func sizeThatFits(_ p: ProposedViewSize, uiView: UIImageView, context: Context) -> CGSize? { p.replacingUnspecifiedDimensions() }
}
