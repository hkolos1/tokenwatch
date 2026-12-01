import Charts
import ImageIO
import Foundation
import SwiftUI

// MARK: - Models

struct Limit {
    let name: String
    let used: Double
    let resetsAt: Date
    let windowMin: Double

    var effective: Double { resetsAt < Date() ? 0 : used }
    var elapsedMin: Double { max(1, windowMin - resetsAt.timeIntervalSinceNow / 60) }
    var elapsedFrac: Double { elapsedMin / windowMin }
    // ponytail: linear pace from window start; switch to rolling-rate from sampled history if bursts mislead
    var projected: Double { effective * windowMin / elapsedMin }
    var hitDate: Date? {
        guard effective > 0, projected > 100 else { return nil }
        return Date().addingTimeInterval((100 - effective) / (effective / elapsedMin) * 60)
    }
}

struct Provider {
    let name: String
    let short: String
    var limits: [Limit]
    var note: String?
    var updated: Date?
}

struct Row: Identifiable {
    let id: String
    let value: Double
}

struct Day: Identifiable {
    let id: Date
    let cost: Double
}

struct Usage {
    var today = 0.0, week = 0.0, month = 0.0
    var days: [Day] = []
    var projects: [Row] = []
    var models: [Row] = []
}

struct Entry {
    let ts: Date
    let project: String
    let model: String
    let cost: Double
    let tokens: Double
}

// MARK: - Helpers

let home = FileManager.default.homeDirectoryForCurrentUser
let isoFrac: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()
let iso = ISO8601DateFormatter()

func parseDate(_ s: String?) -> Date? {
    guard let s else { return nil }
    return isoFrac.date(from: s) ?? iso.date(from: s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression))
}

func sh(_ args: [String]) -> String? {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: args[0])
    p.arguments = Array(args.dropFirst())
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
}

struct JFile {
    let url: URL
    let mtime: Date
}

func jsonlFiles(_ root: URL) -> [JFile] {
    guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
    return en.compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" }.map {
        JFile(url: $0, mtime: (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
    }
}

func project(_ cwd: String?) -> String {
    guard let cwd, !cwd.isEmpty else { return "?" }
    return URL(fileURLWithPath: cwd).lastPathComponent
}

func dur(_ d: Date) -> String {
    let m = max(0, Int(d.timeIntervalSinceNow / 60))
    if m >= 1440 { return "\(m / 1440)d \(m % 1440 / 60)h" }
    return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
}

func ago(_ d: Date) -> String {
    let m = Int(-d.timeIntervalSinceNow / 60)
    if m < 1 { return "just now" }
    if m < 60 { return "\(m) min ago" }
    if m < 1440 { return "\(m / 60) h ago" }
    return "\(m / 1440) d ago"
}

func clock(_ d: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_GB")
    f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm" : "EEE HH:mm"
    return f.string(from: d)
}

func money(_ v: Double) -> String { String(format: v >= 100 ? "$%.0f" : "$%.2f", v) }

func toks(_ v: Double) -> String {
    v >= 1e9 ? String(format: "%.1fB", v / 1e9) : v >= 1e6 ? String(format: "%.1fM", v / 1e6) : String(format: "%.0fk", v / 1e3)
}

func color(_ pct: Double) -> Color { pct >= 90 ? .red : pct >= 70 ? .orange : .green }

// MARK: - Pricing (USD per MTok: input, output, cache read)

// ponytail: hardcoded list prices (2026-11); cache write assumed 1.25x input (5m) / 2x (1h). Update when prices change.
let prices: [(String, Double, Double, Double)] = [
    ("fable-5-2", 8, 40, 0.20), ("mythos-5-2", 8, 40, 0.20),
    ("fable-5", 10, 50, 1.0), ("mythos-5", 10, 50, 1.0),
    ("opus-5-5", 4, 20, 0.20), ("opus-5", 5, 25, 0.50), ("opus-4", 5, 25, 0.50),
    ("sonnet-5-5", 2, 10, 0.10), ("sonnet-5", 2, 10, 0.20), ("sonnet-4", 3, 15, 0.30),
    ("haiku-5-5", 0.10, 0.50, 0.01), ("haiku-4", 1, 5, 0.10),
]

// MARK: - Live limits

func claudeToken() -> String? {
    guard let s = sh(["/usr/bin/security", "find-generic-password", "-s", "Claude Code-credentials", "-w"]),
          let j = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any],
          let o = j["claudeAiOauth"] as? [String: Any] else { return nil }
    return o["accessToken"] as? String
}

func fetchClaude() async -> Provider {
    var p = Provider(name: "Claude", short: "C", limits: [])
    guard let tok = claudeToken() else { p.note = "No Claude Code login found in Keychain"; return p }
    var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!, timeoutInterval: 15)
    req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
    req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
    do {
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200, let j = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            p.note = code == 401 ? "Token expired, open Claude Code" : "HTTP error \(code)"
            return p
        }
        let keys = [("five_hour", "Session (5h)", 300.0), ("seven_day", "Weekly", 10080.0),
                    ("seven_day_opus", "Weekly Opus", 10080.0), ("seven_day_sonnet", "Weekly Sonnet", 10080.0)]
        for (k, name, w) in keys {
            if let o = j[k] as? [String: Any], let u = (o["utilization"] as? NSNumber)?.doubleValue,
               let r = parseDate(o["resets_at"] as? String) {
                p.limits.append(Limit(name: name, used: u, resetsAt: r, windowMin: w))
            }
        }
        if let e = j["extra_usage"] as? [String: Any], e["is_enabled"] as? Bool == true,
           let used = (e["used_credits"] as? NSNumber)?.doubleValue {
            p.note = "Extra usage spent: \(used)"
        }
        p.updated = Date()
    } catch {
        p.note = "Offline: \(error.localizedDescription)"
    }
    return p
}

// MARK: - Local log scanner

final class LogScanner {
    private var claudeCache: [String: (Date, [String: Entry])] = [:]
    private let needle = Data("\"usage\"".utf8)

    func parseClaude(_ url: URL) -> [String: Entry] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        var out: [String: Entry] = [:]
        for line in data.split(separator: UInt8(ascii: "\n")) where line.range(of: needle) != nil {
            guard let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  j["type"] as? String == "assistant",
                  let msg = j["message"] as? [String: Any], let u = msg["usage"] as? [String: Any],
                  let ts = parseDate(j["timestamp"] as? String) else { continue }
            let model = msg["model"] as? String ?? "?"
            if model.hasPrefix("<") { continue }
            func n(_ k: String, _ d: [String: Any] = u) -> Double { (d[k] as? NSNumber)?.doubleValue ?? 0 }
            let inp = n("input_tokens"), out_ = n("output_tokens"), read = n("cache_read_input_tokens")
            var w5 = n("cache_creation_input_tokens"), w1 = 0.0
            if let cc = u["cache_creation"] as? [String: Any] { w5 = n("ephemeral_5m_input_tokens", cc); w1 = n("ephemeral_1h_input_tokens", cc) }
            var cost = 0.0
            if let p = prices.first(where: { model.contains($0.0) }) {
                cost = (inp * p.1 + out_ * p.2 + read * p.3 + w5 * p.1 * 1.25 + w1 * p.1 * 2) / 1e6
                if u["speed"] as? String == "fast" { cost *= 2 }
            }
            let key = "\(msg["id"] as? String ?? UUID().uuidString)|\(j["requestId"] as? String ?? "")"
            out[key] = Entry(ts: ts, project: project(j["cwd"] as? String), model: model, cost: cost,
                             tokens: inp + out_ + read + w5 + w1)
        }
        return out
    }

    func scan() -> Usage {
        let now = Date(), cutoff = now.addingTimeInterval(-30 * 86400), week = now.addingTimeInterval(-7 * 86400)
        let cal = Calendar.current, today = cal.startOfDay(for: now)

        var all: [String: Entry] = [:], seen = Set<String>()
        for f in jsonlFiles(home.appendingPathComponent(".claude/projects")) where f.mtime > cutoff {
            let path = f.url.path
            if claudeCache[path]?.0 != f.mtime { claudeCache[path] = (f.mtime, parseClaude(f.url)) }
            seen.insert(path)
            all.merge(claudeCache[path]!.1) { _, new in new }
        }
        claudeCache = claudeCache.filter { seen.contains($0.key) }

        var u = Usage()
        var proj: [String: Double] = [:], mod: [String: Double] = [:], byDay: [Date: Double] = [:]
        for e in all.values where e.ts > cutoff {
            u.month += e.cost
            byDay[cal.startOfDay(for: e.ts), default: 0] += e.cost
            proj[e.project, default: 0] += e.cost
            mod[e.model, default: 0] += e.cost
            if e.ts > week { u.week += e.cost }
            if e.ts > today { u.today += e.cost }
        }
        u.days = (0..<14).reversed().map { i in
            let d = cal.date(byAdding: .day, value: -i, to: today)!
            return Day(id: d, cost: byDay[d] ?? 0)
        }
        u.projects = proj.map { Row(id: $0.key, value: $0.value) }.sorted { $0.value > $1.value }
        u.models = mod.map { Row(id: $0.key.replacingOccurrences(of: "claude-", with: ""), value: $0.value) }.sorted { $0.value > $1.value }

        return u
    }
}

// MARK: - Store

@MainActor
final class Store: ObservableObject {
    @Published var providers: [Provider] = []
    @Published var usage = Usage()
    @Published var scanning = true
    private let scanner = LogScanner()

    init() {
        if CommandLine.arguments.contains("--demo") { loadDemo(); return }
        Task { while true { await refreshLimits(); try? await Task.sleep(for: .seconds(60)) } }
        Task { while true { await refreshUsage(); try? await Task.sleep(for: .seconds(300)) } }
    }

    /// Fake but plausible data for screenshots (`--demo`).
    func loadDemo() {
        let now = Date()
        providers = [Provider(name: "Claude", short: "C", limits: [
            Limit(name: "Session (5h)", used: 42, resetsAt: now.addingTimeInterval(130 * 60), windowMin: 300),
            Limit(name: "Weekly", used: 78, resetsAt: now.addingTimeInterval(2.2 * 86400), windowMin: 10080),
        ], updated: now)]
        let cal = Calendar.current, today = cal.startOfDay(for: now)
        let wave: [Double] = [18, 26, 9, 31, 42, 22, 12, 35, 48, 27, 15, 38, 33, 24.8]
        var u = Usage()
        u.today = 24.80; u.week = 212.40; u.month = 768.90
        u.days = wave.enumerated().map { i, v in Day(id: cal.date(byAdding: .day, value: i - 13, to: today)!, cost: v) }
        u.projects = [("api-gateway", 182.40), ("mobile-app", 141.75), ("design-system", 96.30), ("data-pipeline", 74.10), ("docs-site", 38.65)]
            .map { Row(id: $0.0, value: $0.1) }
        u.models = [("opus-5-5", 702.10), ("sonnet-5-5", 51.20), ("haiku-5-5", 0.42)].map { Row(id: $0.0, value: $0.1) }
        usage = u
        scanning = false
    }

    func refreshLimits() async {
        var claude = await fetchClaude()
        if claude.limits.isEmpty, let old = providers.first(where: { $0.short == "C" }), !old.limits.isEmpty {
            claude.limits = old.limits
            claude.updated = old.updated
        }
        providers = [claude]
    }

    func refreshUsage() async {
        scanning = true
        let s = scanner
        usage = await Task.detached { s.scan() }.value
        scanning = false
    }
}

// MARK: - Notch window

let bodySize = CGSize(width: 630, height: 322)
// ponytail: fixed wing; status item positions need Screen Recording permission to measure
let wing: CGFloat = 50

final class NotchModel: ObservableObject {
    @Published var expanded = false
    @Published var notchW: CGFloat = 190
    @Published var notchH: CGFloat = 32
    @Published var glow: Color?
    var neckW: CGFloat { notchW + wing * 2 }
}

/// Accent colour of the wallpaper strip around the notch, saturated pixels weighted up, boosted so the glow reads.
func wallpaperGlow(_ screen: NSScreen) -> Color? {
    guard let url = NSWorkspace.shared.desktopImageURL(for: screen),
          let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                 kCGImageSourceThumbnailMaxPixelSize: 320] as CFDictionary),
          let crop = img.cropping(to: CGRect(x: img.width * 3 / 10, y: 0, width: img.width * 4 / 10, height: max(1, img.height / 5))) else { return nil }
    let w = 24, h = 8
    var px = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
    var r = 0.0, g = 0.0, b = 0.0, sum = 0.0
    for i in stride(from: 0, to: px.count, by: 4) {
        let pr = Double(px[i]) / 255, pg = Double(px[i + 1]) / 255, pb = Double(px[i + 2]) / 255
        let mx = max(pr, pg, pb), sat = mx > 0 ? (mx - min(pr, pg, pb)) / mx : 0
        let wgt = sat * sat * mx + 0.02
        r += pr * wgt; g += pg * wgt; b += pb * wgt; sum += wgt
    }
    var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, a: CGFloat = 0
    NSColor(srgbRed: r / sum, green: g / sum, blue: b / sum, alpha: 1).getHue(&hue, saturation: &sat, brightness: &bri, alpha: &a)
    return Color(hue: hue, saturation: max(sat, 0.55), brightness: max(bri, 0.92))
}

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = Store()
    let model = NotchModel()
    var panel: NotchPanel!
    var timer: Timer?
    var wallKey = ""
    let size = CGSize(width: bodySize.width + 80, height: bodySize.height + 90)

    func applicationDidFinishLaunching(_ n: Notification) {
        panel = NotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        let host = NSHostingView(rootView: NotchView(store: store, model: model))
        host.sizingOptions = []
        panel.contentView = host
        place()
        panel.orderFrontRegardless()
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshGlow() } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.wallKey = ""; self?.refreshGlow() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
        if CommandLine.arguments.contains("--pin") { model.expanded = true; panel.ignoresMouseEvents = false; return }
        // ponytail: 80ms mouse polling instead of tracking areas; needs no permissions, negligible CPU
        timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.track() }
        }
    }

    func place() {
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens[0]
        let f = screen.frame
        if screen.safeAreaInsets.top > 0, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            model.notchW = f.width - l.width - r.width
            model.notchH = screen.safeAreaInsets.top
        } else {
            model.notchW = 180
            model.notchH = max(24, f.maxY - screen.visibleFrame.maxY)
        }
        panel.setFrame(NSRect(x: f.midX - size.width / 2, y: f.maxY - size.height, width: size.width, height: size.height), display: true)
        refreshGlow()
    }

    // ponytail: wallpaper polled every 15s (no public change notification); cached by URL + mtime
    func refreshGlow() {
        if CommandLine.arguments.contains("--demo") { model.glow = Color(hex: 0x8B6BFF); return }
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens[0]
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return }
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        let key = "\(url.path)|\(mtime.timeIntervalSince1970)"
        guard key != wallKey else { return }
        wallKey = key
        let c = wallpaperGlow(screen)
        if model.glow == nil { model.glow = c } else { withAnimation(.easeInOut(duration: 1.2)) { model.glow = c } }
    }

    func track() {
        let m = NSEvent.mouseLocation, pf = panel.frame, top = pf.maxY + 4
        let neck = NSRect(x: pf.midX - model.neckW / 2, y: pf.maxY - model.notchH - 2, width: model.neckW, height: model.notchH + 6)
        let body = NSRect(x: pf.midX - bodySize.width / 2 - 12, y: top - model.notchH - bodySize.height - 16,
                          width: bodySize.width + 24, height: bodySize.height + 14)
        let inside = neck.contains(m) || (model.expanded && body.contains(m))
        guard inside != model.expanded else { return }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) { model.expanded = inside }
        panel.ignoresMouseEvents = !inside
    }
}

@main
struct TokenWatchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    init() {
        guard CommandLine.arguments.contains("--dump") else { return }
        let t0 = Date(), u = LogScanner().scan()
        print("scan \(String(format: "%.1f", -t0.timeIntervalSinceNow))s  today \(money(u.today))  7d \(money(u.week))  30d \(money(u.month))")
        u.projects.prefix(5).forEach { print("  proj30 \($0.id) \(money($0.value))") }
        u.models.forEach { print("  model30 \($0.id) \(money($0.value))") }
        if let sc = NSScreen.screens.first, let c = wallpaperGlow(sc), let n = NSColor(c).usingColorSpace(.sRGB) {
            print(String(format: "glow #%02X%02X%02X", Int(n.redComponent * 255), Int(n.greenComponent * 255), Int(n.blueComponent * 255)))
        }
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            let p = await fetchClaude()
            print(p.name, p.note ?? "", p.updated.map(ago) ?? "")
            p.limits.forEach { print("  \($0.name) \(Int($0.effective))% reset \(clock($0.resetsAt)) proj \(Int($0.projected))% hit \($0.hitDate.map(clock) ?? "-")") }
            sem.signal()
        }
        sem.wait()
        exit(0)
    }

    var body: some Scene { MenuBarExtra("TokenWatch", isInserted: .constant(false)) { EmptyView() } }
}

// MARK: - Look

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
}

let neon = [Color(hex: 0x5EF2FF), Color(hex: 0x9B6BFF)]

func palette(_ p: Double) -> [Color] {
    p >= 90 ? [Color(hex: 0xFF3B5C), Color(hex: 0xFF8A3D)]
        : p >= 70 ? [Color(hex: 0xFFB13D), Color(hex: 0xFF5FA2)]
        : neon
}

func sev(_ l: Limit) -> Double { l.hitDate != nil ? max(l.effective, 75) : l.effective }

func jb(_ size: CGFloat, _ w: Font.Weight = .regular) -> Font { .custom("JetBrains Mono", size: size).weight(w) }

func caption(_ s: String) -> some View {
    Text(s).font(jb(9.5, .semibold)).tracking(1.8).foregroundStyle(.white.opacity(0.42))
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
            Circle().stroke(LinearGradient(colors: [.white.opacity(0.10), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom), lineWidth: width)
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
            Capsule().fill(.white.opacity(o))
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
                Capsule().fill(.white.opacity(major ? 0.32 : 0.10))
                    .frame(width: major ? 1.6 : 1, height: major ? 6 : 3)
                    .offset(y: -radius)
                    .rotationEffect(.degrees(Double(i) * 6))
            }
        }
    }
}

// MARK: - Notch views

struct NotchView: View {
    @ObservedObject var store: Store
    @ObservedObject var model: NotchModel

    var body: some View {
        let limits = store.providers.first?.limits ?? []
        let session = limits.first, weekly = limits.dropFirst().first
        let alarm = limits.map(sev).max() ?? 0
        let glow = model.glow ?? neon[0]
        let e = model.expanded
        let shape = IslandShape(neckW: model.neckW, neckH: e ? model.notchH : model.notchH - 11,
                                bodyW: e ? bodySize.width : model.neckW, bodyH: e ? bodySize.height : 11, radius: e ? 30 : 11)
        ZStack(alignment: .top) {
            TimelineView(.animation(paused: e || alarm < 70)) { t in
                let pulse = 0.5 + 0.5 * sin(t.date.timeIntervalSinceReferenceDate * 2.2)
                shape.fill(.black)
                    .overlay(shape.stroke(LinearGradient(colors: [.clear, glow.opacity(e ? 0.45 : 0.25)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                    .shadow(color: glow.opacity(e ? 0.45 : (alarm >= 70 ? 0.3 + 0.7 * pulse : 0.55)), radius: e ? 26 : 10)
            }

            HStack(spacing: 5) {
                if let s = session {
                    Ring(value: s.effective, width: 2.6, colors: palette(sev(s)), glow: 3).frame(width: 13, height: 13)
                    Text("\(Int(s.effective.rounded()))%")
                } else {
                    Spinner(size: 13, width: 2.2)
                }
                Spacer(minLength: model.notchW)
                if let w = weekly {
                    Text("\(Int(w.effective.rounded()))%")
                    Ring(value: w.effective, width: 2.6, colors: palette(sev(w)), glow: 3).frame(width: 13, height: 13)
                } else {
                    Spinner(size: 13, width: 2.2)
                }
            }
            .font(jb(11, .semibold))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 7)
            .frame(width: model.neckW, height: model.notchH)

            if e {
                ExpandedView(store: store)
                    .frame(width: bodySize.width, height: bodySize.height)
                    .padding(.top, model.notchH)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.92, anchor: .top)).animation(.easeOut(duration: 0.25).delay(0.08)),
                                            removal: .opacity.animation(.easeIn(duration: 0.1))))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct ExpandedView: View {
    @ObservedObject var store: Store
    @State private var shown = false

    var body: some View {
        let claude = store.providers.first
        let u = store.usage
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 0) {
                Text("TOKENWATCH").font(jb(10, .bold)).tracking(3)
                    .foregroundStyle(LinearGradient(colors: neon, startPoint: .leading, endPoint: .trailing))
                Spacer()
                Text(claude?.note ?? claude?.updated.map(ago) ?? "offline").font(jb(10))
                Button { Task { await store.refreshLimits(); await store.refreshUsage() } } label: {
                    TimelineView(.animation(paused: !store.scanning)) { t in
                        Image(systemName: "arrow.clockwise")
                            .rotationEffect(.degrees(store.scanning ? t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360 : 0))
                    }
                }
                .buttonStyle(.plain).padding(.leading, 12)
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }.buttonStyle(.plain).padding(.leading, 10)
            }
            .font(jb(11, .semibold))
            .foregroundStyle(.white.opacity(0.5))

            HStack(alignment: .top, spacing: 26) {
                gauge(claude)
                cost(u)
                projects(u)
            }

            HStack(spacing: 10) {
                caption("MODELS · 30D")
                Text(u.models.prefix(3).map { "\($0.id) \(money($0.value))" }.joined(separator: "  ·  "))
                    .foregroundStyle(.white.opacity(0.55))
                Spacer()
            }
            .font(jb(10.5))
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { withAnimation(.spring(response: 1.0, dampingFraction: 0.82).delay(0.1)) { shown = true } }
        .onDisappear { shown = false }
    }

    @ViewBuilder
    func gauge(_ c: Provider?) -> some View {
        let s = c?.limits.first, w = c?.limits.dropFirst().first
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                Ticks(radius: 80)
                if let w {
                    Ring(value: shown ? w.effective : 0, ghost: shown ? w.projected : 0, width: 12, colors: palette(sev(w)), glow: 9)
                        .frame(width: 136, height: 136)
                } else {
                    Spinner(size: 136, width: 8)
                }
                if let s {
                    Ring(value: shown ? s.effective : 0, ghost: shown ? s.projected : 0, width: 7, colors: palette(sev(s)), glow: 6)
                        .frame(width: 100, height: 100)
                }
                VStack(spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 1) {
                        Text(w.map { "\(Int($0.effective.rounded()))" } ?? "--").font(jb(30, .heavy)).foregroundStyle(.white)
                        Text("%").font(jb(13, .bold)).foregroundStyle(.white.opacity(0.5))
                    }
                    caption(w == nil ? "SYNCING" : "WEEK")
                }
            }
            .frame(width: 168, height: 168)
            VStack(alignment: .leading, spacing: 4) {
                if let s { legend("5H", s) }
                if let w { legend("WEEK", w) }
                if let w { forecast(w) }
            }
            .font(jb(10.5))
        }
        .frame(width: 172, alignment: .leading)
    }

    func legend(_ name: String, _ l: Limit) -> some View {
        HStack(spacing: 6) {
            Text("\(name) \(Int(l.effective.rounded()))%").bold().foregroundStyle(palette(sev(l))[0])
            Text(l.resetsAt < Date() ? "reset" : "resets \(l.windowMin > 300 ? clock(l.resetsAt) : "in " + dur(l.resetsAt))")
                .foregroundStyle(.white.opacity(0.45))
        }
    }

    func forecast(_ l: Limit) -> some View {
        let (text, col): (String, Color) = {
            if l.resetsAt < Date() || l.elapsedFrac < 0.1 { return ("pace: warming up", .white.opacity(0.4)) }
            if let hit = l.hitDate { return ("limit hit \(clock(hit))", palette(95)[0]) }
            return ("~\(Int(l.projected.rounded()))% by reset", .white.opacity(0.55))
        }()
        return Text(text).bold().foregroundStyle(col)
    }

    func cost(_ u: Usage) -> some View {
        let maxV = max(u.days.map(\.cost).max() ?? 1, 0.01)
        return VStack(alignment: .leading, spacing: 6) {
            caption("API VALUE · TODAY")
            if u.days.isEmpty {
                HStack(spacing: 10) {
                    Spinner(size: 22, width: 3)
                    caption("SCANNING LOGS")
                }
                .frame(height: 40)
            } else {
                Text(money(u.today))
                    .font(jb(30, .heavy)).monospacedDigit()
                    .foregroundStyle(LinearGradient(colors: neon, startPoint: .leading, endPoint: .trailing))
                    .shadow(color: neon[0].opacity(0.45), radius: 10)
            }
            HStack(spacing: 16) { mini("7D", u.week); mini("30D", u.month) }
            Chart(u.days) { d in
                AreaMark(x: .value("Day", d.id, unit: .day), y: .value("$", shown ? d.cost : 0))
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(LinearGradient(colors: [neon[0].opacity(0.35), .clear], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Day", d.id, unit: .day), y: .value("$", shown ? d.cost : 0))
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                    .foregroundStyle(LinearGradient(colors: neon, startPoint: .leading, endPoint: .trailing))
            }
            .chartXAxis(.hidden).chartYAxis(.hidden)
            .chartYScale(domain: 0...(maxV * 1.15))
            .shadow(color: neon[1].opacity(0.6), radius: 6)
            .frame(height: 58)
            caption("LAST 14 DAYS")
        }
        .frame(width: 168, alignment: .leading)
    }

    func mini(_ label: String, _ v: Double) -> some View {
        HStack(spacing: 5) {
            caption(label)
            Text(money(v)).font(jb(12, .semibold)).monospacedDigit().foregroundStyle(.white.opacity(0.85))
        }
    }

    func projects(_ u: Usage) -> some View {
        let top = Array(u.projects.prefix(5)), maxV = max(top.first?.value ?? 1, 0.0001)
        return VStack(alignment: .leading, spacing: 9) {
            caption("PROJECTS · 30D")
            if top.isEmpty {
                ForEach([120, 90, 110, 70, 100], id: \.self) { w in
                    VStack(alignment: .leading, spacing: 6) {
                        Skeleton(width: CGFloat(w))
                        Skeleton(width: CGFloat(w) * 1.3)
                    }
                    .frame(height: 30, alignment: .leading)
                }
            }
            ForEach(top) { r in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(r.id).lineLimit(1).foregroundStyle(.white.opacity(0.88))
                        Spacer()
                        Text(money(r.value)).monospacedDigit().foregroundStyle(.white.opacity(0.5))
                    }
                    .font(jb(11.5, .medium))
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.06))
                            Capsule().fill(LinearGradient(colors: neon, startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(3, g.size.width * (shown ? r.value / maxV : 0)))
                                .shadow(color: neon[1].opacity(0.7), radius: 4)
                        }
                    }
                    .frame(height: 4)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
