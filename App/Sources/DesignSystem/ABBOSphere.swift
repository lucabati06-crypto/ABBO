import SwiftUI

/// What the assistant is doing, which drives the sphere's motion (spec §7).
enum SphereState: Equatable {
    case idle
    case listening(level: Double)
    case processing
    case speaking(level: Double)
    case error
}

/// ABBO's identity: a dark sphere made of thin, luminous wavy lines.
/// Drawn with Canvas so it stays sharp at any size and costs little battery.
/// Respects Reduce Motion by holding still in every state.
struct ABBOSphere: View {
    var state: SphereState = .idle
    var lineCount: Int = 34

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion || state == .idle || state == .error {
                SphereCanvas(time: 0.6, state: state, lineCount: lineCount)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    SphereCanvas(time: context.date.timeIntervalSinceReferenceDate, state: state, lineCount: lineCount)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        switch state {
        case .idle: return "ABBO"
        case .listening: return "ABBO is listening"
        case .processing: return "ABBO is thinking"
        case .speaking: return "ABBO is speaking"
        case .error: return "ABBO ran into a problem"
        }
    }
}

private struct SphereCanvas: View {
    let time: TimeInterval
    let state: SphereState
    let lineCount: Int

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let radius = side / 2
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let ball = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: side, height: side))

            // Body: near-black with a soft top-left light.
            context.fill(ball, with: .radialGradient(
                Gradient(colors: [Color(white: 0.22), Color(white: 0.05)]),
                center: CGPoint(x: center.x - radius * 0.35, y: center.y - radius * 0.4),
                startRadius: 0,
                endRadius: radius * 1.3
            ))

            var inner = context
            inner.clip(to: ball)

            let (amplitude, speed) = motion
            let phase = time * speed
            let lineWidth = max(0.5, side / 260)

            for index in 0..<lineCount {
                let fraction = Double(index) / Double(lineCount - 1)        // 0 … 1
                let offset = (fraction - 0.5) * 1.5                         // vertical placement of the line
                var path = Path()
                let steps = 48
                for step in 0...steps {
                    let t = Double(step) / Double(steps) * 2 - 1           // -1 … 1 across the sphere
                    // An S-shaped swirl whose bend grows toward the middle lines.
                    let bend = sin(.pi * t + phase + fraction * 1.4) * (0.32 + amplitude) * (1 - abs(offset) * 0.45)
                    let y = offset + bend * 0.55
                    // Squash toward the rim to suggest a 3D surface.
                    let rimFactor = sqrt(max(0, 1 - t * t * 0.92))
                    let point = CGPoint(x: center.x + t * radius, y: center.y + y * radius * rimFactor)
                    if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                // Brightest band along the middle of the swirl.
                let glow = 0.18 + 0.62 * exp(-pow((fraction - 0.55) * 3.2, 2))
                inner.stroke(path, with: .color(.white.opacity(glow)), lineWidth: lineWidth)
            }

            // Rim light, tinted only when reporting an error.
            let rimColor: Color = state == .error ? Color(hex: "#FF3B30").opacity(0.8) : .white.opacity(0.35)
            context.stroke(ball, with: .color(rimColor), lineWidth: lineWidth * 1.5)
        }
        .drawingGroup()
    }

    /// Amplitude and speed for each state.
    private var motion: (Double, Double) {
        switch state {
        case .idle: return (0, 0)
        case .error: return (0, 0)
        case .processing: return (0.12, 1.6)
        case .listening(let level): return (0.04 + min(max(level, 0), 1) * 0.3, 2.4)
        case .speaking(let level): return (0.06 + min(max(level, 0), 1) * 0.25, 2.0)
        }
    }
}

#Preview("Sphere states") {
    VStack(spacing: 24) {
        ABBOSphere(state: .idle).frame(width: 160)
        HStack(spacing: 24) {
            ABBOSphere(state: .processing).frame(width: 80)
            ABBOSphere(state: .listening(level: 0.6)).frame(width: 80)
            ABBOSphere(state: .error).frame(width: 80)
        }
    }
    .padding()
    .background(Color.black)
}
