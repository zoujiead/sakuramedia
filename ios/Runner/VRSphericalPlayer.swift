//
//  VRSphericalPlayer.swift
//  SakuraMedia
//
//  应用内 VR 球面播放（仅 iOS）。
//
//  设计参照 Android 参考实现（Media3 SphericalGLSurfaceView + CameraMotionListener）
//  的同一套模型：平台播放器负责解码 → 帧进 GPU 纹理 → 球面网格重投影 →
//  相机由「手指位移 + 陀螺仪姿态」驱动。
//
//  iOS 上没有 Media3，这里用 AVPlayer + AVPlayerItemVideoOutput 取 BGRA 帧，
//  再经 Metal 采样到等距柱状球面（equirectangular sphere）上：
//    · 360 片源铺满整球；180 片源只铺正前方半球；
//    · 左右 / 上下立体片源按眼别采样纹理的对应半幅；
//    · 单眼模式只画左眼，双眼分屏模式左右两个 viewport 各画一只眼。
//
//  注意：AVFoundation 只认 MP4/MOV/HLS 等容器；MKV 等格式的 VR 片源请用
//  普通播放模式。渲染管线不在本机编译验证范围内（本机无 Xcode），参数集中在
//  本文件顶部，便于按实机观感微调。
//

import AVFoundation
import CoreMotion
import Flutter
import Metal
import MetalKit
import UIKit
import simd

// MARK: - 参数

private enum VRSphericalConfig {
    /// 默认水平视野（度）。参考实现用 90° 左右，360 片源观感与之一致。
    static let defaultHorizontalFov: Float = 90
    static let minHorizontalFov: Float = 45
    static let maxHorizontalFov: Float = 110

    /// 手指拖动灵敏度：拖动一屏宽约等于转过 0.85 倍水平视野。
    static let touchSensitivity: Float = 0.85

    /// 相机平滑系数（每帧向目标姿态收敛的比例），越大越跟手。
    static let cameraSmoothing: Float = 0.28

    /// 首帧看门狗：超过该秒数仍没有画面就报错，避免一直转圈。
    static let firstFrameTimeout: TimeInterval = 15

    /// 连续多少帧取不到像素后判定 output 挂起、触发重建。
    /// AVPlayerItemVideoOutput 在流媒体下会自行 suspend，重建是官方推荐的恢复手段。
    static let starvedFramesBeforeRecovery = 90

    /// 视频帧统一取 BGRA，与 Metal 纹理格式一致。
    static func makeVideoOutput() -> AVPlayerItemVideoOutput {
        AVPlayerItemVideoOutput(
            pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: kCVPixelFormatType_32BGRA),
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ]
        )
    }
}

// MARK: - 模式

private enum VRProjectionKind {
    case sphere360
    case hemisphere180

    init?(wire: String?) {
        guard let wire = wire else { return nil }
        switch wire {
        case "vr360_mono", "vr360_sbs", "vr360_tb": self = .sphere360
        case "vr180_mono", "vr180_sbs", "vr180_tb": self = .hemisphere180
        default: return nil
        }
    }
}

private enum VRStereoLayout {
    case mono
    case sideBySide
    case topBottom

    init(wire: String?) {
        switch wire {
        case "vr360_sbs", "vr180_sbs": self = .sideBySide
        case "vr360_tb", "vr180_tb": self = .topBottom
        default: self = .mono
        }
    }
}

private enum VRControlMode: String {
    case touch
    case gyro
    case both

    init(wire: String?) {
        self = VRControlMode(rawValue: wire ?? "") ?? .both
    }
}

private enum VRStereoDisplay {
    case single
    case split
}

private struct VRPlaybackMode {
    var projection: VRProjectionKind = .sphere360
    var stereo: VRStereoLayout = .mono

    init() {}

    init?(wire: String?) {
        guard let projection = VRProjectionKind(wire: wire) else { return nil }
        self.projection = projection
        self.stereo = VRStereoLayout(wire: wire)
    }
}

// MARK: - 相机

private struct VRSphericalCamera {
    var horizontalFovDegrees: Float = VRSphericalConfig.defaultHorizontalFov
    private(set) var yaw: Float = 0
    private(set) var pitch: Float = 0

    private var userYaw: Float = 0
    private var userPitch: Float = 0
    private var gyroYaw: Float = 0
    private var gyroPitch: Float = 0

    var horizontalFovRadians: Float { horizontalFovDegrees * .pi / 180 }

    mutating func resetView() {
        userYaw = 0
        userPitch = 0
        gyroYaw = 0
        gyroPitch = 0
        yaw = 0
        pitch = 0
    }

    mutating func clearUserOffset() {
        userYaw = 0
        userPitch = 0
    }

    mutating func applyTouch(dx: Float, dy: Float, radiansPerPoint: Float) {
        userYaw -= dx * radiansPerPoint
        userPitch += dy * radiansPerPoint
        let limit = Float.pi / 2 - 0.02
        userPitch = min(max(userPitch, -limit), limit)
    }

    mutating func setGyro(yaw gyroYaw: Float, pitch gyroPitch: Float) {
        self.gyroYaw = gyroYaw
        self.gyroPitch = gyroPitch
    }

    mutating func tick(smoothing: Float) {
        let targetYaw = gyroYaw + userYaw
        let targetPitch = gyroPitch + userPitch
        // 角度跨 ±π 时取最短路径，避免绕到背面时画面突然翻转。
        var deltaYaw = targetYaw - yaw
        if deltaYaw > .pi { deltaYaw -= 2 * .pi }
        if deltaYaw < -.pi { deltaYaw += 2 * .pi }
        var deltaPitch = targetPitch - pitch
        if deltaPitch > .pi { deltaPitch -= 2 * .pi }
        if deltaPitch < -.pi { deltaPitch += 2 * .pi }
        yaw += deltaYaw * smoothing
        pitch += deltaPitch * smoothing
        let limit = Float.pi / 2 - 0.01
        pitch = min(max(pitch, -limit), limit)
    }
}

// MARK: - 矩阵与网格

private func vrViewMatrix(yaw: Float, pitch: Float) -> simd_float4x4 {
    let cosPitch = cos(pitch)
    let sinPitch = sin(pitch)
    let cosYaw = cos(yaw)
    let sinYaw = sin(yaw)
    let forward = simd_normalize(SIMD3<Float>(cosPitch * sinYaw, sinPitch, -cosPitch * cosYaw))
    let up = SIMD3<Float>(0, 1, 0)
    var side = simd_cross(forward, up)
    if simd_length(side) < 0.0001 {
        side = SIMD3<Float>(1, 0, 0)
    }
    side = simd_normalize(side)
    let realUp = simd_cross(side, forward)

    var matrix = matrix_identity_float4x4
    matrix.columns.0 = SIMD4<Float>(side.x, realUp.x, -forward.x, 0)
    matrix.columns.1 = SIMD4<Float>(side.y, realUp.y, -forward.y, 0)
    matrix.columns.2 = SIMD4<Float>(side.z, realUp.z, -forward.z, 0)
    matrix.columns.3 = SIMD4<Float>(0, 0, 0, 1)
    return matrix
}

private func vrProjectionMatrix(fovYRadians: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
    let ys = 1 / tan(fovYRadians * 0.5)
    let xs = ys / max(aspect, 0.0001)
    let zs = far / (near - far)
    var matrix = matrix_identity_float4x4
    matrix.columns.0 = SIMD4<Float>(xs, 0, 0, 0)
    matrix.columns.1 = SIMD4<Float>(0, ys, 0, 0)
    matrix.columns.2 = SIMD4<Float>(0, 0, zs, -1)
    matrix.columns.3 = SIMD4<Float>(0, 0, zs * near, 0)
    return matrix
}

private struct VRVertex {
    var px: Float
    var py: Float
    var pz: Float
    var u: Float
    var v: Float
}

private struct VRUniforms {
    var viewProjection: simd_float4x4
    var uvParams: SIMD4<Float>
}

private struct VRSphereMesh {
    var vertices: [VRVertex]
    var indices: [UInt16]
}

/// 生成球面网格。uv 与等距柱状图一致：u 沿经度、v 从顶部 0 到底部 1。
private func vrMakeSphereMesh(projection: VRProjectionKind) -> VRSphereMesh {
    let segments: Int
    let rings: Int
    let lonStart: Float
    let lonSpan: Float
    switch projection {
    case .sphere360:
        segments = 72
        rings = 36
        lonStart = -.pi
        lonSpan = 2 * .pi
    case .hemisphere180:
        segments = 48
        rings = 32
        lonStart = -.pi / 2
        lonSpan = .pi
    }

    var vertices: [VRVertex] = []
    vertices.reserveCapacity((segments + 1) * (rings + 1))
    for ring in 0...rings {
        let v = Float(ring) / Float(rings)
        let lat = (0.5 - v) * .pi
        let cosLat = cos(lat)
        let sinLat = sin(lat)
        for segment in 0...segments {
            let u = Float(segment) / Float(segments)
            let lon = lonStart + u * lonSpan
            vertices.append(
                VRVertex(
                    px: cosLat * sin(lon),
                    py: sinLat,
                    pz: -cosLat * cos(lon),
                    u: u,
                    v: v
                )
            )
        }
    }

    var indices: [UInt16] = []
    indices.reserveCapacity(segments * rings * 6)
    let rowStride = UInt16(segments + 1)
    for ring in 0..<rings {
        for segment in 0..<segments {
            let topLeft = UInt16(ring) * rowStride + UInt16(segment)
            let topRight = topLeft + 1
            let bottomLeft = topLeft + rowStride
            let bottomRight = bottomLeft + 1
            indices.append(contentsOf: [topLeft, bottomLeft, topRight, topRight, bottomLeft, bottomRight])
        }
    }

    return VRSphereMesh(vertices: vertices, indices: indices)
}

// MARK: - 着色器

private let vrSphereShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VRVertexIn {
    float px;
    float py;
    float pz;
    float u;
    float v;
};

struct VRUniforms {
    float4x4 viewProjection;
    float4 uvParams;
};

struct VRVaryings {
    float4 position [[position]];
    float2 uv;
};

vertex VRVaryings vrSphereVertex(uint vid [[vertex_id]],
                                 constant VRVertexIn *vertices [[buffer(0)]],
                                 constant VRUniforms &uniforms [[buffer(1)]]) {
    VRVertexIn input = vertices[vid];
    VRVaryings out;
    out.position = uniforms.viewProjection * float4(input.px, input.py, input.pz, 1.0);
    out.uv = float2(input.u * uniforms.uvParams.x + uniforms.uvParams.z,
                    input.v * uniforms.uvParams.y + uniforms.uvParams.w);
    return out;
}

fragment float4 vrSphereFragment(VRVaryings in [[stage_in]],
                                 texture2d<float> videoTexture [[texture(0)]]) {
    constexpr sampler videoSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    return videoTexture.sample(videoSampler, in.uv);
}
"""

// MARK: - 渲染源（由 PlatformView 提供帧）

protocol VRSphereRendererSource: AnyObject {
    /// 取当前应显示的像素缓冲；返回 nil 表示沿用上一帧。
    func rendererCopyPixelBuffer() -> CVPixelBuffer?
}

// MARK: - Metal 渲染器

private final class VRSphereRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private let textureCache: CVMetalTextureCache?
    private var videoTexture: MTLTexture?
    private var vertexBuffer: MTLBuffer?
    private var indexBuffer: MTLBuffer?
    private var indexCount = 0

    private weak var source: VRSphereRendererSource?
    private var mode: VRPlaybackMode
    private var stereoDisplay: VRStereoDisplay = .single
    private var camera = VRSphericalCamera()
    private var referenceQuaternion: simd_quatf?

    private var controlMode: VRControlMode = .both

    init?(device: MTLDevice, mode: VRPlaybackMode) {
        guard let queue = device.makeCommandQueue() else { return nil }
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: vrSphereShaderSource, options: nil)
        } catch {
            return nil
        }
        guard let vertexFunction = library.makeFunction(name: "vrSphereVertex"),
              let fragmentFunction = library.makeFunction(name: "vrSphereFragment") else {
            return nil
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else {
            return nil
        }

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)

        self.device = device
        self.commandQueue = queue
        self.pipelineState = pipeline
        self.textureCache = cache
        self.mode = mode
        super.init()
        buildMesh()
    }

    var horizontalFovDegrees: Float {
        get { camera.horizontalFovDegrees }
        set {
            camera.horizontalFovDegrees = min(max(newValue, VRSphericalConfig.minHorizontalFov), VRSphericalConfig.maxHorizontalFov)
        }
    }

    func attach(source: VRSphereRendererSource) {
        self.source = source
    }

    func update(mode: VRPlaybackMode) {
        let projectionChanged = self.mode.projection != mode.projection
        self.mode = mode
        if projectionChanged {
            buildMesh()
        }
    }

    func update(controlMode: VRControlMode) {
        guard self.controlMode != controlMode else { return }
        self.controlMode = controlMode
        // 切换控制方式时清掉手指偏移，避免姿态跳变。
        camera.clearUserOffset()
    }

    func update(stereoDisplay: VRStereoDisplay) {
        self.stereoDisplay = stereoDisplay
    }

    func resetView() {
        camera.resetView()
        referenceQuaternion = nil
    }

    func applyTouchDelta(dx: Float, dy: Float, viewWidth: Float) {
        guard controlMode != .gyro else { return }
        let radiansPerPoint = (camera.horizontalFovRadians / max(viewWidth, 1)) * VRSphericalConfig.touchSensitivity
        camera.applyTouch(dx: dx, dy: dy, radiansPerPoint: radiansPerPoint)
    }

    func updateGyro(quaternion: CMQuaternion) {
        guard controlMode != .touch else { return }
        let current = simd_quatf(
            ix: Float(quaternion.x),
            iy: Float(quaternion.y),
            iz: Float(quaternion.z),
            r: Float(quaternion.w)
        )
        if referenceQuaternion == nil {
            referenceQuaternion = current
        }
        guard let reference = referenceQuaternion else { return }
        // 相对参考姿态的旋转，再取设备屏幕法线（-Z）方向作为视线方向。
        let relative = reference.inverse * current
        let forward = relative.act(SIMD3<Float>(0, 0, -1))
        let yaw = atan2(forward.x, -forward.z)
        let pitch = asin(min(max(forward.y, -1), 1))
        camera.setGyro(yaw: yaw, pitch: pitch)
    }

    private func buildMesh() {
        let mesh = vrMakeSphereMesh(projection: mode.projection)
        vertexBuffer = mesh.vertices.withUnsafeBytes { bytes -> MTLBuffer? in
            guard let base = bytes.baseAddress, bytes.count > 0 else { return nil }
            return device.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared)
        }
        indexBuffer = mesh.indices.withUnsafeBytes { bytes -> MTLBuffer? in
            guard let base = bytes.baseAddress, bytes.count > 0 else { return nil }
            return device.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared)
        }
        indexCount = mesh.indices.count
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard indexCount > 0,
              let vertexBuffer = vertexBuffer,
              let indexBuffer = indexBuffer,
              let drawable = view.currentDrawable,
              let passDescriptor = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            return
        }

        if let pixelBuffer = source?.rendererCopyPixelBuffer() {
            refreshTexture(pixelBuffer: pixelBuffer)
        }

        camera.tick(smoothing: VRSphericalConfig.cameraSmoothing)

        let drawableSize = view.drawableSize
        let width = Float(drawableSize.width)
        let height = Float(drawableSize.height)
        encoder.setRenderPipelineState(pipelineState)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        encoder.setFragmentTexture(videoTexture, index: 0)

        let viewMatrix = vrViewMatrix(yaw: camera.yaw, pitch: camera.pitch)
        if stereoDisplay == .split {
            let halfWidth = width / 2
            let eyeAspect = halfWidth / max(height, 1)
            for eye in 0..<2 {
                var uniforms = VRUniforms(
                    viewProjection: makeProjection(aspect: eyeAspect) * viewMatrix,
                    uvParams: uvParams(for: self.mode.stereo, eye: eye)
                )
                encoder.setViewport(
                    MTLViewport(
                        originX: Double(eye) * Double(halfWidth),
                        originY: 0,
                        width: Double(halfWidth),
                        height: Double(height),
                        znear: 0,
                        zfar: 1
                    )
                )
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<VRUniforms>.stride, index: 1)
                encoder.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: indexCount,
                    indexType: .uint16,
                    indexBuffer: indexBuffer,
                    indexBufferOffset: 0
                )
            }
        } else {
            var uniforms = VRUniforms(
                viewProjection: makeProjection(aspect: width / max(height, 1)) * viewMatrix,
                uvParams: uvParams(for: mode.stereo, eye: 0)
            )
            encoder.setViewport(
                MTLViewport(originX: 0, originY: 0, width: Double(width), height: Double(height), znear: 0, zfar: 1)
            )
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<VRUniforms>.stride, index: 1)
            encoder.drawIndexedPrimitives(
                type: .triangle,
                indexCount: indexCount,
                indexType: .uint16,
                indexBuffer: indexBuffer,
                indexBufferOffset: 0
            )
        }

        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func makeProjection(aspect: Float) -> simd_float4x4 {
        // 由水平视野反推垂直视野，保证不同画幅下横向视角一致。
        let fovY = 2 * atan(tan(camera.horizontalFovRadians * 0.5) / max(aspect, 0.0001))
        return vrProjectionMatrix(fovYRadians: fovY, aspect: aspect, near: 0.1, far: 100)
    }

    private func uvParams(for stereo: VRStereoLayout, eye: Int) -> SIMD4<Float> {
        switch stereo {
        case .mono:
            return SIMD4<Float>(1, 1, 0, 0)
        case .sideBySide:
            return SIMD4<Float>(0.5, 1, eye == 0 ? 0 : 0.5, 0)
        case .topBottom:
            return SIMD4<Float>(1, 0.5, 0, eye == 0 ? 0 : 0.5)
        }
    }

    private func refreshTexture(pixelBuffer: CVPixelBuffer) {
        guard let textureCache = textureCache else { return }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            pixelBuffer,
            nil,
            .bgra8Unorm,
            width,
            height,
            0,
            &cvTexture
        )
        guard status == kCVReturnSuccess,
              let created = cvTexture,
              let texture = CVMetalTextureGetTexture(created) else {
            return
        }
        videoTexture = texture
    }
}

// MARK: - PlatformView

/// 一个 VR 球面播放视图：AVPlayer 解码 + Metal 重投影 + 手势/陀螺仪驱动。
///
/// Flutter 侧只画浮层控件，画面与视角交互全部在本类完成；单击通过事件通道
/// 回传给 Flutter 用于显隐浮层，双击（原生侧）直接回正视角。
final class VRSphericalPlatformView: NSObject, FlutterPlatformView {
    private let containerView: UIView
    private let metalView: MTKView
    private let renderer: VRSphereRenderer?
    private let player: AVPlayer
    private let item: AVPlayerItem?
    private var videoOutput: AVPlayerItemVideoOutput
    private let channel: FlutterMethodChannel
    private let eventChannel: FlutterEventChannel
    private let motionManager = CMMotionManager()

    private var eventSink: FlutterEventSink?
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    private var currentMode: VRPlaybackMode
    private let startupPositionMs: Int
    private var shouldAutoplay: Bool
    private var didApplyStartupSeek = false
    private var hasStartedPlayback = false
    private var hasReceivedFirstFrame = false
    private var starvedFrameCount = 0
    private var didReportStartupError = false
    private var pendingError: String?
    private var hasEnded = false
    private var isDisposed = false
    private let createdAt = CACurrentMediaTime()

    init(
        frame: CGRect,
        viewId: Int64,
        arguments: [String: Any],
        messenger: FlutterBinaryMessenger
    ) {
        let urlString = arguments["url"] as? String ?? ""
        let headers = arguments["headers"] as? [String: String] ?? [:]
        let mode = VRPlaybackMode(wire: arguments["mode"] as? String) ?? VRPlaybackMode()
        let controlMode = VRControlMode(wire: arguments["controlMode"] as? String)
        let stereoDisplay: VRStereoDisplay =
            (arguments["stereoDisplay"] as? String) == "split" ? .split : .single
        let fov = (arguments["fov"] as? NSNumber)?.floatValue ?? VRSphericalConfig.defaultHorizontalFov
        let startMs = (arguments["startPositionMs"] as? NSNumber)?.intValue ?? 0

        self.currentMode = mode
        self.startupPositionMs = max(startMs, 0)
        self.shouldAutoplay = (arguments["autoplay"] as? Bool) ?? true

        let channelName = "sakuramedia/vr_player/\(viewId)"
        self.channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
        self.eventChannel = FlutterEventChannel(
            name: "\(channelName)/events",
            binaryMessenger: messenger
        )

        let device = MTLCreateSystemDefaultDevice()
        let metalView = MTKView(frame: frame, device: device)
        self.metalView = metalView
        self.renderer = device.flatMap { VRSphereRenderer(device: $0, mode: mode) }

        let videoOutput = VRSphericalConfig.makeVideoOutput()
        // 关掉 AVPlayer 自带的画面输出，帧只走我们的 output（没有 AVPlayerLayer）。
        videoOutput.suppressesPlayerRendering = true
        self.videoOutput = videoOutput

        if let url = URL(string: urlString), !urlString.isEmpty {
            // AVURLAssetHTTPHeaderFieldsKey 在 Swift 中未暴露为全局常量，用其字符串键。
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            let item = AVPlayerItem(asset: asset)
            item.add(videoOutput)
            self.item = item
            self.player = AVPlayer(playerItem: item)
        } else {
            self.item = nil
            self.player = AVPlayer()
        }

        self.containerView = UIView(frame: frame)
        super.init()

        metalView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        metalView.frame = containerView.bounds
        metalView.colorPixelFormat = .bgra8Unorm
        metalView.framebufferOnly = true
        metalView.isPaused = false
        metalView.enableSetNeedsDisplay = false
        metalView.preferredFramesPerSecond = 60
        metalView.clearColor = MTLClearColorMake(0, 0, 0, 1)
        metalView.autoResizeDrawable = true
        metalView.isUserInteractionEnabled = true
        metalView.delegate = renderer
        containerView.addSubview(metalView)

        renderer?.attach(source: self)
        renderer?.update(controlMode: controlMode)
        renderer?.update(stereoDisplay: stereoDisplay)
        renderer?.horizontalFovDegrees = fov

        configureGestures()
        configureAudioSession()
        bindChannel()
        bindPlayer()
        startMotionUpdates()

        if self.item == nil {
            notifyStartupError("invalid_url")
        }
    }

    deinit {
        disposePlayer()
    }

    func view() -> UIView {
        containerView
    }

    // MARK: 通道

    private func bindChannel() {
        eventChannel.setStreamHandler(self)
        channel.setMethodCallHandler { [weak self] call, result in
            guard let self = self else {
                result(FlutterError(code: "disposed", message: nil, details: nil))
                return
            }
            guard !self.isDisposed else {
                result(FlutterError(code: "disposed", message: nil, details: nil))
                return
            }
            let arguments = call.arguments as? [String: Any] ?? [:]
            switch call.method {
            case "play":
                self.shouldAutoplay = true
                self.player.play()
                result(nil)
            case "pause":
                self.shouldAutoplay = false
                self.player.pause()
                result(nil)
            case "seek":
                let ms = (arguments["positionMs"] as? NSNumber)?.intValue ?? 0
                self.hasEnded = false
                self.seek(toMilliseconds: max(ms, 0))
                result(nil)
            case "setMode":
                self.applyMode(arguments["mode"] as? String)
                result(nil)
            case "setControlMode":
                self.renderer?.update(controlMode: VRControlMode(wire: arguments["mode"] as? String))
                result(nil)
            case "setStereoDisplay":
                self.renderer?.update(
                    stereoDisplay: (arguments["display"] as? String) == "split" ? .split : .single
                )
                result(nil)
            case "setFov":
                let fov = (arguments["fov"] as? NSNumber)?.floatValue ?? VRSphericalConfig.defaultHorizontalFov
                self.renderer?.horizontalFovDegrees = fov
                result(nil)
            case "resetView":
                self.renderer?.resetView()
                result(nil)
            case "dispose":
                self.disposePlayer()
                result(nil)
            default:
                result(FlutterMethodNotImplemented)
            }
        }
    }

    private func seek(toMilliseconds milliseconds: Int) {
        player.seek(
            to: CMTime(value: CMTimeValue(milliseconds), timescale: 1000),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] _ in
            guard let self = self, !self.isDisposed else { return }
            if self.player.timeControlStatus != .playing {
                // 暂停时 AVFoundation 不会主动产帧，显式要求一次媒体数据变化通知。
                self.videoOutput.requestNotificationOfMediaDataChange(withAdvanceInterval: 0.05)
            }
        }
    }

    private func applyMode(_ wire: String?) {
        guard let mode = VRPlaybackMode(wire: wire) else { return }
        currentMode = mode
        renderer?.update(mode: mode)
    }

    // MARK: 播放器

    private func bindPlayer() {
        guard let item = item else { return }

        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            DispatchQueue.main.async {
                self?.handleItemStatus(status)
            }
        }
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.emitState()
            }
        }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 4),
            queue: .main
        ) { [weak self] _ in
            self?.emitState()
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            self?.hasEnded = true
            self?.emitState()
        }
    }

    private func handleItemStatus(_ status: AVPlayerItem.Status) {
        guard !isDisposed else { return }
        switch status {
        case .readyToPlay:
            applyStartupSeekIfNeeded()
        case .failed:
            notifyStartupError(describeItemError())
        default:
            break
        }
        emitState()
    }

    /// 把 AVFoundation 错误展开成可定位的文本。
    ///
    /// `localizedDescription` 常只给出 "Cannot Open" 这类无信息量的文案，
    /// 带上 error domain / code 后才能在实机反馈里区分是 URL 打不开、
    /// 403、还是不支持的媒体类型，避免反复盲改。
    private func describeItemError() -> String {
        guard let error = item?.error else { return "item_failed" }
        let nsError = error as NSError
        let domain = nsError.domain
        let code = nsError.code
        let desc = error.localizedDescription
        return "\(desc) [\(domain) \(code)]"
    }

    private func applyStartupSeekIfNeeded() {
        guard !didApplyStartupSeek else { return }
        didApplyStartupSeek = true
        if startupPositionMs > 0 {
            player.seek(
                to: CMTime(value: CMTimeValue(startupPositionMs), timescale: 1000),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            ) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.autoplayIfNeeded()
                }
            }
        } else {
            autoplayIfNeeded()
        }
    }

    private func autoplayIfNeeded() {
        guard shouldAutoplay, !hasStartedPlayback, !isDisposed else { return }
        hasStartedPlayback = true
        player.play()
    }

    private func emitState() {
        guard let sink = eventSink, !isDisposed else { return }
        if !hasReceivedFirstFrame,
           CACurrentMediaTime() - createdAt > VRSphericalConfig.firstFrameTimeout,
           !didReportStartupError {
            notifyStartupError("no_video_frames")
            return
        }

        var payload: [String: Any] = [
            "event": "state",
            "positionMs": millisecondsOf(player.currentTime()),
            "durationMs": millisecondsOf(item?.duration ?? CMTime.invalid),
            "playing": player.timeControlStatus == .playing,
            "buffering": player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
            "ready": item?.status == .readyToPlay && hasReceivedFirstFrame,
            "ended": hasEnded,
        ]
        if let message = item?.error?.localizedDescription, !message.isEmpty {
            payload["error"] = message
        }
        sink(payload)
    }

    private func notifyStartupError(_ message: String) {
        guard !didReportStartupError else { return }
        didReportStartupError = true
        if let sink = eventSink {
            sink(["event": "error", "message": message])
        } else {
            // 事件通道可能还没被监听，先挂起，等 onListen 时补发。
            pendingError = message
        }
    }

    private func millisecondsOf(_ time: CMTime) -> Int {
        guard time.isValid else { return 0 }
        let seconds = CMTimeGetSeconds(time)
        guard seconds.isFinite, seconds >= 0 else { return 0 }
        return Int((seconds * 1000).rounded())
    }

    private func disposePlayer() {
        guard !isDisposed else { return }
        isDisposed = true
        motionManager.stopDeviceMotionUpdates()
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        if let timeObserver = timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver = endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
        metalView.isPaused = true
        metalView.delegate = nil
    }

    // MARK: 音频与陀螺仪

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true)
    }

    private func startMotionUpdates() {
        guard motionManager.isDeviceMotionAvailable else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 60.0
        motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: .main) { [weak self] motion, _ in
            guard let self = self, let motion = motion, !self.isDisposed else { return }
            self.renderer?.updateGyro(quaternion: motion.attitude.quaternion)
        }
    }

    // MARK: 手势

    private func configureGestures() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTap.require(toFail: doubleTap)
        metalView.addGestureRecognizer(pan)
        metalView.addGestureRecognizer(pinch)
        metalView.addGestureRecognizer(doubleTap)
        metalView.addGestureRecognizer(singleTap)
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: metalView)
        gesture.setTranslation(.zero, in: metalView)
        renderer?.applyTouchDelta(
            dx: Float(translation.x),
            dy: Float(translation.y),
            viewWidth: Float(metalView.bounds.width)
        )
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard gesture.state == .changed, gesture.scale > 0 else {
            gesture.scale = 1
            return
        }
        guard let renderer = renderer else { return }
        let next = renderer.horizontalFovDegrees / Float(gesture.scale)
        renderer.horizontalFovDegrees = next
        gesture.scale = 1
    }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        eventSink?(["event": "tap"])
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        renderer?.resetView()
    }
}

// MARK: - 帧来源与事件通道

extension VRSphericalPlatformView: VRSphereRendererSource, FlutterStreamHandler {
    func rendererCopyPixelBuffer() -> CVPixelBuffer? {
        guard let item = item, !isDisposed else { return nil }

        // 用 player 的当前播放时间而非 itemTime(forHostTime:)：
        // 后者在流媒体（HLS/m3u8）下常映射到尚无缓冲的时间点，配合 hasNewPixelBuffer
        // 会持续返回 false，导致首帧永远取不到。直接按当前时间 copy 更稳。
        let itemTime = player.currentTime()
        guard itemTime.isValid, itemTime.seconds >= 0 else { return nil }

        let buffer = videoOutput.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil)
        if let buffer = buffer {
            starvedFrameCount = 0
            if !hasReceivedFirstFrame {
                hasReceivedFirstFrame = true
                DispatchQueue.main.async { [weak self] in
                    self?.emitState()
                }
            }
            return buffer
        }

        // 取不到帧：播放中持续饥饿说明 output 已自行挂起，重建一个即可恢复。
        // 暂停/缓冲期间不计数，避免误判。
        if player.timeControlStatus == .playing {
            starvedFrameCount += 1
            if starvedFrameCount >= VRSphericalConfig.starvedFramesBeforeRecovery {
                recoverVideoOutput()
            }
        }
        return nil
    }

    /// 重建视频输出：从 item 移除旧 output、换上新实例。
    /// 新附加的 output 会把当前帧视作新帧，是 AVPlayerItemVideoOutput 挂起后的可靠恢复手段。
    private func recoverVideoOutput() {
        guard let item = item, !isDisposed else { return }
        starvedFrameCount = 0
        item.remove(videoOutput)
        let fresh = VRSphericalConfig.makeVideoOutput()
        fresh.suppressesPlayerRendering = true
        item.add(fresh)
        videoOutput = fresh
    }

    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        eventSink = events
        if let pendingError = pendingError {
            self.pendingError = nil
            events(["event": "error", "message": pendingError])
            return nil
        }
        emitState()
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        eventSink = nil
        return nil
    }
}

// MARK: - 工厂与注册

final class VRSphericalViewFactory: NSObject, FlutterPlatformViewFactory {
    private let messenger: FlutterBinaryMessenger

    init(messenger: FlutterBinaryMessenger) {
        self.messenger = messenger
        super.init()
    }

    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
        FlutterStandardMessageCodec.sharedInstance()
    }

    func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
        VRSphericalPlatformView(
            frame: frame,
            viewId: viewId,
            arguments: (args as? [String: Any]) ?? [:],
            messenger: messenger
        )
    }
}

final class VRSphericalPlugin: NSObject, FlutterPlugin {
    static func register(with registrar: FlutterPluginRegistrar) {
        let factory = VRSphericalViewFactory(messenger: registrar.messenger())
        registrar.register(factory, withId: "sakuramedia/vr_spherical_view")
    }
}
