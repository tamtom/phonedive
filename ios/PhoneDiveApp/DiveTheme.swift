import SwiftUI

/// PhoneDive visual language: Mobile Dive's luminous sky canvas, floating glass cloud,
/// frosted cards, and capsule buttons — colored from PhoneDive's own Sky & Origami Glider app icon.
enum DivePalette {
    // Typography & surfaces
    static let ink = Color(red: 0.047, green: 0.118, blue: 0.220)          // #0C1E38 deep ocean navy
    static let detail = Color(red: 0.278, green: 0.376, blue: 0.498)       // #47607F sky slate
    static let muted = Color(red: 0.412, green: 0.506, blue: 0.620)        // #69819E airy slate
    static let hairline = ink.opacity(0.09)

    // Sky canvas (from AppIcon sky #218DFA -> #45B0F8 -> #C5EAFC -> sunlit white)
    static let skyTop = Color(red: 0.808, green: 0.918, blue: 1.000)       // #CEEAF? -> #CEEAFF
    static let skyCalmTop = Color(red: 0.886, green: 0.949, blue: 1.000)   // #E2F2FF
    static let skySheet = Color(red: 0.937, green: 0.969, blue: 0.996)     // #EFF7FE
    static let fieldFill = Color.white.opacity(0.92)
    static let cardFill = Color.white.opacity(0.84)

    // App icon brand accents
    static let skyBlue = Color(red: 0.129, green: 0.553, blue: 0.980)      // #218DFA icon sky blue
    static let skyDeep = Color(red: 0.063, green: 0.424, blue: 0.886)      // #106CE2 deep azure
    static let skyCyan = Color(red: 0.298, green: 0.761, blue: 0.976)      // #4CC2F9 lower icon sky
    static let sunGold = Color(red: 0.961, green: 0.678, blue: 0.239)      // #F5AD3D origami amber wing
    static let sunGlow = Color(red: 1.000, green: 0.894, blue: 0.678)      // #FFE4AD top icon sunlight
    static let coral = Color(red: 0.941, green: 0.396, blue: 0.290)        // #F0654A origami coral wing
    static let coralDeep = Color(red: 0.851, green: 0.247, blue: 0.255)    // #D93F41 stop / alert
    static let sea = Color(red: 0.051, green: 0.580, blue: 0.533)          // #0D9488 live / verified teal

    static let primaryGradient = LinearGradient(
        colors: [Color(red: 0.149, green: 0.576, blue: 0.988), skyDeep],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let stopGradient = LinearGradient(
        colors: [coral, coralDeep],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let sunsetGradient = LinearGradient(
        colors: [sunGold, coral],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

/// Icon-derived soft badge hues so every row and suggestion belongs to the same app.
enum DiveHue {
    case sky, sun, coral, cloud, teal

    var colors: [Color] {
        switch self {
        case .sky:   [Color(red: 0.74, green: 0.90, blue: 1.00), Color(red: 0.47, green: 0.77, blue: 0.99)]
        case .sun:   [Color(red: 1.00, green: 0.93, blue: 0.74), Color(red: 0.99, green: 0.80, blue: 0.47)]
        case .coral: [Color(red: 1.00, green: 0.86, blue: 0.81), Color(red: 0.98, green: 0.66, blue: 0.57)]
        case .cloud: [Color(red: 0.80, green: 0.96, blue: 1.00), Color(red: 0.55, green: 0.87, blue: 0.98)]
        case .teal:  [Color(red: 0.76, green: 0.97, blue: 0.93), Color(red: 0.50, green: 0.88, blue: 0.83)]
        }
    }
}

/// Full-bleed sunlit sky gradient with soft atmospheric blooms sampled from PhoneDive's app icon:
/// azure zenith, warm golden sunlight from above, luminous lower cyan haze, and a whisper of coral-peach.
struct DiveSky: View {
    /// Calmer atmospheric wash behind settings and reading sheets.
    var calm = false

    var body: some View {
        GeometryReader { geo in
            let r = min(geo.size.width, geo.size.height * 0.72)
            ZStack {
                LinearGradient(
                    colors: [calm ? DivePalette.skyCalmTop : DivePalette.skyTop, .white, DivePalette.skySheet],
                    startPoint: .top,
                    endPoint: .bottom
                )
                Group {
                    // Bright azure sky bloom (upper-left)
                    RadialGradient(
                        colors: [Color(red: 0.30, green: 0.73, blue: 1.00).opacity(0.46), .clear],
                        center: UnitPoint(x: 0.02, y: calm ? 0.02 : 0.14),
                        startRadius: 0,
                        endRadius: r * 0.90
                    )
                    // Warm golden sun halo (top center-right, echoing the icon's sunlit zenith)
                    RadialGradient(
                        colors: [DivePalette.sunGlow.opacity(0.68), .clear],
                        center: UnitPoint(x: 0.58, y: calm ? -0.04 : 0.03),
                        startRadius: 0,
                        endRadius: r * 0.68
                    )
                    // Crisp lower cloud cyan drift (left-mid)
                    RadialGradient(
                        colors: [Color(red: 0.45, green: 0.86, blue: 1.00).opacity(0.40), .clear],
                        center: UnitPoint(x: 0.08, y: calm ? 0.32 : 0.46),
                        startRadius: 0,
                        endRadius: r * 0.76
                    )
                    // Soft coral-peach under-wing warmth (right-mid)
                    RadialGradient(
                        colors: [Color(red: 1.00, green: 0.81, blue: 0.73).opacity(0.42), .clear],
                        center: UnitPoint(x: 0.96, y: calm ? 0.24 : 0.38),
                        startRadius: 0,
                        endRadius: r * 0.66
                    )
                }
                .opacity(calm ? 0.62 : 1)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Frosted cloud-glass card matching Mobile Dive's airy surface craft in PhoneDive's palette.
extension View {
    func diveCard(radius: CGFloat = 24) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(DivePalette.cardFill, in: shape)
            .overlay(shape.stroke(Color.white, lineWidth: 1))
            .shadow(color: DivePalette.ink.opacity(0.06), radius: 14, y: 6)
    }
}

/// Generous capsule CTA button with PhoneDive's sky-blue or coral-sunset gradient and spring press feel.
struct DiveButtonStyle: ButtonStyle {
    enum Tone { case primary, stop, quiet, teal }
    let tone: Tone
    let large: Bool

    init(_ tone: Tone = .primary, large: Bool = false) {
        self.tone = tone
        self.large = large
    }

    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeBody(configuration: Configuration) -> some View {
        let quiet = tone == .quiet
        configuration.label
            .font(large ? .title3.weight(.semibold) : .headline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 20)
            .padding(.vertical, large ? 15 : 13)
            .frame(maxWidth: .infinity, minHeight: large ? 60 : 52)
            .foregroundStyle(quiet ? DivePalette.ink : .white)
            .background {
                switch tone {
                case .primary:
                    Capsule().fill(DivePalette.primaryGradient)
                        .shadow(color: DivePalette.skyBlue.opacity(0.28), radius: 14, y: 6)
                case .stop:
                    Capsule().fill(DivePalette.stopGradient)
                        .shadow(color: DivePalette.coralDeep.opacity(0.28), radius: 14, y: 6)
                case .teal:
                    Capsule().fill(LinearGradient(
                        colors: [Color(red: 0.08, green: 0.70, blue: 0.63), DivePalette.sea],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
                        .shadow(color: DivePalette.sea.opacity(0.24), radius: 12, y: 5)
                case .quiet:
                    Capsule().fill(Color.white.opacity(0.92))
                        .shadow(color: DivePalette.ink.opacity(0.05), radius: 10, y: 4)
                }
            }
            .overlay(
                Capsule().stroke(
                    quiet ? DivePalette.ink.opacity(0.11) : Color.white.opacity(0.28),
                    lineWidth: 1
                )
            )
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduced ? 0.975 : 1)
            .opacity(!enabled ? 0.5 : configuration.isPressed ? 0.86 : 1)
            .animation(reduced ? nil : .smooth(duration: 0.16), value: configuration.isPressed)
    }
}

/// Gradient-backed rounded badge for icons on cards and settings rows.
struct DiveIconBadge: View {
    let systemName: String
    let hue: DiveHue
    var size: CGFloat = 32

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(DivePalette.ink)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: hue.colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
            )
            .accessibilityHidden(true)
    }
}

/// PhoneDive's crisp Origami Paper Glider with folded white wings and vibrant warm amber-to-coral under-wing,
/// directly distilled from AppIcon-1024.png.
struct DiveGliderMark: View {
    var shadowOpacity: Double = 0.24
    var outlined: Bool = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let keel = Path { p in
                p.move(to: CGPoint(x: w * 0.26, y: h * 0.54))
                p.addLine(to: CGPoint(x: w * 0.90, y: h * 0.72))
                p.addLine(to: CGPoint(x: w * 0.44, y: h * 0.84))
                p.addLine(to: CGPoint(x: w * 0.31, y: h * 0.74))
                p.closeSubpath()
            }
            let backWing = Path { p in
                p.move(to: CGPoint(x: w * 0.48, y: h * 0.14))
                p.addLine(to: CGPoint(x: w * 0.93, y: h * 0.71))
                p.addLine(to: CGPoint(x: w * 0.40, y: h * 0.46))
                p.closeSubpath()
            }
            let crease = Path { p in
                p.move(to: CGPoint(x: w * 0.40, y: h * 0.46))
                p.addLine(to: CGPoint(x: w * 0.93, y: h * 0.71))
                p.addLine(to: CGPoint(x: w * 0.30, y: h * 0.59))
                p.closeSubpath()
            }
            let frontWing = Path { p in
                p.move(to: CGPoint(x: w * 0.07, y: h * 0.41))
                p.addLine(to: CGPoint(x: w * 0.36, y: h * 0.36))
                p.addLine(to: CGPoint(x: w * 0.93, y: h * 0.71))
                p.addLine(to: CGPoint(x: w * 0.22, y: h * 0.55))
                p.closeSubpath()
            }
            ZStack {
                keel.fill(LinearGradient(
                    colors: [Color(red: 1.00, green: 0.68, blue: 0.20), Color(red: 0.95, green: 0.35, blue: 0.23)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                backWing.fill(LinearGradient(
                    colors: [.white, Color(red: 0.92, green: 0.97, blue: 1.0)],
                    startPoint: .top, endPoint: .bottomTrailing
                ))
                crease.fill(LinearGradient(
                    colors: [Color(red: 0.72, green: 0.85, blue: 0.97), Color(red: 0.55, green: 0.74, blue: 0.93)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                frontWing.fill(LinearGradient(
                    colors: [.white, Color(red: 0.95, green: 0.98, blue: 1.0)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                if outlined {
                    let edge = DivePalette.ink.opacity(0.28)
                    let lw = max(0.8, w * 0.032)
                    keel.stroke(edge, style: StrokeStyle(lineWidth: lw, lineJoin: .round))
                    backWing.stroke(edge, style: StrokeStyle(lineWidth: lw, lineJoin: .round))
                    frontWing.stroke(edge, style: StrokeStyle(lineWidth: lw, lineJoin: .round))
                }
            }
            .shadow(color: DivePalette.ink.opacity(shadowOpacity), radius: w * 0.07, y: h * 0.06)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// Six smooth scalloped cloud arcs (adapted from Mobile Dive's CloudShape) for the floating hero emblem.
private struct DiveCloudShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let turn = CGFloat.pi / 3
        func point(_ angle: CGFloat, _ r: CGFloat) -> CGPoint {
            CGPoint(
                x: rect.midX + rect.width * r * cos(angle),
                y: rect.midY + rect.height * r * sin(angle)
            )
        }
        for n in 0..<6 {
            let a = CGFloat(n) * turn + 0.14
            let start = point(a - turn * 0.45, 0.457)
            if n == 0 { p.move(to: start) }
            p.addCurve(
                to: point(a + turn * 0.45, 0.457),
                control1: point(a - 0.247, 0.555),
                control2: point(a + 0.247, 0.555)
            )
            p.addQuadCurve(
                to: point(a + turn * 0.55, 0.457),
                control: point(a + turn * 0.5, 0.444)
            )
        }
        p.closeSubpath()
        return p
    }
}

/// Smooth local amplitude & phase driver so animations stay silky without invalidating parent views.
@MainActor
final class DiveLightDriver {
    private var elapsed = 0.2
    private var amplitude = 0.0
    private var lastTime: Double?

    func sample(time: Double, level: Double, live: Bool, paused: Bool, reduced: Bool) -> (elapsed: Double, amplitude: Double) {
        if reduced {
            lastTime = nil
            return (0.2, live ? 0.42 : 0)
        }
        if paused {
            lastTime = nil
            return (elapsed, amplitude)
        }
        let dt = lastTime.map { min(0.067, max(0, time - $0)) } ?? (1.0 / 30)
        lastTime = time
        let raw = min(1, max(0, level))
        let target: Double
        if live {
            let gated = raw <= 0.025 ? 0 : (raw - 0.025) / 0.975
            target = min(1, max(0, (1 - exp(-3 * gated)) / (1 - exp(-3))))
        } else {
            target = 0
        }
        let tau = target > amplitude ? 0.08 : 0.26
        amplitude += (target - amplitude) * (1 - exp(-dt / tau))
        elapsed += dt * (live ? 1.15 : 0.72)
        return (elapsed, amplitude)
    }
}

/// Gentle floating hover at rest, matching Mobile Dive's FlightBob without redrawing the glass.
struct DiveBob: ViewModifier {
    let active: Bool
    @State private var driver = DiveLightDriver()
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        let still = reduced || !active
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { clock in
            let sample = driver.sample(
                time: clock.date.timeIntervalSinceReferenceDate,
                level: 0, live: false, paused: still, reduced: reduced
            )
            content.offset(y: reduced ? 0 : 2.5 * sin(sample.elapsed * 2.2))
        }
    }
}

/// Glossy scalloped sky-cloud emblem filled with PhoneDive's AppIcon gradients
/// (vibrant sky azure, bright cyan, sunlit golden zenith glow, and warm coral-amber shimmer)
/// cradling the signature Origami Paper Glider or active session symbol.
struct DiveCloud: View {
    var symbol: String? = nil
    var level: Double = 0
    var live = false
    var moving = false
    var alert = false
    var paused = false

    @State private var driver = DiveLightDriver()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene

    var body: some View {
        let still = reduced || paused || scene != .active || !(live || moving)
        TimelineView(.animation(minimumInterval: live ? 1 / 30 : 1 / 18, paused: still)) { clock in
            let sample = driver.sample(
                time: clock.date.timeIntervalSinceReferenceDate,
                level: level, live: live, paused: still, reduced: reduced
            )
            let wave = still ? 0 : sin(sample.elapsed * 2.2)
            let power = reduced && live ? level : sample.amplitude
            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height)
                ZStack {
                    glass(side, wave, power)
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: side * 0.32, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .shadow(color: DivePalette.ink.opacity(0.24), radius: side * 0.04, y: side * 0.02)
                    } else {
                        DiveGliderMark()
                            .frame(width: side * 0.56, height: side * 0.56)
                            .offset(x: -side * 0.01, y: side * 0.01)
                    }
                }
                .frame(width: side, height: side)
                .scaleEffect(reduced ? 1 : 1 + 0.095 * power + 0.012 * wave)
                .offset(y: wave * side * 0.016)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("PhoneDive")
        .accessibilityHidden(!live)
    }

    private func glass(_ d: CGFloat, _ wave: Double, _ power: Double) -> some View {
        let cloud = DiveCloudShape()
        let topSky = alert ? DivePalette.sunGold : Color(red: 0.38, green: 0.85, blue: 1.00)
        let midBlue = alert ? DivePalette.coral : DivePalette.skyBlue
        let deepBlue = alert ? DivePalette.coralDeep : DivePalette.skyDeep
        let warmEdge = alert ? DivePalette.sunGlow : Color(red: 0.99, green: 0.67, blue: 0.44)
        let rim = LinearGradient(
            colors: [.white, .white.opacity(0.24), .white.opacity(0.92), .white.opacity(0.55)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        return ZStack {
            LinearGradient(
                colors: [topSky, midBlue, deepBlue, warmEdge],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            // Top warm sunlit zenith halo (directly from AppIcon top center)
            RadialGradient(
                colors: [DivePalette.sunGlow.opacity(alert ? 0.65 : 0.72), .clear],
                center: UnitPoint(x: 0.50 + wave * 0.06, y: 0.08),
                startRadius: 0,
                endRadius: d * 0.44
            )
            // Breathing bright cyan sky shimmer
            RadialGradient(
                colors: [Color(red: 0.42, green: 0.91, blue: 1.00).opacity(alert ? 0.25 : 0.85), .clear],
                center: UnitPoint(x: 0.28 + wave * 0.12, y: 0.42 + power * 0.14),
                startRadius: 0,
                endRadius: d * 0.50
            )
            // Warm coral-amber sunset shimmer on lower-right edge
            RadialGradient(
                colors: [DivePalette.coral.opacity(alert ? 0.85 : 0.62), .clear],
                center: UnitPoint(x: 0.76, y: 0.88 - 0.08 * power),
                startRadius: 0,
                endRadius: d * 0.42
            )
            // Glossy top-left glass specular highlight
            RadialGradient(
                colors: [.white.opacity(0.84), .white.opacity(0.24), .clear],
                center: UnitPoint(x: 0.30 + wave * 0.04, y: 0.14),
                startRadius: 0,
                endRadius: d * 0.18
            )
            // Subtle lower-right glass caustic
            RadialGradient(
                colors: [.white.opacity(0.55), .clear],
                center: UnitPoint(x: 0.80, y: 0.75),
                startRadius: 0,
                endRadius: d * 0.11
            )
            cloud.stroke(.white.opacity(0.82), lineWidth: d * 0.11).blur(radius: d * 0.042)
            cloud.stroke(midBlue.opacity(0.45), lineWidth: d * 0.036).blur(radius: d * 0.015)
            cloud.stroke(rim, lineWidth: d * 0.025).padding(d * 0.022).blur(radius: d * 0.009)
            cloud.stroke(.white.opacity(0.76), lineWidth: d * 0.011).padding(d * 0.021)
        }
        .clipShape(cloud)
        .overlay(cloud.stroke(midBlue.opacity(0.32), lineWidth: d * 0.006))
        .shadow(color: (alert ? DivePalette.coralDeep : DivePalette.skyBlue).opacity(0.24 + power * 0.22), radius: d * 0.13, y: d * 0.09)
    }
}
