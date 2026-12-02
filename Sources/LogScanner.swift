import Foundation

// MARK: - Local log scanner

actor LogScanner {
    private var cache: [String: (off: UInt64, entries: [String: Entry])] = [:]
    private let needle = Data("\"usage\"".utf8)

    /// Reads only the bytes appended since the last call; a file that shrank is re-read from the start.
    func entries(_ f: JFile) -> [String: Entry] {
        var c = cache[f.url.path] ?? (0, [:])
        if f.size < c.off { c = (0, [:]) }
        if f.size > c.off, let h = try? FileHandle(forReadingFrom: f.url) {
            defer { try? h.close() }
            try? h.seek(toOffset: c.off)
            let data = (try? h.readToEnd()) ?? Data()
            if let nl = data.lastIndex(of: UInt8(ascii: "\n")) { // half-written last line waits for the next pass
                c.entries.merge(parseClaude(data[data.startIndex..<nl])) { _, new in new }
                c.off += UInt64(nl - data.startIndex + 1)
            }
        }
        cache[f.url.path] = c
        return c.entries
    }

    func parseClaude(_ data: Data) -> [String: Entry] {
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
                             tokens: inp + out_ + read + w5 + w1, stop: msg["stop_reason"] as? String,
                             session: j["sessionId"] as? String, context: inp + read + w5 + w1, cache1h: w1 > 0)
        }
        return out
    }

    /// Usage per account id, plus "all" for every account combined.
    func scan(_ accounts: [Account]) -> [String: Usage] {
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        var out: [String: Usage] = [:], all: [String: Entry] = [:], seen = Set<String>()
        for a in accounts {
            var mine: [String: Entry] = [:]
            for f in a.dir.map({ jsonlFiles($0.appendingPathComponent("projects")) }) ?? [] where f.mtime > cutoff {
                seen.insert(f.url.path)
                mine.merge(entries(f)) { _, new in new }
            }
            out[a.id] = aggregate(mine)
            all.merge(mine) { _, new in new }
        }
        cache = cache.filter { seen.contains($0.key) }
        out["all"] = aggregate(all)
        return out
    }

    /// Latest session across accounts if it was written in the last 2 min. Subagent logs live in
    /// `<session>/subagents/*.jsonl` next to `<session>.jsonl`, so both are summed under one key.
    func live(_ accounts: [Account]) -> Live? {
        func key(_ u: URL) -> String {
            let p = u.path
            if let r = p.range(of: "/subagents/") { return String(p[..<r.lowerBound]) }
            return String(p.dropLast(6)) // ".jsonl"
        }
        let files = accounts.compactMap(\.dir).flatMap { jsonlFiles($0.appendingPathComponent("projects")) }
        guard let newest = files.max(by: { $0.mtime < $1.mtime }), -newest.mtime.timeIntervalSinceNow < 3 * 3600 else { return nil }
        let k = key(newest.url)
        let mine = files.filter { key($0.url) == k }
        let e = mine.flatMap { entries($0).values }
        guard let start = e.map(\.ts).min() else { return nil }
        let first = e.filter { !$0.project.isEmpty }.min { $0.ts < $1.ts }
        // turn boundaries come from the main thread only; subagents end their own turns mid-task
        let thread = mine.filter { !$0.url.path.contains("/subagents/") }.flatMap { entries($0).values }.sorted { $0.ts < $1.ts }
        let done = thread.last?.stop == "end_turn"
        let prevEnd = thread.dropLast().last { $0.stop == "end_turn" }?.ts ?? .distantPast
        let turnStart = thread.first { $0.ts > prevEnd }?.ts ?? start
        // after the cache expires, the next reply writes the whole prompt again at the write price
        let lastReq = thread.last, ttl: TimeInterval = lastReq?.cache1h == true ? 3600 : 300
        let price = lastReq.flatMap { r in prices.first { r.model.contains($0.0) } }
        let rate = (price?.1 ?? 0) * (lastReq?.cache1h == true ? 2 : 1.25)
        return Live(session: k, project: first?.project ?? "?", cost: e.reduce(0) { $0 + $1.cost }, started: start,
                    active: -newest.mtime.timeIntervalSinceNow < 20, done: done, turnStart: turnStart,
                    turnCost: e.filter { $0.ts >= turnStart }.reduce(0) { $0 + $1.cost }, last: newest.mtime,
                    expired: -newest.mtime.timeIntervalSinceNow > ttl, recache: (lastReq?.context ?? 0) * rate / 1e6)
    }

    /// Last 30 days as CSV, one row per day × account × project × model. Costs in USD, plus the display
    /// currency at today's rate when it is not USD.
    func csv(_ accounts: [Account], code: String, mul: Double) -> String {
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        var rows: [[String]: (requests: Int, tokens: Double, cost: Double)] = [:]
        for a in accounts {
            var mine: [String: Entry] = [:] // dedupe like scan(): a resumed session repeats messages across files
            for file in a.dir.map({ jsonlFiles($0.appendingPathComponent("projects")) }) ?? [] where file.mtime > cutoff {
                mine.merge(entries(file)) { _, new in new }
            }
            for e in mine.values where e.ts > cutoff {
                let k = [f.string(from: e.ts), a.name, e.project, e.model]
                var r = rows[k] ?? (0, 0, 0)
                r.requests += 1; r.tokens += e.tokens; r.cost += e.cost
                rows[k] = r
            }
        }
        // quote commas/quotes/newlines; defuse spreadsheet formulas (=, +, -, @) in names
        func cell(_ s: String) -> String {
            let t = s.first.map { "=+-@".contains($0) } == true ? "'" + s : s
            return t.contains(where: { ",\"\n".contains($0) }) ? "\"" + t.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : t
        }
        let local = code == "USD" ? "" : ",cost_\(code.lowercased())"
        var out = "date,account,project,model,requests,tokens,cost_usd\(local)\n"
        for (k, r) in rows.sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }) {
            out += (k.map(cell) + ["\(r.requests)", String(format: "%.0f", r.tokens), String(format: "%.4f", r.cost)]
                    + (local.isEmpty ? [] : [String(format: "%.4f", r.cost * mul)])).joined(separator: ",") + "\n"
        }
        return out
    }

    func aggregate(_ all: [String: Entry]) -> Usage {
        let now = Date(), cutoff = now.addingTimeInterval(-30 * 86400), week = now.addingTimeInterval(-7 * 86400)
        let cal = Calendar.current, today = cal.startOfDay(for: now)
        var u = Usage()
        var proj: [String: Double] = [:], mod: [String: Double] = [:], byDay: [Date: Double] = [:]
        var wproj: [String: Double] = [:], wmod: [String: Double] = [:]
        for e in all.values where e.ts > cutoff {
            u.month += e.cost
            byDay[cal.startOfDay(for: e.ts), default: 0] += e.cost
            proj[e.project, default: 0] += e.cost
            mod[e.model, default: 0] += e.cost
            if e.ts > week { u.week += e.cost; u.weekTokens += e.tokens; wproj[e.project, default: 0] += e.cost; wmod[e.model, default: 0] += e.cost }
            if e.ts > today { u.today += e.cost; u.hours[cal.component(.hour, from: e.ts)] += e.cost }
            u.heat[(cal.component(.weekday, from: e.ts) + 5) % 7][cal.component(.hour, from: e.ts)] += e.cost
        }
        u.days = (0..<14).reversed().map { i in
            let d = cal.date(byAdding: .day, value: -i, to: today)!
            return Day(id: d, cost: byDay[d] ?? 0)
        }
        u.projects = proj.map { Row(id: $0.key, value: $0.value) }.sorted { $0.value > $1.value }
        u.models = mod.map { Row(id: $0.key.replacingOccurrences(of: "claude-", with: ""), value: $0.value) }.sorted { $0.value > $1.value }
        u.weekProjects = wproj.map { Row(id: $0.key, value: $0.value) }.sorted { $0.value > $1.value }
        u.weekModels = wmod.map { Row(id: $0.key.replacingOccurrences(of: "claude-", with: ""), value: $0.value) }.sorted { $0.value > $1.value }
        // standup: the last working day, so Monday reports Friday
        if let day = byDay.filter({ $0.key < today && $0.value > 0 }).keys.max() {
            let next = cal.date(byAdding: .day, value: 1, to: day)!
            let es = all.values.filter { $0.ts >= day && $0.ts < next }
            var p: [String: Double] = [:]
            for e in es { p[e.project, default: 0] += e.cost }
            u.lastDay = day
            u.lastDayCost = es.reduce(0) { $0 + $1.cost }
            u.lastDaySessions = Set(es.compactMap(\.session)).count
            u.lastDayProjects = p.map { Row(id: $0.key, value: $0.value) }.sorted { $0.value > $1.value }
        }

        return u
    }
}
