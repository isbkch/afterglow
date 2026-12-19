import AppKit
import AfterglowCore
import Foundation
import Metal
import MetalKit
import QuartzCore
import SwiftUI
import simd

/// Must match `SceneUniforms` in Shaders/Scene.metal byte for byte.
struct SceneUniforms {
    var viewportTime: SIMD4<Float>
    var view: SIMD4<Float>
    var isolationHover: SIMD4<Float>
    var selection: SIMD4<Float>
    var pointer: SIMD4<Float>

    static let byteCount = MemoryLayout<SceneUniforms>.stride
}

private struct SceneValues {
    var viewStart: Float
    var viewEnd: Float
    var litUntil: Float
    var isolationIndex: Float
    var isolationWeight: Float
    var hoverMinute: Float
    var hoverWeight: Float
    var selStart: Float
    var selEnd: Float
    var selWeight: Float
    var pointerX: Float
    var pointerY: Float
}

/// Critically damped spring using the smooth-damp update; no overshoot, stable for any step.
private struct SmoothSpring {
    var value: Float = 0
    var velocity: Float = 0

    mutating func snap(_ v: Float) {
        value = v
        velocity = 0
    }

    mutating func update(target: Float, dt: Float, smoothTime: Float) {
        let omega = 2.0 / max(smoothTime, 0.001)
        let x = omega * dt
        let expFactor = 1.0 / (1.0 + x + 0.48 * x * x + 0.235 * x * x * x)
        let change = value - target
        let temp = (velocity + omega * change) * dt
        velocity = (velocity - omega * temp) * expFactor
        value = target + (change + temp) * expFactor
    }
}

@MainActor
final class SceneRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let scenePipeline: MTLRenderPipelineState
    private let bloomDownPipeline: MTLRenderPipelineState
    private let bloomUpPipeline: MTLRenderPipelineState
    private let compositePipeline: MTLRenderPipelineState

    weak var state: SceneState?

    private var easedViewStart = SmoothSpring()
    private var easedViewEnd = SmoothSpring()
    private var easedLitUntil = SmoothSpring()
    private var easedIsolationIndex = SmoothSpring()
    private var easedIsolationWeight = SmoothSpring()
    private var easedHoverMinute = SmoothSpring()
    private var easedHoverWeight = SmoothSpring()
    private var easedSelStart = SmoothSpring()
    private var easedSelEnd = SmoothSpring()
    private var easedSelWeight = SmoothSpring()
    private var easedPointerX = SmoothSpring()
    private var easedPointerY = SmoothSpring()
    private var initialized = false
    private var sceneTime: Float = 0
    private var lastFrameTime: CFTimeInterval = 0

    private var todayTexture: MTLTexture?
    private var yesterdayTexture: MTLTexture?
    private var previousToday: MTLTexture?
    private var previousYesterday: MTLTexture?
    private var lastDataVersion = -1
    private var crossfadeStart: CFTimeInterval = 0
    private var crossfadeActive = false

    private var renderWidth = 0
    private var renderHeight = 0
    private var renderStorageMode: MTLStorageMode = .private
    private var hdrTexture: MTLTexture?
    /// Half resolution down to 1/64, each level half the one before.
    private var bloomLevels: [MTLTexture] = []
    private(set) var lastGPUTime: CFTimeInterval = 0

    init?(device: MTLDevice, library: MTLLibrary) {
        assert(MemoryLayout<SceneUniforms>.stride == 80, "SceneUniforms must match Scene.metal (80 bytes)")
        guard let queue = device.makeCommandQueue() else { return nil }
        let format = MTLPixelFormat.rgba16Float
        guard let scene = Self.makePipeline(device: device, library: library, fragment: "sceneFragment", format: format),
              let bloomDown = Self.makePipeline(device: device, library: library, fragment: "bloomDownFragment", format: format),
              let bloomUp = Self.makePipeline(device: device, library: library, fragment: "bloomUpFragment", format: format, additive: true),
              let composite = Self.makePipeline(device: device, library: library, fragment: "compositeFragment", format: format) else {
            return nil
        }
        self.device = device
        self.commandQueue = queue
        self.scenePipeline = scene
        self.bloomDownPipeline = bloomDown
        self.bloomUpPipeline = bloomUp
        self.compositePipeline = composite
        super.init()
    }

    static func loadLibrary(device: MTLDevice) -> MTLLibrary? {
        if let url = Bundle.main.url(forResource: "Scene", withExtension: "metallib"),
           let library = try? device.makeLibrary(URL: url) {
            return library
        }
        if let path = ProcessInfo.processInfo.environment["AFTERGLOW_METALLIB"], !path.isEmpty,
           FileManager.default.fileExists(atPath: path),
           let library = try? device.makeLibrary(URL: URL(fileURLWithPath: path)) {
            return library
        }
        return nil
    }

    private static func makePipeline(
        device: MTLDevice,
        library: MTLLibrary,
        fragment: String,
        format: MTLPixelFormat,
        additive: Bool = false) -> MTLRenderPipelineState?
    {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "sceneVertex")
        descriptor.fragmentFunction = library.makeFunction(name: fragment)
        descriptor.colorAttachments[0].pixelFormat = format
        if additive {
            descriptor.colorAttachments[0].isBlendingEnabled = true
            descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
            descriptor.colorAttachments[0].destinationRGBBlendFactor = .one
        }
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // Render targets are rebuilt lazily in draw(in:) when the drawable size changes.
    }

    func draw(in view: MTKView) {
        guard let state,
              let drawable = view.currentDrawable,
              let passDescriptor = view.currentRenderPassDescriptor else { return }
        let width = Int(view.drawableSize.width.rounded())
        let height = Int(view.drawableSize.height.rounded())
        guard width > 0, height > 0 else { return }

        let now = CACurrentMediaTime()
        let dt: Float = lastFrameTime > 0 ? Float(min(max(now - lastFrameTime, 0.0), 0.1)) : 1.0 / 60.0
        lastFrameTime = now

        if !initialized {
            snapToTargets(state: state)
            initialized = true
        }
        if !state.reduceMotion {
            sceneTime += dt
        }
        updateSprings(state: state, dt: dt)
        syncDataTextures(state: state, now: now)
        guard ensureTargets(width: width, height: height, storageMode: .private) else { return }

        let crossfade = currentCrossfade(now: now)
        let values = liveValues()
        let uniforms = makeUniforms(
            width: Float(width),
            height: Float(height),
            time: sceneTime,
            crossfade: crossfade,
            headroom: currentHeadroom(for: view),
            values: values)
        guard let commandBuffer = commandQueue.makeCommandBuffer() else { return }
        encodeFrame(commandBuffer: commandBuffer, uniforms: uniforms, outputPassDescriptor: passDescriptor)
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    // MARK: - Easing

    private func snapToTargets(state: SceneState) {
        easedViewStart.snap(Float(state.viewStart))
        easedViewEnd.snap(Float(state.viewEnd))
        easedLitUntil.snap(Float(state.litUntil))

        if let slot = state.isolatedSlot {
            easedIsolationIndex.snap(Float(slot))
            easedIsolationWeight.snap(1)
        } else {
            easedIsolationIndex.snap(0)
            easedIsolationWeight.snap(0)
        }

        if let hover = state.hoverMinute {
            easedHoverMinute.snap(Float(hover))
            easedHoverWeight.snap(1)
        } else {
            easedHoverMinute.snap(0)
            easedHoverWeight.snap(0)
        }

        if let range = state.selection {
            easedSelStart.snap(Float(range.lowerBound))
            easedSelEnd.snap(Float(range.upperBound))
            easedSelWeight.snap(1)
        } else {
            easedSelStart.snap(0)
            easedSelEnd.snap(0)
            easedSelWeight.snap(0)
        }

        if !state.reduceMotion, let pointer = state.pointer {
            easedPointerX.snap(Float(pointer.x) - 0.5)
            easedPointerY.snap(Float(pointer.y) - 0.5)
        } else {
            easedPointerX.snap(0)
            easedPointerY.snap(0)
        }
    }

    private func updateSprings(state: SceneState, dt: Float) {
        easedViewStart.update(target: Float(state.viewStart), dt: dt, smoothTime: 0.35)
        easedViewEnd.update(target: Float(state.viewEnd), dt: dt, smoothTime: 0.35)
        easedLitUntil.update(target: Float(state.litUntil), dt: dt, smoothTime: 0.25)

        if let slot = state.isolatedSlot {
            easedIsolationIndex.snap(Float(slot))
            easedIsolationWeight.update(target: 1, dt: dt, smoothTime: 0.25)
        } else {
            easedIsolationWeight.update(target: 0, dt: dt, smoothTime: 0.25)
        }

        if let hover = state.hoverMinute {
            if easedHoverWeight.value < 0.02 {
                easedHoverMinute.snap(Float(hover))
            }
            easedHoverMinute.update(target: Float(hover), dt: dt, smoothTime: 0.04)
            easedHoverWeight.update(target: 1, dt: dt, smoothTime: 0.25)
        } else {
            easedHoverWeight.update(target: 0, dt: dt, smoothTime: 0.25)
        }

        if let range = state.selection {
            let low = Float(range.lowerBound)
            let high = Float(range.upperBound)
            if easedSelWeight.value < 0.02 {
                easedSelStart.snap(low)
                easedSelEnd.snap(high)
            }
            easedSelStart.update(target: low, dt: dt, smoothTime: 0.05)
            easedSelEnd.update(target: high, dt: dt, smoothTime: 0.05)
            easedSelWeight.update(target: 1, dt: dt, smoothTime: 0.25)
        } else {
            easedSelWeight.update(target: 0, dt: dt, smoothTime: 0.25)
        }

        if !state.reduceMotion, let pointer = state.pointer {
            easedPointerX.update(target: Float(pointer.x) - 0.5, dt: dt, smoothTime: 0.25)
            easedPointerY.update(target: Float(pointer.y) - 0.5, dt: dt, smoothTime: 0.25)
        } else {
            easedPointerX.update(target: 0, dt: dt, smoothTime: 0.25)
            easedPointerY.update(target: 0, dt: dt, smoothTime: 0.25)
        }
    }

    private func liveValues() -> SceneValues {
        SceneValues(
            viewStart: easedViewStart.value,
            viewEnd: easedViewEnd.value,
            litUntil: easedLitUntil.value,
            isolationIndex: easedIsolationIndex.value.rounded(),
            isolationWeight: clamp01(easedIsolationWeight.value),
            hoverMinute: easedHoverMinute.value,
            hoverWeight: clamp01(easedHoverWeight.value),
            selStart: easedSelStart.value,
            selEnd: easedSelEnd.value,
            selWeight: clamp01(easedSelWeight.value),
            pointerX: easedPointerX.value,
            pointerY: easedPointerY.value)
    }

    private func snapshotValues(state: SceneState) -> SceneValues {
        let isoSlot = state.isolatedSlot
        let selection = state.selection
        var pointerX: Float = 0
        var pointerY: Float = 0
        if !state.reduceMotion, let pointer = state.pointer {
            pointerX = Float(pointer.x) - 0.5
            pointerY = Float(pointer.y) - 0.5
        }
        return SceneValues(
            viewStart: Float(state.viewStart),
            viewEnd: Float(state.viewEnd),
            litUntil: Float(state.litUntil),
            isolationIndex: isoSlot.map { Float($0) } ?? 0,
            isolationWeight: isoSlot == nil ? 0 : 1,
            hoverMinute: Float(state.hoverMinute ?? 0),
            hoverWeight: state.hoverMinute == nil ? 0 : 1,
            selStart: Float(selection?.lowerBound ?? 0),
            selEnd: Float(selection?.upperBound ?? 0),
            selWeight: selection == nil ? 0 : 1,
            pointerX: pointerX,
            pointerY: pointerY)
    }

    private func clamp01(_ v: Float) -> Float {
        min(max(v, 0), 1)
    }

    // MARK: - Data textures

    private func makeDataTexture(_ data: SceneData) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg32Float,
            width: Slots.bins,
            height: Slots.count + 1,
            mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        var pixels = [SIMD2<Float>](repeating: .zero, count: Slots.bins * (Slots.count + 1))
        let count = min(data.values.count, Slots.bins * Slots.count)
        if count > 0 {
            pixels.replaceSubrange(0..<count, with: data.values[0..<count])
        }
        // Last row: which slots have light within reach of each minute, so the shader skips the rest.
        // The shader sways light by at most 5.2 minutes and reads the next bin over.
        let reach = 7
        for slot in 0..<Slots.count {
            for minute in 0..<Slots.bins where pixels[slot * Slots.bins + minute].x > 0.002 {
                for near in max(0, minute - reach)...min(Slots.bins - 1, minute + reach) {
                    let index = Slots.count * Slots.bins + near
                    pixels[index].x = Float(Int(pixels[index].x) | (1 << slot))
                }
            }
        }
        pixels.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.replace(
                region: MTLRegionMake2D(0, 0, Slots.bins, Slots.count + 1),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: Slots.bins * MemoryLayout<SIMD2<Float>>.stride)
        }
        return texture
    }

    private func syncDataTextures(state: SceneState, now: CFTimeInterval) {
        let version = state.dataVersion
        if todayTexture == nil {
            todayTexture = makeDataTexture(state.today)
            yesterdayTexture = makeDataTexture(state.yesterday)
            lastDataVersion = version
            return
        }
        guard version != lastDataVersion else { return }
        let newToday = makeDataTexture(state.today) ?? todayTexture
        let newYesterday = makeDataTexture(state.yesterday) ?? yesterdayTexture
        if crossfadeActive && (now - crossfadeStart) < 0.45 {
            // A follow-up change right after the first keeps the original previous pair fading out.
            todayTexture = newToday
            yesterdayTexture = newYesterday
        } else {
            previousToday = todayTexture
            previousYesterday = yesterdayTexture
            todayTexture = newToday
            yesterdayTexture = newYesterday
            crossfadeStart = now
            crossfadeActive = true
        }
        lastDataVersion = version
    }

    private func currentCrossfade(now: CFTimeInterval) -> Float {
        guard crossfadeActive else { return 1 }
        let t = Float((now - crossfadeStart) / 0.9)
        if t >= 1 {
            crossfadeActive = false
            previousToday = nil
            previousYesterday = nil
            return 1
        }
        let s = clamp01(t)
        return s * s * (3 - 2 * s)
    }

    // MARK: - Targets and uniforms

    private func makeTarget(width: Int, height: Int, storageMode: MTLStorageMode) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = storageMode
        return device.makeTexture(descriptor: descriptor)
    }

    @discardableResult
    private func ensureTargets(width: Int, height: Int, storageMode: MTLStorageMode) -> Bool {
        if renderWidth == width && renderHeight == height && renderStorageMode == storageMode && hdrTexture != nil {
            return true
        }
        guard let hdr = makeTarget(width: width, height: height, storageMode: storageMode) else { return false }
        var levels: [MTLTexture] = []
        for level in 1...6 {
            guard let texture = makeTarget(
                width: max(1, width >> level), height: max(1, height >> level), storageMode: storageMode) else { return false }
            levels.append(texture)
        }
        hdrTexture = hdr
        bloomLevels = levels
        renderWidth = width
        renderHeight = height
        renderStorageMode = storageMode
        return true
    }

    private func makeUniforms(
        width: Float,
        height: Float,
        time: Float,
        crossfade: Float,
        headroom: Float,
        values: SceneValues) -> SceneUniforms
    {
        SceneUniforms(
            viewportTime: SIMD4<Float>(width, height, time, Float(SceneState.horizon)),
            view: SIMD4<Float>(values.viewStart, values.viewEnd, values.litUntil, crossfade),
            isolationHover: SIMD4<Float>(values.isolationIndex, values.isolationWeight, values.hoverMinute, values.hoverWeight),
            selection: SIMD4<Float>(values.selStart, values.selEnd, values.selWeight, max(headroom, 1)),
            pointer: SIMD4<Float>(values.pointerX * 12, values.pointerY * 12, 0, 0))
    }

    private func currentHeadroom(for view: MTKView) -> Float {
        let screen = view.window?.screen ?? NSScreen.main
        let value = screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1
        return Float(max(1, value))
    }

    private static func passDescriptor(for texture: MTLTexture, load: MTLLoadAction = .dontCare) -> MTLRenderPassDescriptor {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = texture
        descriptor.colorAttachments[0].loadAction = load
        descriptor.colorAttachments[0].storeAction = .store
        return descriptor
    }

    // MARK: - Encoding

    private func encodeFrame(
        commandBuffer: MTLCommandBuffer,
        uniforms: SceneUniforms,
        outputPassDescriptor: MTLRenderPassDescriptor)
    {
        let width = renderWidth
        let height = renderHeight
        guard let hdr = hdrTexture, let bloom = bloomLevels.first,
              let today = todayTexture, let yesterday = yesterdayTexture else { return }

        let crossfade = uniforms.view.w
        let todayPrevious = (crossfade < 0.999 ? previousToday : nil) ?? today
        let yesterdayPrevious = (crossfade < 0.999 ? previousYesterday : nil) ?? yesterday

        var sceneUniforms = uniforms
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: Self.passDescriptor(for: hdr)) {
            encoder.setRenderPipelineState(scenePipeline)
            encoder.setFragmentBytes(&sceneUniforms, length: SceneUniforms.byteCount, index: 0)
            encoder.setFragmentTexture(today, index: 0)
            encoder.setFragmentTexture(todayPrevious, index: 1)
            encoder.setFragmentTexture(yesterday, index: 2)
            encoder.setFragmentTexture(yesterdayPrevious, index: 3)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }

        var source = hdr
        for level in bloomLevels {
            encodeBloom(commandBuffer, pipeline: bloomDownPipeline, from: source, to: level, load: .dontCare)
            source = level
        }
        for index in stride(from: bloomLevels.count - 2, through: 0, by: -1) {
            encodeBloom(commandBuffer, pipeline: bloomUpPipeline, from: bloomLevels[index + 1], to: bloomLevels[index], load: .load)
        }

        var compositeParams = SIMD4<Float>(1 / Float(width), 1 / Float(height), 0.048, max(uniforms.selection.w, 1))
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: outputPassDescriptor) {
            encoder.setRenderPipelineState(compositePipeline)
            encoder.setFragmentBytes(&compositeParams, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            encoder.setFragmentTexture(hdr, index: 0)
            encoder.setFragmentTexture(bloom, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
    }

    private func encodeBloom(
        _ commandBuffer: MTLCommandBuffer, pipeline: MTLRenderPipelineState,
        from source: MTLTexture, to target: MTLTexture, load: MTLLoadAction)
    {
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: Self.passDescriptor(for: target, load: load)) else { return }
        var params = SIMD4<Float>(
            1 / Float(target.width), 1 / Float(target.height), 1 / Float(source.width), 1 / Float(source.height))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.setFragmentTexture(source, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    // MARK: - Offscreen snapshot

    func renderSnapshot(state: SceneState, width: Int, height: Int, time: Float) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        guard ensureTargets(width: width, height: height, storageMode: .shared) else { return nil }
        guard let output = makeTarget(width: width, height: height, storageMode: .shared) else { return nil }
        let today = makeDataTexture(state.today) ?? todayTexture
        let yesterday = makeDataTexture(state.yesterday) ?? yesterdayTexture
        guard let today, let yesterday else { return nil }
        todayTexture = today
        yesterdayTexture = yesterday
        previousToday = nil
        previousYesterday = nil
        crossfadeActive = false
        lastDataVersion = state.dataVersion

        let uniforms = makeUniforms(
            width: Float(width),
            height: Float(height),
            time: time,
            crossfade: 1,
            headroom: 1,
            values: snapshotValues(state: state))
        guard let commandBuffer = commandQueue.makeCommandBuffer() else { return nil }
        encodeFrame(
            commandBuffer: commandBuffer,
            uniforms: uniforms,
            outputPassDescriptor: Self.passDescriptor(for: output))
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed else { return nil }
        lastGPUTime = commandBuffer.gpuEndTime - commandBuffer.gpuStartTime
        return makeImage(from: output)
    }

    private func makeImage(from texture: MTLTexture) -> CGImage? {
        let width = texture.width
        let height = texture.height
        let pixelCount = width * height
        var raw = [UInt16](repeating: 0, count: pixelCount * 4)
        raw.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            texture.getBytes(
                base,
                bytesPerRow: width * 8,
                from: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0)
        }
        var pixels = [UInt8](repeating: 255, count: pixelCount * 4)
        for i in 0..<pixelCount {
            let r = Float(Float16(bitPattern: raw[i * 4]))
            let g = Float(Float16(bitPattern: raw[i * 4 + 1]))
            let b = Float(Float16(bitPattern: raw[i * 4 + 2]))
            pixels[i * 4] = Self.srgbEncode(r)
            pixels[i * 4 + 1] = Self.srgbEncode(g)
            pixels[i * 4 + 2] = Self.srgbEncode(b)
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.displayP3),
              let image = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent) else {
            return nil
        }
        return image
    }

    private static func srgbEncode(_ value: Float) -> UInt8 {
        let x = min(max(value, 0), 1)
        let encoded: Float = x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055
        return UInt8(max(0, min(255, (encoded * 255).rounded())))
    }
}

/// MTKView that lets mouse events fall through to the SwiftUI overlays above it.
final class SceneMetalView: MTKView {
    var renderer: SceneRenderer?
    private var observers: [NSObjectProtocol] = []

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        installObservers()
        updatePacing()
    }

    func configure() {
        colorPixelFormat = .rgba16Float
        depthStencilPixelFormat = .invalid
        clearColor = MTLClearColor(red: 0.002, green: 0.004, blue: 0.01, alpha: 1)
        preferredFramesPerSecond = 60
        isPaused = false
        enableSetNeedsDisplay = false
        autoResizeDrawable = true
        wantsLayer = true
        if let metalLayer = layer as? CAMetalLayer {
            metalLayer.pixelFormat = .rgba16Float
            metalLayer.wantsExtendedDynamicRangeContent = true
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            metalLayer.isOpaque = true
        }
    }

    private func installObservers() {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
        observers.removeAll()
        let center = NotificationCenter.default
        if let window {
            let windowEvents: [Notification.Name] = [
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
            ]
            for name in windowEvents {
                let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.updatePacing()
                    }
                }
                observers.append(token)
            }
        }
        for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
            let token = center.addObserver(forName: name, object: NSApp, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updatePacing()
                }
            }
            observers.append(token)
        }
    }

    private func updatePacing() {
        let window = self.window
        let visible = window?.occlusionState.contains(.visible) ?? false
        let minimized = window?.isMiniaturized ?? false
        let hidden = NSApp?.isHidden ?? false
        let shouldPause = !(visible && !minimized && !hidden)
        if isPaused != shouldPause {
            isPaused = shouldPause
        }
        let fps = (window?.isKeyWindow ?? false) ? 60 : 30
        if preferredFramesPerSecond != fps {
            preferredFramesPerSecond = fps
        }
    }
}

private final class FallbackSceneView: NSView {
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedRed: 0.012, green: 0.018, blue: 0.032, alpha: 1).setFill()
        dirtyRect.fill()
    }
}

/// Draws `SceneState` with Metal, full bleed.
struct SceneView: NSViewRepresentable {
    let state: SceneState

    func makeNSView(context: Context) -> NSView {
        guard let device = MTLCreateSystemDefaultDevice(),
              let library = SceneRenderer.loadLibrary(device: device),
              let renderer = SceneRenderer(device: device, library: library) else {
            return FallbackSceneView()
        }
        let view = SceneMetalView(frame: .zero, device: device)
        view.configure()
        view.renderer = renderer
        view.delegate = renderer
        renderer.state = state
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? SceneMetalView else { return }
        view.renderer?.state = state
    }
}

enum SceneSnapshot {
    @MainActor private static var cachedRenderer: SceneRenderer?
    @MainActor private(set) static var lastGPUTime: CFTimeInterval = 0

    /// Renders one settled frame off screen, for previews, the icon and review.
    @MainActor static func render(state: SceneState, size: CGSize, time: Float) -> CGImage? {
        let width = max(1, Int(size.width.rounded()))
        let height = max(1, Int(size.height.rounded()))
        if cachedRenderer == nil,
           let device = MTLCreateSystemDefaultDevice(),
           let library = SceneRenderer.loadLibrary(device: device) {
            cachedRenderer = SceneRenderer(device: device, library: library)
        }
        guard let renderer = cachedRenderer else { return nil }
        let image = renderer.renderSnapshot(state: state, width: width, height: height, time: time)
        lastGPUTime = renderer.lastGPUTime
        return image
    }
}
