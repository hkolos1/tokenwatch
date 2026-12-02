import SwiftUI

// MARK: - Daily history

/// One day of Claude Code use across all accounts. Kept in Application Support so a whole year survives
/// Claude Code's own log cleanup (it deletes transcripts after 30 days by default).
struct DayStat: Codable {
    var day: String // yyyy-MM-dd, local time
    var cost = 0.0
    var tokens = 0.0
    var sessions = 0
    var projects: [String: Double] = [:]
    var models: [String: Double] = [:]
    var hours = [Double](repeating: 0, count: 24)
}

let dayKey: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f
}()

enum History {
    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TokenWatch/history.json")
    }

    static func load() -> [String: DayStat] {
        guard let d = try? Data(contentsOf: url), let a = try? JSONDecoder().decode([DayStat].self, from: d) else { return [:] }
        return Dictionary(a.map { ($0.day, $0) }) { _, new in new }
    }

    static func save(_ h: [String: DayStat]) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(h.values.sorted { $0.day < $1.day }) { try? d.write(to: url, options: .atomic) }
    }
}

extension LogScanner {
    /// Per-day stats from the logs. `since` (a day start) limits it to whole recent days through the cache;
    /// nil reads every log once, uncached, for the first backfill.
    func dayStats(_ accounts: [Account], since: Date?) -> [DayStat] {
        var all: [String: Entry] = [:]
        for a in accounts {
            for f in a.dir.map({ jsonlFiles($0.appendingPathComponent("projects")) }) ?? [] {
                if let since {
                    if f.mtime > since { all.merge(entries(f)) { _, new in new } }
                } else if let d = try? Data(contentsOf: f.url) {
                    all.merge(parseClaude(d)) { _, new in new }
                }
            }
        }
        let cal = Calendar.current
        var out: [String: DayStat] = [:], sessions: [String: Set<String>] = [:]
        for e in all.values where since.map({ e.ts >= $0 }) ?? true {
            let k = dayKey.string(from: e.ts)
            var d = out[k] ?? DayStat(day: k)
            d.cost += e.cost
            d.tokens += e.tokens
            d.projects[e.project, default: 0] += e.cost
            d.models[e.model.replacingOccurrences(of: "claude-", with: ""), default: 0] += e.cost
            d.hours[cal.component(.hour, from: e.ts)] += e.cost
            if let s = e.session { sessions[k, default: []].insert(s) }
            out[k] = d
        }
        for (k, s) in sessions { out[k]?.sessions = s.count }
        return Array(out.values)
    }
}

// MARK: - Streaks and achievements

/// Current streak counts back from today, or from yesterday when today has no activity yet.
func streaks(_ h: [String: DayStat], today: Date = Date()) -> (current: Int, longest: Int) {
    let cal = Calendar.current
    let active = Set(h.values.filter { $0.cost > 0 }.map(\.day))
    var longest = 0, run = 0
    var prev: Date?
    for d in active.compactMap({ dayKey.date(from: $0) }).sorted() {
        run = prev.map { cal.dateComponents([.day], from: $0, to: d).day == 1 } == true ? run + 1 : 1
        longest = max(longest, run)
        prev = d
    }
    var current = 0
    var d = cal.startOfDay(for: today)
    if !active.contains(dayKey.string(from: d)) { d = cal.date(byAdding: .day, value: -1, to: d)! }
    while active.contains(dayKey.string(from: d)) {
        current += 1
        d = cal.date(byAdding: .day, value: -1, to: d)!
    }
    return (current, longest)
}

struct Achievement: Identifiable {
    let id: String
    let icon: String
    let title: String
    let detail: String
    let test: ([DayStat], (current: Int, longest: Int)) -> Bool
}

let achievements: [Achievement] = [
    Achievement(id: "streak7", icon: "flame.fill", title: "On a roll", detail: "7 days in a row") { $1.longest >= 7 },
    Achievement(id: "streak30", icon: "bolt.fill", title: "Unstoppable", detail: "30 days in a row") { $1.longest >= 30 },
    Achievement(id: "night", icon: "moon.stars.fill", title: "Night owl", detail: "Worked between midnight and 4") { d, _ in
        d.contains { $0.hours[0..<4].contains { $0 > 0 } }
    },
    Achievement(id: "early", icon: "sunrise.fill", title: "Early bird", detail: "Worked between 4 and 7") { d, _ in
        d.contains { $0.hours[4..<7].contains { $0 > 0 } }
    },
    Achievement(id: "marathon", icon: "figure.run", title: "Marathon", detail: "10 active hours in one day") { d, _ in
        d.contains { $0.hours.filter { $0 > 0 }.count >= 10 }
    },
    Achievement(id: "weekend", icon: "calendar", title: "Weekend warrior", detail: "Saturday and Sunday of one weekend") { d, _ in
        let days = Set(d.filter { $0.cost > 0 }.map(\.day)), cal = Calendar.current
        return days.contains { k in
            guard let date = dayKey.date(from: k), cal.component(.weekday, from: date) == 7 else { return false }
            return days.contains(dayKey.string(from: cal.date(byAdding: .day, value: 1, to: date)!))
        }
    },
    Achievement(id: "mixer", icon: "square.stack.3d.up.fill", title: "Model mixer", detail: "3 models in one day") { d, _ in
        d.contains { $0.models.count >= 3 }
    },
    Achievement(id: "bigday", icon: "dollarsign.circle.fill", title: "Big day", detail: "$100 API value in one day") { d, _ in
        d.contains { $0.cost >= 100 }
    },
    Achievement(id: "tsunami", icon: "water.waves", title: "Token tsunami", detail: "100M tokens in one day") { d, _ in
        d.contains { $0.tokens >= 100e6 }
    },
    Achievement(id: "centurion", icon: "rosette", title: "Centurion", detail: "100 active days") { d, _ in
        d.filter { $0.cost > 0 }.count >= 100
    },
]

let gold = [Color(hex: 0xFFD66B), Color(hex: 0xFF9F43)]

/// Wrapped season: December and the first week of January (then it covers the year just ended).
func wrappedYear(_ now: Date = Date()) -> Int? {
    let c = Calendar.current.dateComponents([.year, .month, .day], from: now)
    if c.month == 12 { return c.year }
    if c.month == 1, (c.day ?? 99) <= 7, let y = c.year { return y - 1 }
    return nil
}

// MARK: - Wrapped card

/// Shareable 1080×1350 year card, always dark. Rendered at 2x into ~/Downloads.
struct WrappedCard: View {
    let year: Int
    let days: [DayStat] // this year only
    let longest: Int
    let unlocked: Set<String>

    let grad = LinearGradient(colors: [Color(hex: 0x5EF2FF), Color(hex: 0x9B6BFF)], startPoint: .leading, endPoint: .trailing)

    func cap(_ s: String) -> some View { Text(s).font(jb(14, .semibold)).tracking(3).foregroundStyle(.white.opacity(0.45)).lineLimit(1).minimumScaleFactor(0.6) }

    func tile(_ k: String, _ v: String, _ sub: String = "") -> some View {
        VStack(alignment: .leading, spacing: 8) {
            cap(k)
            Text(v).font(jb(30, .heavy)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.5)
            Text(sub.isEmpty ? " " : sub).font(jb(13)).foregroundStyle(.white.opacity(0.5)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 22).fill(.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.08), lineWidth: 1))
    }

    var body: some View {
        let cal = Calendar.current
        let total = days.reduce(0) { $0 + $1.cost }, tokens = days.reduce(0) { $0 + $1.tokens }
        let active = days.filter { $0.cost > 0 }
        let busiest = days.max { $0.cost < $1.cost }
        var months = [Double](repeating: 0, count: 12)
        let _ = days.forEach { d in if let m = dayKey.date(from: d.day).map({ cal.component(.month, from: $0) }) { months[m - 1] += d.cost } }
        let maxM = max(months.max() ?? 1, 0.01)
        let hours = (0..<24).map { h in days.reduce(0) { $0 + $1.hours[h] } }
        let peak = hours.indices.max { hours[$0] < hours[$1] } ?? 0
        var proj: [String: Double] = [:], mod: [String: Double] = [:]
        let _ = days.forEach { d in d.projects.forEach { proj[$0.key, default: 0] += $0.value }; d.models.forEach { mod[$0.key, default: 0] += $0.value } }
        let top = proj.sorted { $0.value > $1.value }.prefix(3), maxP = max(top.first?.value ?? 1, 0.0001)
        var symbols = Calendar(identifier: .gregorian)
        let _ = symbols.locale = uiLocale
        let df = DateFormatter()
        let _ = (df.locale = uiLocale, df.dateFormat = "d MMM")

        VStack(alignment: .leading, spacing: 30) {
            HStack(alignment: .firstTextBaseline) {
                Text("TOKENWATCH").font(jb(22, .heavy)).tracking(7).foregroundStyle(grad)
                Spacer()
                cap(L("LOCAL · PRIVATE"))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(L("WRAPPED")).font(jb(30, .heavy)).tracking(10).foregroundStyle(.white.opacity(0.85))
                Text(String(year)).font(jb(124, .heavy)).foregroundStyle(grad).shadow(color: Color(hex: 0x9B6BFF).opacity(0.5), radius: 30)
            }
            HStack(alignment: .bottom, spacing: 40) {
                VStack(alignment: .leading, spacing: 6) {
                    cap(L("API VALUE"))
                    Text(money(total)).font(jb(64, .heavy)).foregroundStyle(.white)
                    Text(L("%@ tokens", toks(tokens))).font(jb(18, .semibold)).foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
                HStack(alignment: .bottom, spacing: 9) {
                    ForEach(0..<12, id: \.self) { m in
                        VStack(spacing: 8) {
                            Capsule().fill(LinearGradient(colors: [Color(hex: 0x9B6BFF), Color(hex: 0x5EF2FF)], startPoint: .bottom, endPoint: .top))
                                .frame(width: 20, height: max(6, 130 * months[m] / maxM))
                                .opacity(months[m] > 0 ? 1 : 0.25)
                            Text(symbols.veryShortMonthSymbols[m]).font(jb(12, .semibold)).foregroundStyle(.white.opacity(0.45))
                        }
                    }
                }
            }
            HStack(spacing: 14) { // one row of four keeps the card inside 1350 px
                tile(L("ACTIVE DAYS"), "\(active.count)")
                tile(L("LONGEST STREAK"), L(longest == 1 ? "%d day" : "%d days", longest))
                tile(L("BUSIEST DAY"), busiest.flatMap { dayKey.date(from: $0.day) }.map { df.string(from: $0) } ?? "-", busiest.map { money($0.cost) } ?? "")
                tile(L("PEAK HOUR"), String(format: "%02d:00", peak), mod.max { $0.value < $1.value }.map { L("top model %@", $0.key) } ?? "")
            }
            VStack(alignment: .leading, spacing: 14) {
                cap(L("TOP PROJECTS"))
                ForEach(Array(top), id: \.key) { p in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(p.key).lineLimit(1).foregroundStyle(.white.opacity(0.9))
                            Spacer()
                            Text(money(p.value)).foregroundStyle(.white.opacity(0.55))
                        }
                        .font(jb(20, .semibold))
                        Capsule().fill(grad).frame(width: max(8, 952 * p.value / maxP), height: 5)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 14) {
                cap(L("ACHIEVEMENTS · %d/%d", unlocked.count, achievements.count))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 14) {
                    ForEach(achievements) { a in
                        let on = unlocked.contains(a.id)
                        VStack(spacing: 7) {
                            ZStack {
                                Circle().fill(on ? AnyShapeStyle(LinearGradient(colors: gold, startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(.white.opacity(0.06)))
                                    .frame(width: 54, height: 54)
                                    .shadow(color: on ? gold[1].opacity(0.6) : .clear, radius: 10)
                                Image(systemName: on ? a.icon : "lock.fill").font(.system(size: on ? 22 : 16, weight: .bold))
                                    .foregroundStyle(on ? Color.black.opacity(0.75) : .white.opacity(0.25))
                            }
                            Text(L(a.title)).font(jb(12, .semibold)).foregroundStyle(.white.opacity(on ? 0.85 : 0.35)).lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            HStack {
                Text(L("Claude Code limits and spend, from the notch")).font(jb(14)).foregroundStyle(.white.opacity(0.35))
                Spacer()
                Image(systemName: "sparkles").foregroundStyle(grad)
            }
        }
        .padding(64)
        .frame(width: 1080, height: 1350, alignment: .topLeading)
        .background(
            ZStack {
                Color.black
                RadialGradient(colors: [Color(hex: 0x9B6BFF).opacity(0.35), .clear], center: .topTrailing, startRadius: 0, endRadius: 900)
                RadialGradient(colors: [Color(hex: 0x5EF2FF).opacity(0.18), .clear], center: .bottomLeading, startRadius: 0, endRadius: 800)
            }
        )
        .environment(\.colorScheme, .dark)
    }
}

@MainActor
func exportWrapped(_ store: Store, year: Int) {
    let days = store.history.values.filter { $0.day.hasPrefix("\(year)-") }
    let unlocked = Set(UserDefaults.standard.stringArray(forKey: "achievements") ?? [])
    let r = ImageRenderer(content: WrappedCard(year: year, days: Array(days), longest: streaks(store.history).longest, unlocked: store.demoUnlocked ?? unlocked))
    r.scale = 2
    guard let cg = r.cgImage, let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]),
          let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
    let url = dir.appendingPathComponent("TokenWatch-Wrapped-\(year).png")
    guard (try? png.write(to: url)) != nil else { return }
    NSWorkspace.shared.activateFileViewerSelecting([url])
}
