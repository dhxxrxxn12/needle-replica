import SwiftUI
import AppKit
import Metal
import MetalKit

// GPU-instanced voxel grid (original shader). Per-instance heights from a
// pseudo-random field modulated by bass/pulse; cubes are shrunk to 84% of
// their cell so columns read as separate blocks (the earlier attempt merged
// into flat planks at 100% cell size with low height contrast).

private let voxelShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VoxU { float4 view; float4 misc; float4 tint; };
struct VoxOut { float4 position [[position]]; float4 shade; };

vertex VoxOut voxel_vertex(uint vid [[vertex_id]],
                           constant float4 *verts [[buffer(0)]],
                           constant float4 *inst [[buffer(1)]],
                           constant VoxU &u [[buffer(2)]],
                           uint iid [[instance_id]]) {
    float4 vp = verts[vid * 2];
    float4 vn = verts[vid * 2 + 1];
    float4 ip = inst[iid];   // x, z, height, seed
    float gap = 0.80;
    float3 local = (vp.xyz - float3(0.5, 0.0, 0.5)) * float3(gap, 1.0, gap) + float3(0.5, 0.0, 0.5);
    float3 world = float3(ip.x + local.x, local.y * ip.z * 2.1, ip.y + local.z);
    float sx = (world.x - world.z) * 0.8660254;
    float sy = (world.x + world.z) * 0.5 - world.y;
    float scale = u.misc.x;
    VoxOut o;
    o.position = float4(sx * scale + u.misc.y, -(sy * scale + u.misc.z), 0, 1);
    float face = vn.y > 0.5 ? 1.0 : (vn.x > 0.5 ? 0.55 : 0.32);
    o.shade = float4(face, ip.w, u.view.y, u.view.z);
    return o;
}

fragment float4 voxel_fragment(VoxOut i [[stage_in]], constant VoxU &u [[buffer(2)]]) {
    float face = i.shade.x;
    float seed = i.shade.y;
    float3 tinted = mix(u.tint.rgb, float3(0.38, 0.55, 0.72), 0.45);
    float3 base = tinted * (0.45 + seed * 0.85);
    float3 col = base * (0.30 + face * 0.8) * (0.85 + u.view.z * 0.3);
    col += float3(1.0) * pow(face, 3.0) * i.shade.z * 0.22;
    return float4(col, 1.0);
}
"""

private struct VoxelUniforms {
    var view: SIMD4<Float> = SIMD4(0, 0, 0, 0)
    var misc: SIMD4<Float> = SIMD4(0, 0, 0, 0)
    var tint: SIMD4<Float> = SIMD4(0, 0, 0, 0)
}

final class MetalVoxelRenderer: NSObject, MTKViewDelegate {
    private var device: MTLDevice?
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var cubeBuffer: MTLBuffer?
    private var instBuffer: MTLBuffer?
    private var startTime = CACurrentMediaTime()
    private var lastPulse: Float = 0
    private var prevKick: Float = 0
    var viewTint = SIMD4<Float>(0.2, 0.5, 0.8, 1)
    private(set) var ready = false

    static let cols = 16
    static let rows = 10

    override init() {
        super.init()
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        self.device = device
        self.queue = device.makeCommandQueue()
        do {
            let library = try device.makeLibrary(source: voxelShaderSource, options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "voxel_vertex")
            d.fragmentFunction = library.makeFunction(name: "voxel_fragment")
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: d)
            let verts = Self.cubeVertices()
            cubeBuffer = device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<Float>.stride, options: [])
            instBuffer = device.makeBuffer(length: Self.cols * Self.rows * MemoryLayout<SIMD4<Float>>.stride, options: [.storageModeShared])
            ready = pipeline != nil && cubeBuffer != nil && instBuffer != nil
        } catch {
            NSLog("[NeedleReplica] Voxel pipeline failed: \(error.localizedDescription)")
        }
    }

    static func cubeVertices() -> [Float] {
        let faces: [([SIMD3<Float>], SIMD3<Float>)] = [
            ([SIMD3(0,1,0), SIMD3(1,1,0), SIMD3(1,1,1), SIMD3(0,1,0), SIMD3(1,1,1), SIMD3(0,1,1)], SIMD3(0,1,0)),
            ([SIMD3(0,0,1), SIMD3(1,0,1), SIMD3(1,1,1), SIMD3(0,0,1), SIMD3(1,1,1), SIMD3(0,1,1)], SIMD3(0,0,1)),
            ([SIMD3(1,0,0), SIMD3(0,0,0), SIMD3(0,1,0), SIMD3(1,0,0), SIMD3(0,1,0), SIMD3(1,1,0)], SIMD3(0,0,-1)),
            ([SIMD3(1,0,1), SIMD3(1,0,0), SIMD3(1,1,0), SIMD3(1,0,1), SIMD3(1,1,0), SIMD3(1,1,1)], SIMD3(1,0,0)),
            ([SIMD3(0,0,0), SIMD3(0,0,1), SIMD3(0,1,1), SIMD3(0,0,0), SIMD3(0,1,1), SIMD3(0,1,0)], SIMD3(-1,0,0)),
            ([SIMD3(0,0,0), SIMD3(1,0,0), SIMD3(1,0,1), SIMD3(0,0,0), SIMD3(1,0,1), SIMD3(0,0,1)], SIMD3(0,-1,0))
        ]
        var out: [Float] = []
        for (verts, n) in faces {
            for v in verts { out += [v.x, v.y, v.z, 0, n.x, n.y, n.z, 0] }
        }
        return out
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let queue, let pipeline, let cubeBuffer, let instBuffer,
              let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let buffer = queue.makeCommandBuffer() else { return }
        let out = MainActor.assumeIsolated { LevelsFollower.shared.output }
        let now = CACurrentMediaTime() - startTime
        var pulse = lastPulse * powf(0.9, 1.0 / 30.0)
        if out.kick > 0.3, prevKick <= 0.3 { pulse = max(pulse, min(out.kick * 0.5 + 0.3, 1.3)) }
        prevKick = out.kick
        lastPulse = pulse

        // Instance heights: field * bass drive + centre pulse boost.
        let ptr = instBuffer.contents().assumingMemoryBound(to: SIMD4<Float>.self)
        var idx = 0
        for r in 0..<Self.rows {
            for c in 0..<Self.cols {
                let field = fractf(sinf(Float(c * 31 + r * 57) * 12.9898) * 43758.5453)
                let dc = Float(c - Self.cols / 2)
                let centreBoost = expf(-(dc * dc) / 25.0) * pulse
                let h = max(0.08 + field * 2.6 * (0.5 + out.bass) + centreBoost * 3.2
                            + 0.08 * sinf(Float(now) * 2 + Float(c) * 0.7 + Float(r) * 0.4), 0.08)
                ptr[idx] = SIMD4(Float(c), Float(r), h, field)
                idx += 1
            }
        }

        let spanX = Float(Self.cols + Self.rows) * 0.8660254
        let spanY = Float(Self.cols + Self.rows) * 0.5 + 7.0
        let scale = min(1.9 / spanX, 1.9 / spanY)
        let centreSX = (Float(Self.cols) - Float(Self.rows)) / 2 * 0.8660254
        let centreSY = (Float(Self.cols) + Float(Self.rows)) / 2 * 0.5
        var vu = VoxelUniforms(view: SIMD4(Float(now), pulse, out.bass, out.treble),
                               misc: SIMD4(scale, -centreSX * scale, -centreSY * scale + 0.15, 0),
                               tint: viewTint)
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.02, green: 0.03, blue: 0.08, alpha: 1)
        if let enc = buffer.makeRenderCommandEncoder(descriptor: pass) {
            enc.setRenderPipelineState(pipeline)
            enc.setVertexBuffer(cubeBuffer, offset: 0, index: 0)
            enc.setVertexBuffer(instBuffer, offset: 0, index: 1)
            enc.setVertexBytes(&vu, length: MemoryLayout<VoxelUniforms>.stride, index: 2)
            enc.setFragmentBytes(&vu, length: MemoryLayout<VoxelUniforms>.stride, index: 2)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36, instanceCount: Self.cols * Self.rows)
            enc.endEncoding()
        }
        buffer.present(drawable)
        buffer.commit()
    }

    private func fractf(_ x: Float) -> Float { x - floor(x) }
}

struct MetalVoxelView: NSViewRepresentable {
    var tint: SIMD4<Float> = SIMD4(0.2, 0.5, 0.8, 1)

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = MTLCreateSystemDefaultDevice()
        view.delegate = context.coordinator.renderer
        view.clearColor = MTLClearColor(red: 0.02, green: 0.03, blue: 0.08, alpha: 1)
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = 30
        view.framebufferOnly = true
        return view
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        context.coordinator.renderer.viewTint = tint
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject {
        let renderer = MetalVoxelRenderer()
        override init() { super.init() }
    }
}

struct MetalVoxelWrapper: View {
    @EnvironmentObject var nowPlaying: NowPlayingService

    var body: some View {
        MetalVoxelView(tint: tintValue)
    }

    private var tintValue: SIMD4<Float> {
        let c = NSColor(nowPlaying.artworkColor).usingColorSpace(.sRGB) ?? .gray
        return SIMD4(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent), 1)
    }
}
