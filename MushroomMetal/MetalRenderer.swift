import Combine
import Darwin
import Foundation
import Metal
import MetalKit
import QuartzCore
import UIKit

protocol MetalRendererDelegate: AnyObject {
    func renderer(_ renderer: MetalRenderer, didSubmit frame: RendererFrameSubmission)
    func renderer(_ renderer: MetalRenderer, didComplete frame: RendererGPUCompletion)
    func renderer(_ renderer: MetalRenderer, didPresent frame: RendererPresentation)
}

struct RendererFrameSubmission: Sendable {
    let id: UInt64
    let cpuFrameTimeMs: Double
    let drawableSize: CGSize
}

struct RendererGPUCompletion: Sendable {
    let id: UInt64
    let gpuTimeMs: Double?
}

struct RendererPresentation: Sendable {
    let id: UInt64
    let presentedTime: Double
    let drawableSize: CGSize
}

struct OffscreenRenderConfiguration: Sendable {
    let preset: BenchmarkPreset
    let resolutionScale: ResolutionScale
    let drawableSize: CGSize
    let camera: CameraState
    let time: Float
}

struct OffscreenFrameResult: Sendable {
    let cpuEncodeTimeMs: Double
    let gpuTimeMs: Double?
    let drawableSize: CGSize
}

private struct ShaderUniforms {
    var viewport: SIMD4<Float>
    var origin: SIMD4<Float>
    var right: SIMD4<Float>
    var up: SIMD4<Float>
    var forward: SIMD4<Float>
    var params: SIMD4<Float>
}

final class MetalRenderer: NSObject, ObservableObject, MTKViewDelegate {
    let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let library: MTLLibrary
    private var pipelines: [BenchmarkPreset: MTLRenderPipelineState] = [:]
    private var attachedView: MTKView?
    private var offscreenTexture: MTLTexture?
    private let offscreenLock = NSLock()
    private let cameraLock = NSLock()
    private let presetLock = NSLock()
    private var cameraStateValue = CameraState.default
    private var frameCounter: UInt64 = 0
    private var previousDrawTime: CFTimeInterval?

    weak var delegate: MetalRendererDelegate?
    weak var cameraController: CameraController?

    @Published private(set) var currentPreset: BenchmarkPreset = .standard
    @Published private(set) var resolutionScale: ResolutionScale = .full
    @Published private(set) var drawableSize: CGSize = .zero

    init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device else {
            fatalError("Metal is unavailable on this device")
        }
        guard let queue = device.makeCommandQueue() else {
            fatalError("Unable to create a Metal command queue")
        }
        guard let library = try? device.makeDefaultLibrary(bundle: .main) else {
            fatalError("Unable to load the default Metal library")
        }

        self.device = device
        self.commandQueue = queue
        self.library = library
        super.init()

        do {
            try createPipelines()
        } catch {
            fatalError("Unable to create Metal pipelines: \(error)")
        }
    }

    func attach(to view: MTKView, cameraController: CameraController) {
        attachedView = view
        self.cameraController = cameraController
        view.device = device
        view.delegate = self
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.preferredFramesPerSecond = min(60, view.maximumFramesPerSecond)
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.autoResizeDrawable = false
        updateDrawableSize(for: view, scale: resolutionScale)
    }

    func setPreset(_ preset: BenchmarkPreset) {
        presetLock.lock()
        currentPreset = preset
        presetLock.unlock()
    }

    func setResolutionScale(_ scale: ResolutionScale) {
        resolutionScale = scale
        if let view = attachedView {
            updateDrawableSize(for: view, scale: scale)
        }
    }

    func setVisualRenderingPaused(_ paused: Bool) {
        attachedView?.isPaused = paused
    }

    func updateCamera(_ state: CameraState) {
        cameraLock.lock()
        cameraStateValue = state
        cameraLock.unlock()
    }

    func makeOffscreenConfiguration() -> OffscreenRenderConfiguration {
        presetLock.lock()
        let preset = currentPreset
        presetLock.unlock()
        cameraLock.lock()
        let camera = cameraStateValue
        cameraLock.unlock()

        let size = drawableSize.width > 0 && drawableSize.height > 0
            ? drawableSize
            : CGSize(width: 1024, height: 1024)
        return OffscreenRenderConfiguration(
            preset: preset,
            resolutionScale: resolutionScale,
            drawableSize: size,
            camera: camera,
            time: 0
        )
    }

    func renderOffscreen(configuration: OffscreenRenderConfiguration) -> OffscreenFrameResult? {
        offscreenLock.lock()
        defer { offscreenLock.unlock() }

        guard let pipeline = pipelines[configuration.preset],
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return nil
        }

        let width = max(1, Int(configuration.drawableSize.width.rounded()))
        let height = max(1, Int(configuration.drawableSize.height.rounded()))
        let texture = makeOffscreenTexture(width: width, height: height)
        guard let texture else { return nil }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            return nil
        }
        encoder.setRenderPipelineState(pipeline)
        var uniforms = makeUniforms(
            camera: configuration.camera,
            drawableSize: CGSize(width: width, height: height),
            time: configuration.time
        )
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        let cpuStart = CACurrentMediaTime()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        let cpuEnd = CACurrentMediaTime()

        let gpuTime: Double?
        if commandBuffer.gpuStartTime > 0, commandBuffer.gpuEndTime >= commandBuffer.gpuStartTime {
            gpuTime = (commandBuffer.gpuEndTime - commandBuffer.gpuStartTime) * 1000.0
        } else {
            gpuTime = nil
        }

        return OffscreenFrameResult(
            cpuEncodeTimeMs: (cpuEnd - cpuStart) * 1000.0,
            gpuTimeMs: gpuTime,
            drawableSize: CGSize(width: width, height: height)
        )
    }

    // MARK: MTKViewDelegate

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor else {
            return
        }

        let now = CACurrentMediaTime()
        if let previousDrawTime {
            cameraController?.advanceAutomatically(deltaTime: now - previousDrawTime)
        }
        previousDrawTime = now
        if let cameraController {
            updateCamera(cameraController.state)
        }

        presetLock.lock()
        let preset = currentPreset
        presetLock.unlock()
        guard let pipeline = pipelines[preset],
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            return
        }

        let frameID = nextFrameID()
        let cpuStart = CACurrentMediaTime()
        encoder.setRenderPipelineState(pipeline)
        cameraLock.lock()
        let camera = cameraStateValue
        cameraLock.unlock()
        var uniforms = makeUniforms(camera: camera, drawableSize: view.drawableSize, time: Float(now))
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        commandBuffer.present(drawable)
        let cpuEnd = CACurrentMediaTime()
        let size = view.drawableSize
        delegate?.renderer(
            self,
            didSubmit: RendererFrameSubmission(
                id: frameID,
                cpuFrameTimeMs: (cpuEnd - cpuStart) * 1000.0,
                drawableSize: size
            )
        )

        drawable.addPresentedHandler { [weak self] drawable in
            guard let self, drawable.presentedTime > 0 else { return }
            self.delegate?.renderer(
                self,
                didPresent: RendererPresentation(
                    id: frameID,
                    presentedTime: drawable.presentedTime,
                    drawableSize: size
                )
            )
        }

        commandBuffer.addCompletedHandler { [weak self] buffer in
            guard let self else { return }
            let gpuTime: Double?
            if buffer.gpuStartTime > 0, buffer.gpuEndTime >= buffer.gpuStartTime {
                gpuTime = (buffer.gpuEndTime - buffer.gpuStartTime) * 1000.0
            } else {
                gpuTime = nil
            }
            self.delegate?.renderer(self, didComplete: RendererGPUCompletion(id: frameID, gpuTimeMs: gpuTime))
        }
        commandBuffer.commit()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        updateDrawableSize(for: view, scale: resolutionScale, recommendedSize: size)
    }

    // MARK: Private

    private func createPipelines() throws {
        guard let vertex = library.makeFunction(name: "fullscreenVertex") else {
            throw RendererError.missingFunction("fullscreenVertex")
        }

        for preset in BenchmarkPreset.allCases {
            let constants = MTLFunctionConstantValues()
            var iterations = UInt32(preset.fractalIterations)
            var raySteps = UInt32(preset.raySteps)
            constants.setConstantValue(&iterations, type: .uint, index: 0)
            constants.setConstantValue(&raySteps, type: .uint, index: 1)

            let fragment = try library.makeFunction(name: "mushroomFragment", constantValues: constants)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipelines[preset] = try device.makeRenderPipelineState(descriptor: descriptor)
        }
    }

    private func updateDrawableSize(for view: MTKView, scale: ResolutionScale, recommendedSize: CGSize? = nil) {
        let nativeSize = recommendedSize ?? CGSize(
            width: view.bounds.width * view.contentScaleFactor,
            height: view.bounds.height * view.contentScaleFactor
        )
        guard nativeSize.width > 0, nativeSize.height > 0 else { return }
        let size = CGSize(
            width: max(1, floor(nativeSize.width * scale.factor)),
            height: max(1, floor(nativeSize.height * scale.factor))
        )
        if view.drawableSize != size {
            view.drawableSize = size
        }
        drawableSize = size
    }

    private func makeOffscreenTexture(width: Int, height: Int) -> MTLTexture? {
        if let texture = offscreenTexture, texture.width == width, texture.height == height {
            return texture
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = .private
        offscreenTexture = device.makeTexture(descriptor: descriptor)
        return offscreenTexture
    }

    private func makeUniforms(camera: CameraState, drawableSize: CGSize, time: Float) -> ShaderUniforms {
        let width = max(Float(drawableSize.width), 1)
        let height = max(Float(drawableSize.height), 1)
        let denominator = width + height
        let viewportScale = SIMD2<Float>(2 * width / denominator, 2 * height / denominator)

        let sinHorizontal = sin(camera.angleHorizontal)
        let cosHorizontal = cos(camera.angleHorizontal)
        let sinVertical = sin(camera.angleVertical)
        let cosVertical = cos(camera.angleVertical)

        let origin = SIMD3<Float>(
            camera.distance * cosHorizontal * cosVertical + camera.center.x,
            camera.distance * sinVertical + camera.center.y,
            camera.distance * sinHorizontal * cosVertical + camera.center.z
        )
        let right = SIMD3<Float>(sinHorizontal, 0, -cosHorizontal)
        let up = SIMD3<Float>(
            -sinVertical * cosHorizontal,
            cosVertical,
            -sinVertical * sinHorizontal
        )
        let forward = SIMD3<Float>(
            -cosHorizontal * cosVertical,
            -sinVertical,
            -sinHorizontal * cosVertical
        )

        return ShaderUniforms(
            viewport: SIMD4<Float>(width, height, viewportScale.x, viewportScale.y),
            origin: SIMD4<Float>(origin.x, origin.y, origin.z, 0),
            right: SIMD4<Float>(right.x, right.y, right.z, 0),
            up: SIMD4<Float>(up.x, up.y, up.z, 0),
            forward: SIMD4<Float>(forward.x, forward.y, forward.z, 0),
            params: SIMD4<Float>(camera.distance, time, 0, 0)
        )
    }

    private func nextFrameID() -> UInt64 {
        frameCounter &+= 1
        return frameCounter
    }
}

private enum RendererError: LocalizedError {
    case missingFunction(String)

    var errorDescription: String? {
        switch self {
        case .missingFunction(let name): "Missing Metal function: \(name)"
        }
    }
}

extension MetalRenderer {
    var deviceMetadata: DeviceMetadata {
        DeviceMetadata(
            modelIdentifier: Self.machineIdentifier,
            systemModel: UIDevice.current.model,
            operatingSystem: UIDevice.current.systemVersion,
            metalDeviceName: device.name,
            gpuFamily: Self.gpuFamilyName(for: device),
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory
        )
    }

    private static var machineIdentifier: String {
        var size: size_t = 0
        guard sysctlbyname("hw.machine", nil, &size, nil, 0) == 0, size > 0 else {
            return "unknown"
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.machine", &buffer, &size, nil, 0) == 0 else {
            return "unknown"
        }
        return String(cString: buffer)
    }

    private static func gpuFamilyName(for device: MTLDevice) -> String? {
        let families: [(String, MTLGPUFamily)] = [
            ("Apple 11", .apple11),
            ("Apple 10", .apple10),
            ("Apple 9", .apple9),
            ("Apple 8", .apple8),
            ("Apple 7", .apple7),
            ("Apple 6", .apple6),
            ("Apple 5", .apple5),
            ("Apple 4", .apple4),
            ("Apple 3", .apple3),
            ("Apple 2", .apple2),
            ("Apple 1", .apple1)
        ]
        return families.first(where: { device.supportsFamily($0.1) })?.0
    }
}
