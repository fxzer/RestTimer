import MetalKit
import SwiftUI

/// 只由呼吸舞台的时间线驱动，不另开显示定时器。
struct BreathingSpiral: NSViewRepresentable {
    let phase: BreathingPhase
    let colors: BreathingPalette

    func makeNSView(context: Context) -> SpiralView {
        let view = SpiralView(frame: .zero, device: SpiralView.renderer?.queue.device)
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.layer?.isOpaque = false
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        return view
    }

    func updateNSView(_ view: SpiralView, context: Context) {
        view.phase = phase
        view.lights = simd_float2x3(colors.base, colors.highlight)
        view.needsDisplay = true
    }

    final class SpiralView: MTKView {
        override var isOpaque: Bool { false }
        var phase = BreathingPhase(elapsed: 0)
        var lights = simd_float2x3()

        // 所有屏幕共享一份管线，设备不可用时仍保留 SwiftUI 呼吸圆环和文字。
        static let renderer = Renderer()

        override func draw(_ dirtyRect: NSRect) {
            guard let renderer = Self.renderer,
                  let pass = currentRenderPassDescriptor, let target = currentDrawable,
                  let buffer = renderer.queue.makeCommandBuffer(),
                  let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }

            let segments = 1024
            var params = SIMD4<Float>(Float(phase.elapsed + 38), Float(phase.expansion),
                                      Float(drawableSize.height / drawableSize.width), Float(segments))
            encoder.setRenderPipelineState(renderer.pipeline)
            encoder.setVertexBytes(&params, length: MemoryLayout.size(ofValue: params), index: 0)
            encoder.setVertexBytes(&lights, length: MemoryLayout<simd_float2x3>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0,
                                   vertexCount: (segments + 1) * 2, instanceCount: 8)
            encoder.endEncoding()
            buffer.present(target)
            buffer.commit()
        }
    }

    struct Renderer {
        let queue: MTLCommandQueue
        let pipeline: MTLRenderPipelineState

        init?() {
            guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
            self.queue = queue
            do {
                let library = try device.makeLibrary(source: Self.source, options: nil)
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = library.makeFunction(name: "strand")
                descriptor.fragmentFunction = library.makeFunction(name: "glow")
                let color = descriptor.colorAttachments[0]!
                color.pixelFormat = .bgra8Unorm
                color.isBlendingEnabled = true
                color.sourceRGBBlendFactor = .one
                color.destinationRGBBlendFactor = .one
                color.sourceAlphaBlendFactor = .one
                color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
            } catch {
                NSLog("呼吸光带初始化失败 %@", error.localizedDescription)
                return nil
            }
        }

        // 沿用紫色宣传片第 38 秒开始的相位和花瓣公式。只绘制曲线附近的窄带，
        // 由 GPU 插值到中心线的距离，避免整屏逐像素重复计算 8 次三角函数。
        private static let source = """
        #include <metal_stdlib>
        using namespace metal;
        struct Sample {
            float4 position [[position]];
            float3 light;
            float offset;
            float y;
        };

        vertex Sample strand(uint id [[vertex_id]], uint line [[instance_id]],
                             constant float4 &params [[buffer(0)]],
                             constant float2x3 &lights [[buffer(1)]]) {
            float t = params.x, breath = params.y;
            float angle = float(id / 2) * (2.0 * M_PI_F / params.w);
            float h = angle + .074 * t + .044 * line;
            float petal = .5 + .5 * cos(8. * h + .65 * sin(4. * h + .36 * t));
            float radius = .224 + .083 * breath + .013 * line + (.04 + .14 * breath) * petal;
            float offset = (id & 1) ? .062 : -.062;
            float2 p = (radius + offset) * float2(cos(angle), sin(angle));
            float3 light = mix(lights[0], lights[1],
                               .5 + .5 * sin(2. * h + .67 * line));
            light *= .72 + .17 * cos(3. * angle + .7 * t);
            return {float4(2. * p.x * params.z, -2. * p.y, 0., 1.), light, offset, p.y};
        }

        fragment half4 glow(Sample s [[stage_in]]) {
            float d = abs(s.offset);
            // 为斜线保留至少一个物理像素的抗锯齿过渡。
            float core = max(.00085, .65 * length(float2(dfdx(s.offset), dfdy(s.offset))));
            float power = .46 * exp(-d / core) + .09 * exp(-d * 105.) + .024 * exp(-d * 38.);
            power *= (1. - smoothstep(.042, .062, d)) * (1. - smoothstep(.34, .49, abs(s.y)));
            float3 rgb = s.light * power;
            return half4(half3(rgb), half(max(rgb.r, max(rgb.g, rgb.b))));
        }
        """
    }
}
