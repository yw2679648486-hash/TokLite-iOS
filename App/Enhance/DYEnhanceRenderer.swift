import CoreVideo
import Metal
import QuartzCore
#if canImport(MetalFX) && !targetEnvironment(simulator)
import MetalFX
#endif

/// 等着显示的一帧
struct DYEnhancedFrame {
    /// 缩小后补出来的帧用：前后两帧的原画面和缩小版，静止的地方把原画面的细节补回来，不会一帧清楚一帧糊
    struct Detail { let previous, current, previousLow, currentLow: CVPixelBuffer }
    let time: Double
    let buffer: CVPixelBuffer
    var detail: Detail?
    var made: Bool = false
    /// 缓冲里真正有画面的部分占多少（有的视频右边、下边有几行填充）
    var clean = CGSize(width: 1, height: 1)
}

struct DYEnhanceTarget {
    let layer: CAMetalLayer
    /// 画布像素尺寸
    let pixels: CGSize
    let crop: CGRect
    let video: CGSize
}

/// 把一帧画到 CAMetalLayer 上，需要时用 MetalFX 放大并锐化。只在处理队列上用
final class DYEnhanceRenderer {
    private struct Uniforms {
        var crop, clean, matrix: SIMD4<Float>
        var lumaA, chromaA, lumaB, texel: SIMD2<Float>
        var misc: SIMD4<Float>
    }

    static let format = MTLPixelFormat.bgra8Unorm
    static let device = MTLCreateSystemDefaultDevice()
    private let device: MTLDevice
    private let commands: MTLCommandQueue
    private let plain, detailed, sharpen: MTLRenderPipelineState
    private let cache: CVMetalTextureCache
    private var small: MTLTexture?
    private var large: MTLTexture?
    #if canImport(MetalFX) && !targetEnvironment(simulator)
    private var scaler: (any MTLFXSpatialScaler)?
    #endif
    private let lock = NSLock()
    private var inFlight = 0

    init?() {
        guard let device = Self.device, let commands = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.source, options: nil),
              let vertex = library.makeFunction(name: "dyVertex") else { return nil }
        func pipeline(_ name: String) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = vertex
            d.fragmentFunction = library.makeFunction(name: name)
            d.colorAttachments[0].pixelFormat = Self.format
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        guard let plain = pipeline("dyPlain"), let detailed = pipeline("dyDetailed"), let sharpen = pipeline("dySharpen"), let cache else { return nil }
        self.device = device; self.commands = commands
        self.plain = plain; self.detailed = detailed; self.sharpen = sharpen; self.cache = cache
    }

    /// 前面两帧还没画完就先不画，别把画布占满卡住
    var busy: Bool { lock.withLock { inFlight >= 2 } }

    func releaseTextures() {
        small = nil; large = nil
        #if canImport(MetalFX) && !targetEnvironment(simulator)
        scaler = nil
        #endif
        CVMetalTextureCacheFlush(cache, 0)
    }

    func draw(_ frame: DYEnhancedFrame, on target: DYEnhanceTarget, upscale: Bool, done: @escaping () -> Void) -> Bool {
        guard !busy, let a = planes(frame.buffer) else { return false }
        var keep: [CVMetalTexture] = a.keep
        var textures: [MTLTexture] = [a.luma, a.chroma]
        var lumaB = SIMD2<Float>(1, 0)
        var state = plain
        if let d = frame.detail, let p = planes(d.previous), let c = planes(d.current),
           let pl = planes(d.previousLow), let cl = planes(d.currentLow) {
            textures += [p.luma, c.luma, pl.luma, cl.luma]
            keep += p.keep + c.keep + pl.keep + cl.keep
            lumaB = Self.luma(d.current)
            state = detailed
        }
        guard let drawable = target.layer.nextDrawable(), let commands = commands.makeCommandBuffer() else { return false }
        var u = Uniforms(crop: .init(Float(target.crop.minX), Float(target.crop.minY), Float(target.crop.width), Float(target.crop.height)),
                         clean: .init(Float(frame.clean.width), Float(frame.clean.height), 0, 0),
                         matrix: Self.matrix(frame.buffer), lumaA: Self.luma(frame.buffer), chromaA: Self.chroma(frame.buffer),
                         lumaB: lumaB, texel: .zero, misc: .zero)
        let out = drawable.texture
        if upscale {
            // 先按画面本来的大小画出来，再放大到屏幕大小
            let reference = frame.detail?.current ?? frame.buffer
            let w = min(out.width, max(1, Int(Double(CVPixelBufferGetWidth(reference)) * frame.clean.width * target.crop.width)))
            let h = min(out.height, max(1, Int(Double(CVPixelBufferGetHeight(reference)) * frame.clean.height * target.crop.height)))
            guard let input = smallTexture(w, h) else { return false }
            pass(commands, state, textures, &u, to: input)
            let scaled = enlarge(input, width: out.width, height: out.height, commands) ?? input
            u.texel = .init(1 / Float(scaled.width), 1 / Float(scaled.height))
            u.misc.x = 0.35
            pass(commands, sharpen, [scaled], &u, to: out)
        } else {
            pass(commands, state, textures, &u, to: out)
        }
        lock.withLock { inFlight += 1 }
        let held = (keep, frame)
        commands.addCompletedHandler { [weak self] _ in
            withExtendedLifetime(held) {}
            self?.lock.withLock { self?.inFlight -= 1 }
            done()
        }
        commands.present(drawable)
        commands.commit()
        return true
    }

    private func pass(_ commands: MTLCommandBuffer, _ state: MTLRenderPipelineState, _ textures: [MTLTexture],
                      _ u: inout Uniforms, to texture: MTLTexture) {
        let d = MTLRenderPassDescriptor()
        d.colorAttachments[0].texture = texture
        d.colorAttachments[0].loadAction = .dontCare
        d.colorAttachments[0].storeAction = .store
        guard let e = commands.makeRenderCommandEncoder(descriptor: d) else { return }
        e.setRenderPipelineState(state)
        e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        for (i, t) in textures.enumerated() { e.setFragmentTexture(t, index: i) }
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        e.endEncoding()
    }

    // MARK: 放大

    private func smallTexture(_ w: Int, _ h: Int) -> MTLTexture? {
        if let small, small.width == w, small.height == h { return small }
        var usage: MTLTextureUsage = [.renderTarget, .shaderRead]
        #if canImport(MetalFX) && !targetEnvironment(simulator)
        scaler = nil
        usage.insert(.shaderWrite)
        #endif
        small = texture(w, h, usage)
        return small
    }

    private func texture(_ w: Int, _ h: Int, _ usage: MTLTextureUsage) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.format, width: w, height: h, mipmapped: false)
        d.usage = usage
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    /// 放不大（系统不支持，或画面本来就不比屏幕小）返回 nil，由最后一步直接拉伸
    private func enlarge(_ input: MTLTexture, width: Int, height: Int, _ commands: MTLCommandBuffer) -> MTLTexture? {
        #if canImport(MetalFX) && !targetEnvironment(simulator)
        guard width > input.width, height > input.height, MTLFXSpatialScalerDescriptor.supportsDevice(device) else { return nil }
        if scaler == nil || scaler?.outputWidth != width || scaler?.outputHeight != height {
            let d = MTLFXSpatialScalerDescriptor()
            d.inputWidth = input.width; d.inputHeight = input.height
            d.outputWidth = width; d.outputHeight = height
            d.colorTextureFormat = Self.format; d.outputTextureFormat = Self.format
            d.colorProcessingMode = .perceptual
            scaler = d.makeSpatialScaler(device: device)
            large = scaler.flatMap { texture(width, height, $0.outputTextureUsage.union(.shaderRead)) }
        }
        guard let scaler, let large, input.usage.isSuperset(of: scaler.colorTextureUsage) else { return nil }
        scaler.colorTexture = input
        scaler.inputContentWidth = input.width; scaler.inputContentHeight = input.height
        scaler.outputTexture = large
        scaler.encode(commandBuffer: commands)
        return large
        #else
        return nil
        #endif
    }

    // MARK: 像素缓冲 → 纹理

    private func planes(_ buffer: CVPixelBuffer) -> (luma: MTLTexture, chroma: MTLTexture, keep: [CVMetalTexture])? {
        guard CVPixelBufferGetPlaneCount(buffer) == 2 else { return nil }
        func plane(_ i: Int, _ format: MTLPixelFormat) -> (MTLTexture, CVMetalTexture)? {
            var t: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, buffer, nil, format,
                                                      CVPixelBufferGetWidthOfPlane(buffer, i), CVPixelBufferGetHeightOfPlane(buffer, i), i, &t)
            guard let t, let m = CVMetalTextureGetTexture(t) else { return nil }
            return (m, t)
        }
        guard let y = plane(0, .r8Unorm), let c = plane(1, .rg8Unorm) else { return nil }
        return (y.0, c.0, [y.1, c.1])
    }

    private static func isFull(_ b: CVPixelBuffer) -> Bool {
        CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    }
    private static func luma(_ b: CVPixelBuffer) -> SIMD2<Float> { isFull(b) ? .init(1, 0) : .init(255 / 219, -16 / 219) }
    private static func chroma(_ b: CVPixelBuffer) -> SIMD2<Float> {
        isFull(b) ? .init(1, -128 / 255) : .init(255 / 224, -128 / 224)
    }
    private static func matrix(_ b: CVPixelBuffer) -> SIMD4<Float> {
        let tag = CVBufferCopyAttachment(b, kCVImageBufferYCbCrMatrixKey, nil) as? String
        return tag == kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String
            ? .init(1.402, 0.344136, 0.714136, 1.772) : .init(1.5748, 0.187324, 0.468124, 1.8556)
    }

    /// 只画普通色域的画面；HDR 和广色域交回给系统画面层
    static func plainColor(_ b: CVPixelBuffer) -> Bool {
        func tag(_ k: CFString) -> String? { CVBufferCopyAttachment(b, k, nil) as? String }
        let curve = tag(kCVImageBufferTransferFunctionKey)
        if curve == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String
            || curve == kCVImageBufferTransferFunction_ITU_R_2100_HLG as String { return false }
        let primaries = tag(kCVImageBufferColorPrimariesKey)
        return primaries != kCVImageBufferColorPrimaries_ITU_R_2020 as String
            && primaries != kCVImageBufferColorPrimaries_P3_D65 as String
    }

    // 运行时编译：编译机不一定装了 Metal 工具链
    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Uniforms { float4 crop, clean, matrix; float2 lumaA, chromaA, lumaB, texel; float4 misc; };
    struct V { float4 position [[position]]; float2 uv; float2 full; };
    constexpr sampler s(filter::linear, address::clamp_to_edge);

    vertex V dyVertex(uint id [[vertex_id]], constant Uniforms &u [[buffer(0)]]) {
        float2 p = float2(id & 1, id >> 1);
        V o;
        o.position = float4(p.x * 2 - 1, 1 - p.y * 2, 0, 1);
        o.uv = (u.crop.xy + p * u.crop.zw) * u.clean.xy;
        o.full = p;
        return o;
    }
    static float3 rgb(float y, float2 c, constant Uniforms &u) {
        return saturate(float3(y + u.matrix.x * c.y, y - u.matrix.y * c.x - u.matrix.z * c.y, y + u.matrix.w * c.x));
    }
    fragment float4 dyPlain(V in [[stage_in]], constant Uniforms &u [[buffer(0)]],
                            texture2d<float> luma [[texture(0)]], texture2d<float> chroma [[texture(1)]]) {
        float y = luma.sample(s, in.uv).r * u.lumaA.x + u.lumaA.y;
        float2 c = chroma.sample(s, in.uv).rg * u.chromaA.x + u.chromaA.y;
        return float4(rgb(y, c, u), 1);
    }
    fragment float4 dyDetailed(V in [[stage_in]], constant Uniforms &u [[buffer(0)]],
                               texture2d<float> luma [[texture(0)]], texture2d<float> chroma [[texture(1)]],
                               texture2d<float> before [[texture(2)]], texture2d<float> after [[texture(3)]],
                               texture2d<float> beforeLow [[texture(4)]], texture2d<float> afterLow [[texture(5)]]) {
        float y = luma.sample(s, in.uv).r * u.lumaA.x + u.lumaA.y;
        float2 c = chroma.sample(s, in.uv).rg * u.chromaA.x + u.chromaA.y;
        float a = before.sample(s, in.uv).r * u.lumaB.x + u.lumaB.y, b = after.sample(s, in.uv).r * u.lumaB.x + u.lumaB.y;
        float al = beforeLow.sample(s, in.uv).r * u.lumaA.x + u.lumaA.y, bl = afterLow.sample(s, in.uv).r * u.lumaA.x + u.lumaA.y;
        // 前后两帧几乎一样的地方才补细节；动的地方补了会有重影
        float still = 1 - smoothstep(0.015, 0.06, abs(al - bl));
        y += still * 0.5 * ((a - al) + (b - bl));
        return float4(rgb(y, c, u), 1);
    }
    // 只加强本来就有的边缘，亮暗两头自动收力，不出白边
    fragment float4 dySharpen(V in [[stage_in]], constant Uniforms &u [[buffer(0)]], texture2d<float> image [[texture(0)]]) {
        float3 c = image.sample(s, in.full).rgb;
        float3 n = image.sample(s, in.full - float2(0, u.texel.y)).rgb, d = image.sample(s, in.full + float2(0, u.texel.y)).rgb;
        float3 w = image.sample(s, in.full - float2(u.texel.x, 0)).rgb, e = image.sample(s, in.full + float2(u.texel.x, 0)).rgb;
        float3 lo = min(c, min(min(n, d), min(w, e))), hi = max(c, max(max(n, d), max(w, e)));
        float3 k = sqrt(saturate(min(lo, 1 - hi) / max(hi, 1e-4))) * (-1 / mix(8.0, 5.0, u.misc.x));
        return float4(saturate((c + (n + d + w + e) * k) / (1 + 4 * k)), 1);
    }
    """
}
