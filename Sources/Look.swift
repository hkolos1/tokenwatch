import SwiftUI

// MARK: - Look

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
}

extension Color {
    /// Resolves per appearance, so the same palette works in light and dark.
    init(light: UInt32, dark: UInt32) {
        func ns(_ h: UInt32) -> NSColor { NSColor(Color(hex: h)) }
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? ns(dark) : ns(light) })
    }
}

let neon = [Color(light: 0x0891B2, dark: 0x5EF2FF), Color(light: 0x7C3AED, dark: 0x9B6BFF)]
let islandFill = Color(light: 0xF6F6F8, dark: 0x000000)

func palette(_ p: Double) -> [Color] {
    p >= 90 ? [Color(hex: 0xFF3B5C), Color(hex: 0xFF8A3D)]
        : p >= 70 ? [Color(light: 0xD97706, dark: 0xFFB13D), Color(hex: 0xFF5FA2)]
        : neon
}

/// "system" | "light" | "dark", stored under UserDefaults key "appearance".
func applyAppearance(_ mode: String) {
    NSApp.appearance = mode == "light" ? NSAppearance(named: .aqua) : mode == "dark" ? NSAppearance(named: .darkAqua) : nil
}

func sev(_ l: Limit) -> Double { l.hitDate != nil ? max(l.effective, 75) : l.effective }

/// Coloured text button, no pill: neon when selected, dim otherwise.
func choice(_ label: String, _ selected: Bool, size: CGFloat = 12, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Text(label).font(jb(size, selected ? .bold : .regular))
            .foregroundStyle(selected ? AnyShapeStyle(LinearGradient(colors: neon, startPoint: .leading, endPoint: .trailing))
                                      : AnyShapeStyle(Color.primary.opacity(0.45)))
    }
    .buttonStyle(.plain)
}

func jb(_ size: CGFloat, _ w: Font.Weight = .regular) -> Font { .custom("JetBrains Mono", size: size).weight(w) }

func caption(_ s: String) -> some View {
    Text(s).font(jb(9.5, .semibold)).tracking(1.8).foregroundStyle(Color.primary.opacity(0.42))
}

/// Narrow neck hugging the notch (keeps menu bar icons visible), body flaring out below the menu bar.
struct IslandShape: Shape {
    var neckW: CGFloat
    var neckH: CGFloat
    var bodyW: CGFloat
    var bodyH: CGFloat
    var radius: CGFloat
    let flare: CGFloat = 7
    let fillet: CGFloat = 14

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(neckH, bodyW), AnimatablePair(bodyH, radius)) }
        set { neckH = newValue.first.first; bodyW = newValue.first.second; bodyH = newValue.second.first; radius = newValue.second.second }
    }

    func path(in rect: CGRect) -> Path {
        let cx = rect.midX, L = cx - neckW / 2, R = cx + neckW / 2
        let bl = cx - bodyW / 2, br = cx + bodyW / 2, nh = neckH, bottom = nh + bodyH
        let ext = max(0, (bodyW - neckW) / 2)
        let f = min(fillet, ext / 2), rt = min(radius, ext - f), rb = min(radius, bodyH / 2)
        var p = Path()
        p.move(to: CGPoint(x: L - flare, y: 0))
        p.addQuadCurve(to: CGPoint(x: L, y: flare), control: CGPoint(x: L, y: 0))
        p.addLine(to: CGPoint(x: L, y: nh - f))
        p.addQuadCurve(to: CGPoint(x: L - f, y: nh), control: CGPoint(x: L, y: nh))
        p.addLine(to: CGPoint(x: bl + rt, y: nh))
        p.addQuadCurve(to: CGPoint(x: bl, y: nh + rt), control: CGPoint(x: bl, y: nh))
        p.addLine(to: CGPoint(x: bl, y: bottom - rb))
        p.addQuadCurve(to: CGPoint(x: bl + rb, y: bottom), control: CGPoint(x: bl, y: bottom))
        p.addLine(to: CGPoint(x: br - rb, y: bottom))
        p.addQuadCurve(to: CGPoint(x: br, y: bottom - rb), control: CGPoint(x: br, y: bottom))
        p.addLine(to: CGPoint(x: br, y: nh + rt))
        p.addQuadCurve(to: CGPoint(x: br - rt, y: nh), control: CGPoint(x: br, y: nh))
        p.addLine(to: CGPoint(x: R + f, y: nh))
        p.addQuadCurve(to: CGPoint(x: R, y: nh - f), control: CGPoint(x: R, y: nh))
        p.addLine(to: CGPoint(x: R, y: flare))
        p.addQuadCurve(to: CGPoint(x: R + flare, y: 0), control: CGPoint(x: R, y: 0))
        p.closeSubpath()
        return p
    }
}

struct Ring: View {
    let value: Double
    var ghost: Double = 0
    let width: CGFloat
    let colors: [Color]
    var glow: CGFloat = 6

    var body: some View {
        let v = max(0.002, min(value, 100) / 100)
        ZStack {
            Circle().stroke(LinearGradient(colors: [Color.primary.opacity(0.10), Color.primary.opacity(0.03)], startPoint: .top, endPoint: .bottom), lineWidth: width)
            if ghost > value {
                Circle().trim(from: 0, to: min(ghost, 100) / 100)
                    .stroke(colors[1].opacity(0.5), style: StrokeStyle(lineWidth: max(1.2, width * 0.18), lineCap: .round))
            }
            Circle().trim(from: 0, to: v)
                .stroke(AngularGradient(colors: colors, center: .center, startAngle: .zero, endAngle: .degrees(360 * v)),
                        style: StrokeStyle(lineWidth: width, lineCap: .round))
                .shadow(color: colors[1].opacity(0.8), radius: glow)
        }
        .rotationEffect(.degrees(-90))
    }
}

/// Drain → spill → full sweep → settle, driven by time since the reset so it needs no animation state.
struct ResetRing: View {
    let fx: ResetFx
    let width: CGFloat
    var glow: CGFloat = 3

    static func value(_ fx: ResetFx, _ t: Double) -> Double {
        func ease(_ x: Double) -> Double { x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2 }
        switch t {
        case ..<0.7: return fx.prev * (1 - ease(t / 0.7))                       // drain
        case ..<1.4: return 100 * ease((t - 0.7) / 0.7)                         // sweep full
        case ..<2.0: return 100 + (fx.now - 100) * ease((t - 1.4) / 0.6)        // settle
        default: return fx.now
        }
    }

    var body: some View {
        TimelineView(.animation) { tl in
            let t = tl.date.timeIntervalSince(fx.start), v = Self.value(fx, t)
            let flash = t > 0.7 && t < 1.6 ? sin((t - 0.7) / 0.9 * .pi) : 0
            ZStack {
                Ring(value: v, width: width, colors: neon, glow: glow + 8 * flash)
                // spill: drops fall from the shrinking tip while the ring drains
                GeometryReader { g in
                    let r = g.size.width / 2
                    ForEach(0..<7, id: \.self) { i in
                        let born = Double(i) * 0.08, age = t - born
                        if age > 0 && age < 0.9 {
                            let at = Self.value(fx, born) / 100 * 2 * .pi - .pi / 2
                            let x = r + cos(at) * r + CGFloat(i % 2 == 0 ? 1 : -1) * CGFloat(age) * r * 0.5
                            let y = r + sin(at) * r + CGFloat(age * age) * r * 3
                            Circle().fill(neon[i % 2]).frame(width: width * 0.9, height: width * 0.9)
                                .position(x: x, y: y).opacity(1 - age / 0.9)
                                .shadow(color: neon[1].opacity(0.8), radius: 3)
                        }
                    }
                }
            }
        }
    }
}

// TimelineView-driven (no repeatForever state) so the loop never leaks into parent layout animations
struct Spinner: View {
    var size: CGFloat = 18
    var width: CGFloat = 2.5

    var body: some View {
        TimelineView(.animation) { t in
            let deg = t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9 * 360
            Circle().trim(from: 0, to: 0.72)
                .stroke(AngularGradient(colors: [neon[0].opacity(0), neon[0], neon[1]], center: .center),
                        style: StrokeStyle(lineWidth: width, lineCap: .round))
                .shadow(color: neon[1].opacity(0.7), radius: width * 1.5)
                .rotationEffect(.degrees(deg))
        }
        .frame(width: size, height: size)
    }
}

struct Skeleton: View {
    let width: CGFloat

    var body: some View {
        TimelineView(.animation) { t in
            let o = 0.08 + 0.05 * sin(t.date.timeIntervalSinceReferenceDate * 4)
            Capsule().fill(Color.primary.opacity(o))
        }
        .frame(width: width, height: 8)
    }
}

struct Ticks: View {
    let radius: CGFloat

    var body: some View {
        ZStack {
            ForEach(0..<60, id: \.self) { i in
                let major = i % 5 == 0
                Capsule().fill(Color.primary.opacity(major ? 0.32 : 0.10))
                    .frame(width: major ? 1.6 : 1, height: major ? 6 : 3)
                    .offset(y: -radius)
                    .rotationEffect(.degrees(Double(i) * 6))
            }
        }
    }
}
