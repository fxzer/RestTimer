import SwiftUI

struct BreathingPhase {
    static let halfCycle = 4.0
    // 圆环和外侧光线共用振幅，只收小吸气时的扩张，保留呼气末的尺寸。
    static let peakExpansion = 0.75
    let elapsed: TimeInterval
    let inhaling: Bool
    let expansion: Double

    init(elapsed: TimeInterval) {
        self.elapsed = max(0, elapsed)
        let phase = (self.elapsed / Self.halfCycle).truncatingRemainder(dividingBy: 2)
        inhaling = phase < 1
        expansion = Self.peakExpansion * (1 - cos(.pi * phase)) / 2
    }
}

/// 线条的两个端色、进度环与提示色均使用 sRGB，和 Metal 的非线性颜色附件保持一致。
struct BreathingPalette: Equatable {
    let base: SIMD3<Float>
    let highlight: SIMD3<Float>
    let ring: SIMD3<Float>

    var ringColor: Color { Color(red: Double(ring.x), green: Double(ring.y), blue: Double(ring.z)) }
    var glowColor: Color { Color(red: Double(base.x), green: Double(base.y), blue: Double(base.z)) }
}

extension BreakGradientTheme {
    var breathingPalette: BreathingPalette {
        switch self {
        case .autoDayNight, .frostedGlass:
            return .init(base: .init(0.66, 0.66, 0.90), highlight: .init(0.90, 0.94, 1), ring: .init(0.92, 0.91, 1))
        case .graphiteMist:
            return .init(base: .init(0.51, 0.61, 0.74), highlight: .init(0.93, 0.92, 0.88), ring: .init(0.87, 0.90, 0.94))
        case .slateIce:
            return .init(base: .init(0.35, 0.65, 0.94), highlight: .init(0.76, 0.91, 1), ring: .init(0.78, 0.89, 1))
        case .midnightViolet:
            return .init(base: .init(0.32, 0.39, 1), highlight: .init(0.78, 0.66, 1), ring: .init(0.83, 0.80, 1))
        case .celadonEyeCare:
            return .init(base: .init(0.45, 0.82, 0.64), highlight: .init(0.78, 0.97, 0.84), ring: .init(0.81, 0.95, 0.85))
        case .warmPaper:
            return .init(base: .init(0.93, 0.66, 0.40), highlight: .init(1, 0.92, 0.75), ring: .init(1, 0.89, 0.75))
        case .amberGlow:
            return .init(base: .init(1, 0.48, 0.16), highlight: .init(1, 0.83, 0.39), ring: .init(1, 0.82, 0.52))
        case .mistyTeal:
            return .init(base: .init(0.38, 0.70, 0.88), highlight: .init(0.69, 0.97, 0.92), ring: .init(0.78, 0.94, 0.98))
        case .forestMoss:
            return .init(base: .init(0.19, 0.77, 0.69), highlight: .init(0.56, 0.95, 0.68), ring: .init(0.66, 0.94, 0.81))
        case .auroraOcean:
            return .init(base: .init(0.23, 0.41, 1), highlight: .init(0.34, 0.90, 1), ring: .init(0.62, 0.88, 1))
        case .sunsetAmber:
            return .init(base: .init(0.93, 0.40, 0.54), highlight: .init(1, 0.72, 0.42), ring: .init(1, 0.78, 0.65))
        case .smokyRose:
            return .init(base: .init(0.77, 0.46, 0.82), highlight: .init(1, 0.69, 0.77), ring: .init(1, 0.80, 0.87))
        }
    }
}

/// 共用同一时刻的起始颜色，连续切换时从上一帧的混合色接续。
struct BreathingFade {
    static let duration = 0.36
    let from: BreathingPalette
    let startedAt: TimeInterval

    func palette(toward target: BreathingPalette, at now: TimeInterval) -> BreathingPalette {
        let elapsed = now - startedAt
        guard elapsed > 0 else { return from }
        guard elapsed < Self.duration else { return target }
        let t = Float(elapsed / Self.duration)
        let weight = t * t * (3 - 2 * t)
        return BreathingPalette(
            base: from.base + (target.base - from.base) * weight,
            highlight: from.highlight + (target.highlight - from.highlight) * weight,
            ring: from.ring + (target.ring - from.ring) * weight
        )
    }
}

struct BreathingStage: View {
    let palette: BreathingPalette
    let fade: BreathingFade?
    let startedAt: TimeInterval
    let progress: Double
    let countdown: String
    let showsSpiral: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let span = min(1040, geometry.size.height, geometry.size.width / 1.28)
            TimelineView(.animation(minimumInterval: reduceMotion ? 0.25 : 1.0 / 60)) { _ in
                let now = ProcessInfo.processInfo.systemUptime
                let phase = BreathingPhase(elapsed: now - startedAt)
                let colors = reduceMotion ? palette : (fade?.palette(toward: palette, at: now) ?? palette)
                let expansion = reduceMotion ? 0.35 : phase.expansion
                let diameter = span * (442 + 158 * expansion) / 1080
                let width = span * 0.015
                ZStack {
                    RadialGradient(
                        colors: [.black.opacity(0.26), colors.glowColor.opacity(0.13), .clear],
                        center: .center, startRadius: span * 0.12, endRadius: span * 0.49
                    )
                    if showsSpiral && !reduceMotion {
                        BreathingSpiral(phase: phase, colors: colors)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }

                    ZStack {
                        Circle().stroke(.white.opacity(0.19), lineWidth: width)
                        Circle()
                            .trim(from: 0, to: progress)
                            .stroke(colors.ringColor, style: StrokeStyle(lineWidth: width, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(.linear(duration: 0.4), value: progress)
                    }
                    .frame(width: diameter, height: diameter)

                    VStack(spacing: span * 0.01) {
                        Text(phase.inhaling ? "深吸气 · 4s" : "慢呼气 · 4s")
                            .foregroundColor(colors.ringColor)
                            .font(.system(size: span * 0.032, weight: .medium, design: .rounded))
                            .contentTransition(.opacity)
                            .animation(.easeInOut(duration: 0.22), value: phase.inhaling)
                        Text(countdown)
                            .font(.system(size: span * 0.098, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                        Text(Date(), style: .time)
                            .font(.system(size: span * 0.029, weight: .medium, design: .rounded))
                            .foregroundColor(.white.opacity(0.78))
                    }
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: span * 0.36, height: span * 0.36)
                }
                .frame(width: span * 1.28, height: span)
            }
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
    }
}
