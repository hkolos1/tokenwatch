import Intents
import SwiftUI

// MARK: - Store

@MainActor
final class Store: ObservableObject {
    @Published var accounts: [Account] = []
    @Published var providers: [String: Provider] = [:] // by account id
    @Published var usages: [String: Usage] = [:]       // by account id, "all" combined
    @Published var scanning = true
    @Published var live: Live?
    @Published var fx: FX? = UserDefaults.standard.data(forKey: "fx").flatMap { try? JSONDecoder().decode(FX.self, from: $0) }
    private let scanner = LogScanner()

    var currency: String { UserDefaults.standard.string(forKey: "currency") ?? "USD" }

    /// Falls back to USD until rates for the chosen currency have arrived.
    func applyCurrency() {
        let c = currency
        if c != "USD", let r = fx?.perEUR, let to = r[c], let usd = r["USD"] { fxCode = c; fxMul = to / usd } else { fxCode = "USD"; fxMul = 1 }
        objectWillChange.send()
    }

    /// Writes the CSV to Downloads and shows it in Finder.
    func exportCSV() async {
        let text = await scanner.csv(accounts, code: fxCode, mul: fxMul)
        guard let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let url = dir.appendingPathComponent("TokenWatch-\(f.string(from: Date())).csv")
        guard (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Notes from the last fetch keep their old language until the next one; views redraw now.
    func languageChanged() { objectWillChange.send() }

    func setCurrency(_ c: String) {
        UserDefaults.standard.set(c, forKey: "currency")
        applyCurrency()
        if c != "USD" { Task { await refreshFX() } }
    }

    func refreshFX() async {
        guard currency != "USD", let f = await fetchFX() else { return }
        fx = f
        UserDefaults.standard.set(try? JSONEncoder().encode(f), forKey: "fx")
        applyCurrency()
    }

    func limits(_ id: String?) -> [Limit] { id.flatMap { providers[$0]?.limits } ?? [] }
    func risk(_ id: String) -> Double { limits(id).map(sev).max() ?? 0 }
    /// Account the collapsed wings show: highest risk wins, first account on ties.
    var worst: Account? { accounts.max { risk($0.id) < risk($1.id) || (risk($0.id) == risk($1.id) && $0.id > $1.id) } }

    init() {
        applyCurrency()
        // ECB publishes once a day around 16:00 CET; 6 h keeps it current without polling
        Task { while true { await refreshFX(); try? await Task.sleep(for: .seconds(6 * 3600)) } }
        if CommandLine.arguments.contains("--demo") { loadDemo(); return }
        accounts = discoverAccounts()
        history = History.load()
        Task { while true { await refreshLimits(); try? await Task.sleep(for: .seconds(15)) } } // per-account schedule decides
        // backfill the daily history from every log once, then keep it fresh with each usage pass;
        // incremental reads make frequent passes cheap (~200 files: a few ms when nothing changed)
        Task {
            await backfill()
            while true { await refreshUsage(); try? await Task.sleep(for: .seconds(60 * slow)) }
        }
        Task { while true { await refreshLive(); try? await Task.sleep(for: .seconds(3 * slow)) } }
    }

    /// Fake but plausible data for screenshots (`--demo`).
    func loadDemo() {
        let now = Date()
        accounts = [Account(id: "demo-main", name: "main", plan: "max", dir: nil),
                    Account(id: "demo-work", name: "work", plan: "team", dir: nil)]
        providers["demo-main"] = Provider(name: "Claude", short: "C", limits: [
            Limit(name: "Session (5h)", used: 42, resetsAt: now.addingTimeInterval(130 * 60), windowMin: 300),
            Limit(name: "Weekly", used: 78, resetsAt: now.addingTimeInterval(2.2 * 86400), windowMin: 10080),
        ], updated: now)
        providers["demo-work"] = Provider(name: "Claude", short: "C", limits: [
            Limit(name: "Session (5h)", used: 12, resetsAt: now.addingTimeInterval(200 * 60), windowMin: 300),
            Limit(name: "Weekly", used: 31, resetsAt: now.addingTimeInterval(4.5 * 86400), windowMin: 10080),
        ], updated: now)
        let cal = Calendar.current, today = cal.startOfDay(for: now)
        let wave: [Double] = [18, 26, 9, 31, 42, 22, 12, 35, 48, 27, 15, 38, 33, 24.8]
        var u = Usage()
        u.today = 24.80; u.week = 212.40; u.month = 768.90
        u.days = wave.enumerated().map { i, v in Day(id: cal.date(byAdding: .day, value: i - 13, to: today)!, cost: v) }
        u.projects = [("api-gateway", 182.40), ("mobile-app", 141.75), ("design-system", 96.30), ("data-pipeline", 74.10), ("docs-site", 38.65)]
            .map { Row(id: $0.0, value: $0.1) }
        u.models = [("opus-5-5", 702.10), ("sonnet-5-5", 51.20), ("haiku-5-5", 0.42)].map { Row(id: $0.0, value: $0.1) }
        u.weekProjects = u.projects.map { Row(id: $0.id, value: $0.value * 0.28) }
        u.weekModels = u.models
        u.weekTokens = 412e6
        let shape: [Double] = [0, 0, 0, 0, 0, 0, 0, 0.1, 0.4, 1.4, 2.6, 3.1, 1.2, 0.9, 2.8, 3.4, 2.9, 2.2, 1.1, 0.4, 0.9, 1.3, 0.6, 0.1]
        let hourNow = cal.component(.hour, from: now)
        u.hours = hourNow < 12 ? shape : shape.enumerated().map { $0.offset <= hourNow ? $0.element : 0 } // a full day before noon, for screenshots
        u.heat = (0..<7).map { d in shape.map { $0 * (d < 5 ? 1 : 0.25) * (0.8 + 0.1 * Double(d % 3)) } }
        u.lastDay = cal.date(byAdding: .day, value: -1, to: today)
        u.lastDayCost = 12.40
        u.lastDaySessions = 3
        u.lastDayProjects = [("api-gateway", 7.10), ("mobile-app", 3.90), ("docs-site", 1.40)].map { Row(id: $0.0, value: $0.1) }
        usages = ["demo-main": u, "all": u]
        // a plausible year so the Wrapped card and streak have something to show
        var h: [String: DayStat] = [:]
        for back in 0..<330 {
            let date = cal.date(byAdding: .day, value: -back, to: today)!, wd = cal.component(.weekday, from: date)
            if (wd == 1 || wd == 7) && back % 3 != 0 || back % 17 == 5 { continue }
            var s = DayStat(day: dayKey.string(from: date))
            let f = 0.6 + 0.4 * sin(Double(back) / 23) + Double(back % 7) / 10
            s.cost = 18 * f + (back == 40 ? 120 : 0)
            s.tokens = s.cost * 2.4e6
            s.sessions = 2 + back % 4
            s.projects = ["api-gateway": s.cost * 0.42, "mobile-app": s.cost * 0.31, "design-system": s.cost * 0.18, "docs-site": s.cost * 0.09]
            s.models = ["opus-5-5": s.cost * 0.9, "sonnet-5-5": s.cost * 0.1]
            s.hours = shape.map { $0 * s.cost / 22 }
            h[s.day] = s
        }
        history = h
        historyReady = true
        demoUnlocked = ["streak7", "night", "early", "marathon", "weekend", "bigday", "tsunami", "centurion"]
        u.today = 6.10; u.week = 48.90; u.month = 171.30
        u.projects = [("billing-core", 98.20), ("merchant-portal", 73.10)].map { Row(id: $0.0, value: $0.1) }
        usages["demo-work"] = u
        live = Live(session: "demo", project: "api-gateway", cost: 3.42, started: now.addingTimeInterval(-38 * 60), active: true,
                    done: false, turnStart: now.addingTimeInterval(-3 * 60), turnCost: 0.84, last: now)
        scanning = false
    }

    /// Rediscovers accounts each cycle, so a new `/login` shows up within a minute.
    private var nextFetch: [String: Date] = [:]
    private var backoff: [String: TimeInterval] = [:]

    /// Rediscovers accounts each pass, so a new `/login` shows up within a minute. Each account keeps its own
    /// pace: every 30 s near a limit (≥ 80%), 60 s otherwise, and on HTTP 429 it waits for Retry-After or
    /// backs off 2 → 4 → 8 → 15 min. `force` (the refresh button) ignores the schedule but not a 429 wait.
    func refreshLimits(force: Bool = false) async {
        accounts = await Task.detached { discoverAccounts() }.value
        var first = true
        for a in accounts {
            let now = Date()
            if let next = nextFetch[a.id], now < next, !force || backoff[a.id] != nil { continue }
            if !first { try? await Task.sleep(for: .seconds(1)) }
            first = false
            var p = await fetchClaude(a)
            if let wait = p.retryAfter {
                let b = min(max(wait, (backoff[a.id] ?? 60) * 2), 900)
                backoff[a.id] = b
                nextFetch[a.id] = Date().addingTimeInterval(b)
                p.note = L("Rate limited, retrying in %@", dur(Date().addingTimeInterval(b)))
            } else {
                backoff[a.id] = nil
                nextFetch[a.id] = Date().addingTimeInterval((risk(a.id) >= 80 || p.limits.map(sev).max() ?? 0 >= 80 ? 30 : 60) * slow)
            }
            if p.limits.isEmpty, let old = providers[a.id], !old.limits.isEmpty {
                p.limits = old.limits
                p.updated = old.updated
            }
            providers[a.id] = p
            Alerts.check(a, p, multi: accounts.count > 1)
        }
    }

    func refreshUsage() async {
        scanning = true
        usages = await scanner.scan(accounts)
        scanning = false
        guard historyReady else { return }
        // whole days only, so a half-read first day never replaces a complete stored one
        let since = Calendar.current.date(byAdding: .day, value: -29, to: Calendar.current.startOfDay(for: Date()))!
        merge(await scanner.dayStats(accounts, since: since))
        checkAchievements()
    }

    // MARK: history, streaks, achievements

    @Published var history: [String: DayStat] = [:]
    @Published var historyReady = false
    var demoUnlocked: Set<String>? // --demo shows a fixed set instead of the real one
    var streak: (current: Int, longest: Int) { streaks(history) }

    func backfill() async {
        merge(await scanner.dayStats(accounts, since: nil))
        historyReady = true
        checkAchievements()
    }

    /// Keeps the fuller version of each day: logs Claude Code already deleted can't shrink stored history.
    func merge(_ stats: [DayStat]) {
        var h = history
        for s in stats where s.cost >= (h[s.day]?.cost ?? 0) { h[s.day] = s }
        history = h
        History.save(h)
    }

    /// Newly earned achievements get a gold strip, one after another. The first check after install
    /// records what was already earned without announcing it.
    func checkAchievements() {
        let st = streak, days = Array(history.values), d = UserDefaults.standard
        let now = Set(achievements.filter { $0.test(days, st) }.map(\.id))
        let seen = Set(d.stringArray(forKey: "achievements") ?? [])
        d.set(now.union(seen).sorted(), forKey: "achievements")
        guard d.bool(forKey: "achievementsSeeded") else { d.set(true, forKey: "achievementsSeeded"); return }
        for (i, a) in achievements.filter({ now.contains($0.id) && !seen.contains($0.id) }).enumerated() {
            Task {
                try? await Task.sleep(for: .seconds(Double(i) * 4.5))
                show(Peek(icon: a.icon, text: L("Achievement unlocked · %@", L(a.title)), tint: gold), seconds: 4)
            }
        }
    }

    @Published var peek: Peek?
    @Published var resetFx: [String: ResetFx] = [:] // account id + limit name
    @Published var attention: (project: String, since: Date)?
    private var lastEffective: [String: Double] = [:]

    /// A Focus (or Do Not Disturb) is on and the user wants TokenWatch quiet then. Needs Focus status
    /// permission; without it this is always false. Notification banners are muted by macOS itself.
    var quiet: Bool {
        guard UserDefaults.standard.object(forKey: "respectFocus") as? Bool ?? true,
              INFocusStatusCenter.default.authorizationStatus == .authorized else { return false }
        return INFocusStatusCenter.default.focusStatus.isFocused == true
    }

    func show(_ p: Peek, seconds: Double = 3.5) {
        guard !quiet else { return }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) { peek = p }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if peek?.id == p.id { withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) { peek = nil } }
        }
    }

    /// From the Claude Code Notification hook: permission prompt or a reply waiting for you.
    func needsYou(_ project: String) {
        attention = (project, Date())
        if !quiet { tap(times: 3) }
        show(Peek(icon: "hand.raised.fill", text: L("Claude needs you · %@", project), tint: palette(70)), seconds: 5)
    }

    /// Low Power Mode stretches every poll 3×; read on each pass, so toggling it applies right away.
    var slow: Double { ProcessInfo.processInfo.isLowPowerModeEnabled ? 3 : 1 }
    private var warnedIdle: String?

    func refreshLive() async {
        let l = await scanner.live(accounts)
        // one heads-up per idle stretch when coming back would re-cache a big context
        if let l, l.expired, l.recache >= 0.5, warnedIdle != l.session {
            warnedIdle = l.session
            show(Peek(icon: "hourglass", text: L("Cache expired · %@ · next reply ≈ %@", l.project, money(l.recache)), tint: palette(70)), seconds: 5)
        }
        if l?.active == true { warnedIdle = nil }
        // turn just finished in the same session; skip quick back-and-forth under 20 s
        if let l, let old = live, l.session == old.session, l.done, !old.done, l.last.timeIntervalSince(l.turnStart) >= 20 {
            show(Peek(icon: "checkmark.circle.fill", text: L("Done · %@ · %@ · %@", l.project, money(l.turnCost), dur(Date().addingTimeInterval(l.last.timeIntervalSince(l.turnStart)))), tint: neon))
        }
        if let a = attention, let l, l.last > a.since.addingTimeInterval(2) || -a.since.timeIntervalSinceNow > 600 { attention = nil } // work resumed or stale
        if l != live { withAnimation(.easeInOut(duration: 0.4)) { live = l } }
        checkResets()
    }

    /// A limit that drops to ~0 (window rolled over) gets a short cyan "fresh" strip.
    func checkResets() {
        for a in accounts {
            for l in limits(a.id) where l.name == "Session (5h)" || l.name == "Weekly" {
                let k = a.id + l.name, eff = l.effective
                if let prev = lastEffective[k], prev >= 5, eff <= max(0, prev - 20) {
                    let name = L(l.windowMin > 300 ? "Weekly limit" : "Session limit"), fx = ResetFx(prev: prev, now: eff)
                    resetFx[k] = fx
                    show(Peek(icon: "arrow.counterclockwise.circle.fill", text: L("%@ reset · fresh %d%%", name, Int(eff.rounded())) + (accounts.count > 1 ? " · \(a.name)" : ""), tint: neon, ring: fx), seconds: 4)
                    Task { try? await Task.sleep(for: .seconds(ResetFx.length + 0.3)); if resetFx[k] == fx { resetFx[k] = nil } }
                }
                lastEffective[k] = eff
            }
        }
    }
}
