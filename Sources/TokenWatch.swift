import AppIntents
import Carbon.HIToolbox
import Charts
import Intents
import CryptoKit
import ImageIO
import ServiceManagement
import UserNotifications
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
    var retryAfter: TimeInterval? // set on HTTP 429: server's Retry-After, if it sent one, else 0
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
    var today = 0.0, week = 0.0, month = 0.0, weekTokens = 0.0
    var days: [Day] = []
    var projects: [Row] = []
    var models: [Row] = []
    var weekProjects: [Row] = []
    var weekModels: [Row] = []
    var hours = [Double](repeating: 0, count: 24)                                      // today, by hour
    var heat = [[Double]](repeating: [Double](repeating: 0, count: 24), count: 7)       // 30 days, Monday-first × hour
}

/// The Claude Code session written to most recently (subagents included).
struct Live: Equatable {
    let session: String // log path without extension; subagent logs share it
    let project: String
    let cost: Double
    let started: Date
    let active: Bool    // written in the last 20 s: an agent is working right now
    let done: Bool      // newest main-thread reply ended the turn (stop_reason end_turn)
    let turnStart: Date // first reply of the current turn
    let turnCost: Double
    let last: Date      // newest write, used to clear "Claude needs you" once work resumes
}

/// One-line island strip that drops out of the notch for a few seconds.
struct Peek: Equatable {
    let id = UUID()
    let icon: String
    let text: String
    let tint: [Color]
    var ring: ResetFx? = nil // reset strips show the spilling ring instead of the icon
}

/// A limit window rolled over: the ring drains from `prev`, spills, sweeps full and settles on `now`.
struct ResetFx: Equatable {
    let prev: Double
    let now: Double
    let start = Date()
    static let length = 2.2
}

struct Entry {
    let ts: Date
    let project: String
    let model: String
    let cost: Double
    let tokens: Double
    var stop: String? = nil // "end_turn" on the reply that finishes a turn, "tool_use" mid-turn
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
    let size: UInt64
}

func jsonlFiles(_ root: URL) -> [JFile] {
    let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
    guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys)) else { return [] }
    return en.compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" }.map {
        let v = try? $0.resourceValues(forKeys: keys)
        return JFile(url: $0, mtime: v?.contentModificationDate ?? .distantPast, size: UInt64(v?.fileSize ?? 0))
    }
}

func project(_ cwd: String?) -> String {
    guard let cwd, !cwd.isEmpty else { return "?" }
    return URL(fileURLWithPath: cwd).lastPathComponent
}

// MARK: - Language

/// "system" | "en" | "bs". System means Bosnian on a Bosnian Mac, English everywhere else.
var lang: String {
    let s = UserDefaults.standard.string(forKey: "language") ?? "system"
    if s != "system" { return s }
    return Locale.preferredLanguages.first?.lowercased().hasPrefix("bs") == true ? "bs" : "en"
}

/// UI text: the English source string is the key. Missing Bosnian entries fall back to English.
func L(_ s: String) -> String { lang == "bs" ? bs[s] ?? s : s }
func L(_ s: String, _ args: CVarArg...) -> String { String(format: L(s), arguments: args) }
var uiLocale: Locale { Locale(identifier: lang == "bs" ? "bs_BA" : "en_GB") }

let bs: [String: String] = [
    // time
    "just now": "upravo", "%d min ago": "prije %d min", "%d h ago": "prije %d h", "%d d ago": "prije %d d",
    "offline": "offline",
    // limits
    "No Claude Code login found in Keychain": "Nema Claude Code prijave u Keychainu",
    "Token expired, open Claude Code (%@) once": "Token istekao, otvori Claude Code (%@)",
    "HTTP error %d": "HTTP greška %d", "Rate limited, retrying in %@": "Previše zahtjeva, ponovo za %@", "Extra usage spent: %@": "Dodatna potrošnja: %@",
    "SYNCING": "UČITAVA", "WEEK": "SEDMICA", "5H": "5H",
    "reset": "resetovano", "resets %@": "reset %@", "resets in %@": "reset za %@",
    "pace: warming up": "tempo: tek počinje", "limit hit %@": "limit pun %@", "~%d%% by reset": "~%d%% do reseta",
    // panel
    "API VALUE · TODAY": "API IZNOS · DANAS", "SCANNING LOGS": "ČITAM LOGOVE", "LAST 14 DAYS": "ZADNJIH 14 DANA",
    "PROJECTS · 30D": "PROJEKTI · 30D", "MODELS · 30D": "MODELI · 30D", "all": "svi",
    "Export CSV": "Izvoz u CSV", "30 days by day, account, project and model": "30 dana po danu, nalogu, projektu i modelu",
    "Export": "Izvezi", "Quiet during Focus": "Tiho tokom Focusa",
    "No notch strips while Focus or Do Not Disturb is on": "Bez traka iz notcha dok je Focus ili Ne uznemiravaj uključen",
    "Allow Focus status in System Settings ↗": "Dozvoli Focus status u System Settings ↗",
    // onboarding
    "Step %d of 3": "Korak %d od 3", "Back": "Nazad", "Next": "Dalje", "Start": "Kreni", "Welcome tour": "Uvod",
    "Your Claude limits, in the notch.": "Tvoji Claude limiti, u notchu.",
    "Hover the notch": "Pređi mišem preko notcha",
    "The island opens below the menu bar. Move away and it tucks back in.": "Island se otvori ispod trake menija. Skloni miš i vrati se.",
    "⌥⌘T keeps it open": "⌥⌘T ga drži otvorenim",
    "Press again, or move the mouse in and out, to close it.": "Pritisni ponovo, ili uđi i izađi mišem, da ga zatvoriš.",
    "Live, local, private": "Uživo, lokalno, privatno",
    "Limits come from Anthropic, costs from your local Claude Code logs. Nothing else leaves your Mac.": "Limiti dolaze od Anthropica, troškovi iz lokalnih Claude Code logova. Ništa drugo ne napušta tvoj Mac.",
    "Accounts found": "Pronađeni nalozi", "No Claude Code login yet": "Još nema Claude Code prijave",
    "Run claude and /login, TokenWatch picks it up within a minute.": "Pokreni claude i /login, TokenWatch ga nađe za minutu.",
    "More accounts?": "Još naloga?",
    "Each one is a Claude Code profile. Log in once with it and it shows up as a tab:": "Svaki je zaseban Claude Code profil. Prijavi se jednom i pojavi se kao tab:",
    "Copy": "Kopiraj", "Copied": "Kopirano", "# then run claude-work and /login once": "# zatim pokreni claude-work i jednom /login", "A few extras": "Par dodataka", "Allow": "Dozvoli", "Open": "Otvori",
    "Everything here lives in Settings too: open TokenWatch from Finder.": "Sve ovo je i u Postavkama: otvori TokenWatch iz Findera.",
    "TokenWatch lives here · hover to open": "TokenWatch je ovdje · pređi mišem da otvoriš", "Keyboard shortcut": "Prečica",
    "⌥⌘T opens the panel and keeps it open": "⌥⌘T otvara panel i drži ga otvorenim",
    "TODAY · BY HOUR": "DANAS · PO SATIMA", "WHEN YOU WORK · 30D": "KAD RADIŠ · 30D",
    "Activity timeline": "Aktivnost", "Today by hour and a 30-day heatmap": "Danas po satima i heatmap za 30 dana",
    "LIVE": "UŽIVO", "LAST SESSION": "ZADNJA SESIJA",
    "Refresh now": "Osvježi", "Save weekly recap PNG to Downloads": "Spremi sedmični pregled (PNG) u Downloads",
    "Settings": "Postavke", "Back to dashboard": "Nazad na pregled", "Quit TokenWatch": "Zatvori TokenWatch",
    // compact settings
    "SETTINGS": "POSTAVKE", "APPEARANCE": "TEMA", "SHOW IN": "PRIKAŽI U", "CURRENCY": "VALUTA", "LANGUAGE": "JEZIK",
    "ALERTS": "UPOZORENJA", "LAUNCH AT LOGIN": "POKRENI PRI PRIJAVI",
    "system": "sistem", "light": "svijetla", "dark": "tamna", "notch": "notch", "menu bar": "traka menija", "on": "da", "off": "ne",
    "fetching rates…": "preuzimam kurs…",
    "Not in the menu bar? Allow TokenWatch in System Settings › Menu Bar ↗": "Nema ga u traci? Dozvoli TokenWatch u System Settings › Menu Bar ↗",
    // settings window
    "Claude limits and spend, living in your notch": "Claude limiti i potrošnja, u tvom notchu",
    "LOOK": "PRIKAZ", "Appearance": "Tema", "Follows macOS unless you pick one": "Prati macOS dok ne izabereš drugo",
    "System": "Sistem", "Light": "Svijetla", "Dark": "Tamna",
    "Language": "Jezik", "English": "English", "Bosanski": "Bosanski",
    "Show in": "Prikaži u", "Notch": "Notch", "Menu bar": "Traka menija",
    "Menu bar icon, panel opens on click": "Ikona u traci menija, panel na klik",
    "Island around the notch, opens on hover": "Island oko notcha, otvara se na hover",
    "Not showing? Allow TokenWatch in System Settings › Menu Bar": "Ne vidi se? Dozvoli TokenWatch u System Settings › Menu Bar",
    "MONEY": "NOVAC", "Currency": "Valuta", "List API prices, no exchange rates fetched": "API cjenovnik, kurs se ne preuzima",
    "Fetching today's rates…": "Preuzimam današnji kurs…",
    "SYSTEM": "SISTEM", "Limit alerts": "Upozorenja o limitu", "Notify at 80% and 95%": "Obavijest na 80% i 95%",
    "Blocked by macOS, allow in System Settings ↗": "macOS blokira, dozvoli u System Settings ↗",
    "Launch at login": "Pokreni pri prijavi", "Start quietly, no window": "Tiho, bez prozora",
    "Allow TokenWatch in System Settings › Login Items": "Dozvoli TokenWatch u System Settings › Login Items",
    "No accounts, no telemetry. Your data stays on this Mac.": "Bez naloga, bez telemetrije. Podaci ostaju na ovom Macu.",
    "Quit": "Izađi",
    // currency picker
    "BASE": "OSNOVNE", "BALKAN": "BALKAN", "EUROPE": "EVROPA",
    "Dollar": "Dolar", "Mark": "Marka", "Forint": "Forinta", "Leu": "Lej", "Koruna": "Kruna", "Złoty": "Zlot",
    "Franc": "Franak", "Pound": "Funta", "Krona": "Kruna", "Krone": "Kruna",
    "ECB reference rates · BAM pegged to EUR · RSD, MKD, ALL: open.er-api.com": "ECB referentni kurs · BAM vezan za EUR · RSD, MKD, ALL: open.er-api.com",
    // recap
    "WEEKLY RECAP": "SEDMIČNI PREGLED", "API VALUE · 7 DAYS": "API IZNOS · 7 DANA",
    "%@%.0f%% vs last week": "%@%.0f%% od prošle sedmice", "TOP PROJECTS": "TOP PROJEKTI", "THE WEEK": "SEDMICA",
    "STREAK": "NIZ", "ACTIVE DAYS": "AKTIVNI DANI", "TOKENS": "TOKENI", "TOP MODEL": "TOP MODEL",
    "%d day": "%d dan", "%d days": "%d dana",
    // notifications
    "Session limit": "Limit sesije", "Weekly limit": "Sedmični limit", "%@ at %d%%": "%@ na %d%%",
    "Resets %@": "Reset %@", "Resets in %@": "Reset za %@", "At this pace the limit is hit %@": "Ovim tempom limit je pun %@",
    // siri
    "Session %d%%, resets in %@": "Sesija %d%%, reset za %@", "weekly %d%%, resets %@": "sedmično %d%%, reset %@",
    "at this pace the limit is hit %@": "ovim tempom limit je pun %@", "no data": "nema podataka",
    // peeks + hooks + privacy
    "Claude needs you · %@": "Claude te treba · %@", "Done · %@ · %@ · %@": "Gotovo · %@ · %@ · %@",
    "%@ reset · fresh %d%%": "%@ resetovan · %d%%", "NEEDS YOU": "TREBA TE",
    "Ping when Claude needs you": "Javi kad Claude treba tebe",
    "Adds a Notification hook to Claude Code": "Dodaje Notification hook u Claude Code",
    "Hook installed in %d profile(s)": "Hook instaliran u %d profil(a)",
    "Hide from screen sharing": "Sakrij pri dijeljenju ekrana",
    "You see it, Teams, Zoom and recordings don't": "Ti ga vidiš, Teams, Zoom i snimci ne",
]

func dur(_ d: Date) -> String {
    let m = max(0, Int(d.timeIntervalSinceNow / 60))
    if m >= 1440 { return "\(m / 1440)d \(m % 1440 / 60)h" }
    return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
}

func ago(_ d: Date) -> String {
    let m = Int(-d.timeIntervalSinceNow / 60)
    if m < 1 { return L("just now") }
    if m < 60 { return L("%d min ago", m) }
    if m < 1440 { return L("%d h ago", m / 60) }
    return L("%d d ago", m / 1440)
}

func clock(_ d: Date) -> String {
    let f = DateFormatter()
    f.locale = uiLocale
    f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm" : "EEE HH:mm"
    return f.string(from: d)
}

// MARK: - Currency

/// Offered in Settings, grouped as the picker shows them. HRK and BGN are gone (both use the euro now).
let currencyGroups: [(String, [(code: String, flag: String, name: String)])] = [
    ("BASE", [("USD", "🇺🇸", "Dollar"), ("EUR", "🇪🇺", "Euro")]),
    ("BALKAN", [("BAM", "🇧🇦", "Mark"), ("RSD", "🇷🇸", "Dinar"), ("MKD", "🇲🇰", "Denar"), ("ALL", "🇦🇱", "Lek")]),
    ("EUROPE", [("HUF", "🇭🇺", "Forint"), ("RON", "🇷🇴", "Leu"), ("CZK", "🇨🇿", "Koruna"), ("PLN", "🇵🇱", "Złoty"),
                ("CHF", "🇨🇭", "Franc"), ("GBP", "🇬🇧", "Pound"), ("SEK", "🇸🇪", "Krona"), ("NOK", "🇳🇴", "Krone"),
                ("DKK", "🇩🇰", "Krone"), ("TRY", "🇹🇷", "Lira")]),
]
let currencies = currencyGroups.flatMap { $0.1.map(\.code) }
func flag(_ code: String) -> String { currencyGroups.flatMap(\.1).first { $0.code == code }?.flag ?? "" }
let symbols = ["USD": "$", "EUR": "€", "GBP": "£"]

/// Units of each currency per 1 EUR, and the ECB reference day they come from.
struct FX: Codable {
    let day: String
    let perEUR: [String: Double]
}

/// ECB daily reference rates (eurofxref), BAM from its legal euro peg, and RSD/MKD/ALL, which the ECB does not
/// publish, from open.er-api.com. Called only when a non-USD currency is selected.
func fetchFX() async -> FX? {
    guard let (d, _) = try? await URLSession.shared.data(from: URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")!) else { return nil }
    let xml = String(decoding: d, as: UTF8.self)
    var rates = ["EUR": 1.0, "BAM": 1.95583]
    for part in xml.components(separatedBy: "currency='").dropFirst() {
        if let r = part.components(separatedBy: "rate='").dropFirst().first, let v = Double(r.prefix { $0 != "'" }) {
            rates[String(part.prefix(3))] = v
        }
    }
    if let (d2, _) = try? await URLSession.shared.data(from: URL(string: "https://open.er-api.com/v6/latest/EUR")!),
       let j = try? JSONSerialization.jsonObject(with: d2) as? [String: Any], let r = j["rates"] as? [String: Double] {
        for c in ["RSD", "MKD", "ALL"] { rates[c] = r[c] }
    }
    guard rates["USD"] != nil else { return nil }
    let day = xml.components(separatedBy: "time='").dropFirst().first.map { String($0.prefix(10)) } ?? ""
    return FX(day: day, perEUR: rates)
}

/// Display currency and multiplier from USD; set by Store on the main thread, read by money().
var fxCode = "USD", fxMul = 1.0

/// Log costs are USD list prices; shown in the selected currency at today's reference rate.
// ponytail: one rate for all days, not each day's historical rate; fine for a dashboard, wrong for accounting
func money(_ usd: Double) -> String {
    let v = usd * fxMul, n = v >= 10_000 ? String(format: "%.1fk", v / 1000) : String(format: v >= 100 ? "%.0f" : "%.2f", v)
    if let s = symbols[fxCode] { return s + n }
    return "\(n) \(fxCode == "BAM" ? "KM" : fxCode)"
}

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

// MARK: - Accounts

/// One Claude Code login. Claude Code keeps each token fresh; TokenWatch only reads it.
struct Account: Identifiable {
    let id: String   // keychain service
    let name: String // "main" for ~/.claude, else the dir suffix ("work" for ~/.claude-work)
    let plan: String // "team", "max", ... from oauthAccount.organizationType; never the email
    let dir: URL?    // config dir with projects/; nil when only the keychain item was found
}

let defaultService = "Claude Code-credentials"

/// Same rule as Claude Code: with CLAUDE_CONFIG_DIR set, the service gets "-" + sha256(dir)[0:8].
func serviceFor(_ dir: URL) -> String {
    let h = SHA256.hash(data: Data(dir.path.precomposedStringWithCanonicalMapping.utf8)).map { String(format: "%02x", $0) }.joined()
    return "\(defaultService)-\(h.prefix(8))"
}

func plan(_ claudeJson: URL) -> String {
    guard let d = try? Data(contentsOf: claudeJson),
          let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
          let o = j["oauthAccount"] as? [String: Any],
          let t = o["organizationType"] as? String else { return "" }
    return t.replacingOccurrences(of: "claude_", with: "")
}

/// Every Claude Code login in the keychain, matched to its config dir in ~ (dirs holding a .claude.json).
// ponytail: only scans ~ one level deep for config dirs; unmatched logins still show limits, just no cost
func discoverAccounts() -> [Account] {
    let marker = "\"svce\"<blob>=\""
    let services = Set((sh(["/usr/bin/security", "dump-keychain"]) ?? "").split(separator: "\n").compactMap { l -> String? in
        guard let r = l.range(of: marker) else { return nil }
        let v = String(l[r.upperBound...].prefix { $0 != "\"" })
        return v == defaultService || v.hasPrefix(defaultService + "-") ? v : nil
    })
    let fm = FileManager.default
    var dirs: [String: URL] = [:]
    for n in (try? fm.contentsOfDirectory(atPath: home.path)) ?? [] {
        let d = home.appendingPathComponent(n)
        if fm.fileExists(atPath: d.appendingPathComponent(".claude.json").path) { dirs[serviceFor(d)] = d }
    }
    var out: [Account] = []
    if services.contains(defaultService) || services.isEmpty {
        out.append(Account(id: defaultService, name: "main", plan: plan(home.appendingPathComponent(".claude.json")),
                           dir: home.appendingPathComponent(".claude")))
    }
    for svc in services.sorted() where svc != defaultService {
        let d = dirs[svc]
        let name = d.map { $0.lastPathComponent.replacingOccurrences(of: ".claude-", with: "").trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
        out.append(Account(id: svc, name: name ?? String(svc.suffix(8)), plan: d.map { plan($0.appendingPathComponent(".claude.json")) } ?? "", dir: d))
    }
    return out
}

// MARK: - Live limits

func claudeToken(_ service: String) -> String? {
    guard let s = sh(["/usr/bin/security", "find-generic-password", "-s", service, "-w"]),
          let j = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any],
          let o = j["claudeAiOauth"] as? [String: Any] else { return nil }
    return o["accessToken"] as? String
}

func fetchClaude(_ a: Account) async -> Provider {
    var p = Provider(name: "Claude", short: "C", limits: [])
    guard let tok = claudeToken(a.id) else { p.note = L("No Claude Code login found in Keychain"); return p }
    var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!, timeoutInterval: 15)
    req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
    req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
    do {
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 429 { p.retryAfter = ((resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")).flatMap(Double.init) ?? 0 }
        guard code == 200, let j = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            p.note = code == 401 ? L("Token expired, open Claude Code (%@) once", a.name) : L("HTTP error %d", code)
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
            p.note = L("Extra usage spent: %@", "\(used)")
        }
        p.updated = Date()
    } catch {
        p.note = "Offline: \(error.localizedDescription)"
    }
    return p
}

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
                             tokens: inp + out_ + read + w5 + w1, stop: msg["stop_reason"] as? String)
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
        guard let newest = files.max(by: { $0.mtime < $1.mtime }), -newest.mtime.timeIntervalSinceNow < 120 else { return nil }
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
        return Live(session: k, project: first?.project ?? "?", cost: e.reduce(0) { $0 + $1.cost }, started: start,
                    active: -newest.mtime.timeIntervalSinceNow < 20, done: done, turnStart: turnStart,
                    turnCost: e.filter { $0.ts >= turnStart }.reduce(0) { $0 + $1.cost }, last: newest.mtime)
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

        return u
    }
}

// MARK: - Alerts

final class AlertPresenter: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound] }
}

/// One notification per limit window at 80%, one more at 95%. Fired keys survive restarts.
@MainActor
enum Alerts {
    static let presenter = AlertPresenter()
    // a bare `swift build` binary has no bundle, and UNUserNotificationCenter traps without one
    static var available: Bool { Bundle.main.bundleIdentifier != nil }

    /// Asks once; returns whether alerts may show. A previous "Don't Allow" makes this return false without asking.
    static func request() async -> Bool {
        guard available else { return false }
        UNUserNotificationCenter.current().delegate = presenter
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    static func setUp() {
        guard available, UserDefaults.standard.object(forKey: "alerts") as? Bool ?? true else { return }
        UNUserNotificationCenter.current().delegate = presenter
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// True when the user (or a dismissed first prompt) turned TokenWatch off in System Settings › Notifications.
    nonisolated static func blocked() async -> Bool {
        guard Bundle.main.bundleIdentifier != nil else { return false }
        return await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    static func check(_ a: Account, _ p: Provider, multi: Bool) {
        guard available, UserDefaults.standard.object(forKey: "alerts") as? Bool ?? true else { return }
        let d = UserDefaults.standard, now = Date().timeIntervalSince1970
        var fired = Set(d.stringArray(forKey: "alertsFired") ?? [])
        for l in p.limits where l.name == "Session (5h)" || l.name == "Weekly" {
            guard let th = [95.0, 80.0].first(where: { l.effective >= $0 }) else { continue }
            let window = "\(a.id)|\(l.name)|\(Int(l.resetsAt.timeIntervalSince1970 / 3600))" // hour bucket absorbs resets_at jitter
            guard !fired.contains("\(window)|\(Int(th))") else { continue }
            for t in [80, 95] where Double(t) <= th { fired.insert("\(window)|\(t)") } // a jump straight to 95 skips the 80 alert
            post(a, l, th, multi)
        }
        // drop windows that ended more than a week ago
        d.set(fired.filter { k in Double(k.split(separator: "|").dropLast().last ?? "").map { $0 * 3600 > now - 7 * 86400 } ?? false }.sorted(), forKey: "alertsFired")
    }

    static func post(_ a: Account, _ l: Limit, _ th: Double, _ multi: Bool) {
        let c = UNMutableNotificationContent()
        let weekly = l.windowMin > 300
        c.title = L("%@ at %d%%", L(weekly ? "Weekly limit" : "Session limit"), Int(l.effective.rounded())) + (multi ? " · \(a.name)" : "")
        c.body = weekly ? L("Resets %@", clock(l.resetsAt)) : L("Resets in %@", dur(l.resetsAt))
        if let hit = l.hitDate { c.body += " · " + L("At this pace the limit is hit %@", clock(hit)) }
        if th >= 95 { c.sound = .default }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

// MARK: - Claude Code hook

let hookCommand = #"open -g "tokenwatch://attention?project=$(basename "$CLAUDE_PROJECT_DIR")""#

func settingsFile(_ a: Account) -> URL? { a.dir?.appendingPathComponent("settings.json") }

func hookInstalled(_ a: Account) -> Bool {
    guard let f = settingsFile(a), let s = try? String(contentsOf: f, encoding: .utf8) else { return false }
    return s.contains("tokenwatch://attention")
}

/// Adds or removes our Notification hook in a profile's settings.json, keeping everything else.
/// The first edit leaves settings.json.tokenwatch.bak next to it. Returns an error message on failure.
func setHook(_ a: Account, _ on: Bool) -> String? {
    guard let f = settingsFile(a) else { return nil }
    let fm = FileManager.default
    var root: [String: Any] = [:]
    if let d = try? Data(contentsOf: f) {
        guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return "\(f.path): not valid JSON, left untouched" }
        root = j
        let bak = f.appendingPathExtension("tokenwatch.bak")
        if !fm.fileExists(atPath: bak.path) { try? fm.copyItem(at: f, to: bak) }
    }
    var hooks = root["hooks"] as? [String: Any] ?? [:]
    var groups = (hooks["Notification"] as? [[String: Any]] ?? []).filter { g in
        !((g["hooks"] as? [[String: Any]])?.contains { ($0["command"] as? String)?.contains("tokenwatch://") == true } ?? false)
    }
    if on { groups.append(["matcher": "", "hooks": [["type": "command", "command": hookCommand]]]) }
    hooks["Notification"] = groups.isEmpty ? nil : groups
    root["hooks"] = hooks.isEmpty ? nil : hooks
    guard let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "Could not encode settings" }
    do { try out.write(to: f, options: .atomic) } catch { return error.localizedDescription }
    return nil
}

/// Trackpad tap pattern. macOS only plays haptics while a finger rests on a Force Touch trackpad.
@MainActor
func tap(times: Int) {
    for i in 0..<times {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14 * Double(i)) {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }
}

// MARK: - Shortcuts / Siri / Spotlight

/// Plain-sentence summary for Siri and Shortcuts. Uses the running app's numbers when fresh, else fetches.
@MainActor
func limitsSummary() async -> String {
    let accounts = discoverAccounts()
    var lines: [String] = []
    for a in accounts {
        var p = appDelegate?.store.providers[a.id]
        if p?.updated.map({ -$0.timeIntervalSinceNow < 120 }) != true { p = await fetchClaude(a) }
        let s = p?.limits.first { $0.name == "Session (5h)" }, w = p?.limits.first { $0.name == "Weekly" }
        var parts: [String] = []
        if let s { parts.append(L("Session %d%%, resets in %@", Int(s.effective.rounded()), dur(s.resetsAt))) }
        if let w {
            parts.append(L("weekly %d%%, resets %@", Int(w.effective.rounded()), clock(w.resetsAt)))
            if let hit = w.hitDate { parts.append(L("at this pace the limit is hit %@", clock(hit))) }
        }
        if parts.isEmpty { parts.append(p?.note ?? L("no data")) }
        lines.append((accounts.count > 1 ? "\(a.name): " : "") + parts.joined(separator: "; ") + ".")
    }
    return lines.joined(separator: "\n")
}

struct ClaudeLimitsIntent: AppIntent {
    static let title: LocalizedStringResource = "Claude Limits"
    static let description = IntentDescription("How much of your Claude session and weekly limits is left.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = await limitsSummary()
        return .result(value: text, dialog: IntentDialog(stringLiteral: text))
    }
}

/// Siri phrases and the Spotlight / Shortcuts tile; needs Metadata.appintents, which build.sh generates.
struct TokenWatchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ClaudeLimitsIntent(), phrases: [
            "How much Claude is left in \(.applicationName)",
            "Claude limits in \(.applicationName)",
            "\(.applicationName) limits",
        ], shortTitle: "Claude Limits", systemImageName: "gauge.with.needle")
    }
}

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
        Task { while true { await refreshLimits(); try? await Task.sleep(for: .seconds(15)) } } // per-account schedule decides
        // incremental reads make frequent passes cheap (~200 files: a few ms when nothing changed)
        Task { while true { await refreshUsage(); try? await Task.sleep(for: .seconds(60)) } }
        Task { while true { await refreshLive(); try? await Task.sleep(for: .seconds(3)) } }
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
        u.hours = shape.enumerated().map { $0.offset <= hourNow ? $0.element : 0 }
        u.heat = (0..<7).map { d in shape.map { $0 * (d < 5 ? 1 : 0.25) * (0.8 + 0.1 * Double(d % 3)) } }
        usages = ["demo-main": u, "all": u]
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
                nextFetch[a.id] = Date().addingTimeInterval(risk(a.id) >= 80 || p.limits.map(sev).max() ?? 0 >= 80 ? 30 : 60)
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

    func refreshLive() async {
        let l = await scanner.live(accounts)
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

// MARK: - Notch window

let bodySize = CGSize(width: 630, height: 322)
let activityHeight: CGFloat = 80
var showActivity: Bool { UserDefaults.standard.object(forKey: "activity") as? Bool ?? true }
/// Panel body height; grows by one row when the activity timeline and heatmap are on.
var bodyHeight: CGFloat { bodySize.height + (showActivity ? activityHeight : 0) }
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

/// Set once at launch so settings buttons can reach the delegate (SwiftUI's adaptor hides it from NSApp.delegate).
@MainActor weak var appDelegate: AppDelegate?

/// True when a non-TokenWatch window covers the whole screen: a fullscreen app, video or presentation.
/// Window bounds need no Screen Recording permission (only titles do).
func fullscreenWindow(on screen: NSScreen) -> Bool {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
    let f = screen.frame, primaryH = NSScreen.screens[0].frame.height
    let target = CGRect(x: f.minX, y: primaryH - f.maxY, width: f.width, height: f.height) // CG space: top-left origin
    let me = ProcessInfo.processInfo.processIdentifier
    return list.contains { w in
        guard (w[kCGWindowLayer as String] as? Int) == 0, (w[kCGWindowOwnerPID as String] as? Int32) != me,
              let b = w[kCGWindowBounds as String], let r = CGRect(dictionaryRepresentation: b as! CFDictionary) else { return false }
        return r == target
    }
}

// MARK: - Global shortcut

nonisolated(unsafe) var hotKeyRef: EventHotKeyRef?
nonisolated(unsafe) var hotKeyHandlerInstalled = false

/// ⌥⌘T from any app. Carbon hot keys need no Accessibility permission, unlike a global key monitor.
func setHotKey(_ on: Bool) {
    if !hotKeyHandlerInstalled {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { appDelegate?.togglePin() } }
            return noErr
        }, 1, &spec, nil, nil)
        hotKeyHandlerInstalled = true
    }
    if let r = hotKeyRef { UnregisterEventHotKey(r); hotKeyRef = nil }
    guard on else { return }
    RegisterEventHotKey(UInt32(kVK_ANSI_T), UInt32(cmdKey | optionKey), EventHotKeyID(signature: OSType(0x5457_4154), id: 1),
                        GetApplicationEventTarget(), 0, &hotKeyRef)
}

/// Lets clicks fall through to the status item button underneath.
final class ClickThroughHost<V: View>: NSHostingView<V> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct MenuBarLabel: View {
    @ObservedObject var store: Store

    var body: some View {
        let l = store.limits(store.worst?.id), s = l.first, w = l.dropFirst().first
        HStack(spacing: 4) {
            if let s {
                Ring(value: s.effective, width: 2.2, colors: palette(sev(s)), glow: 0).frame(width: 12, height: 12)
                Text("\(Int(s.effective.rounded()))%")
            }
            if let w {
                Text("·").opacity(0.4)
                Text("\(Int(w.effective.rounded()))%")
                Ring(value: w.effective, width: 2.2, colors: palette(sev(w)), glow: 0).frame(width: 12, height: 12)
            }
            if s == nil && w == nil { Spinner(size: 12, width: 2) }
        }
        .font(jb(11, .semibold)).monospacedDigit().fixedSize()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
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
    let size = CGSize(width: bodySize.width + 80, height: bodySize.height + activityHeight + 90) // fits the tallest body

    var settingsWindow: NSWindow?
    var launchedAtLogin = false
    var launchedByUser = true // false for login item, URL (hook) or intent launches: no settings window then
    var statusItem: NSStatusItem?
    var popover: NSPopover?
    var hiddenForFullscreen = false
    var pinned = false
    var pinVisited = false // pinned panel closes once the mouse has been in it and left
    var holdClosed = false // stays collapsed until the mouse leaves the notch once

    func togglePin() {
        if menuBar { togglePopover(); return }
        guard !hiddenForFullscreen else { return }
        pinned.toggle()
        pinVisited = false
        withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) { model.expanded = pinned }
        panel.ignoresMouseEvents = !pinned
    }
    var menuBar: Bool { UserDefaults.standard.string(forKey: "display") == "menubar" }

    /// Notch island or status item, per the "display" setting. Safe to call repeatedly.
    func applyDisplay() {
        popover?.performClose(nil)
        if menuBar, statusItem == nil {
            let si = NSStatusBar.system.statusItem(withLength: 104)
            let host = ClickThroughHost(rootView: MenuBarLabel(store: store))
            host.frame = NSRect(x: 0, y: 0, width: 104, height: NSStatusBar.system.thickness)
            si.button?.addSubview(host)
            si.button?.target = self
            si.button?.action = #selector(togglePopover)
            statusItem = si
        } else if !menuBar, let si = statusItem {
            NSStatusBar.system.removeStatusItem(si)
            statusItem = nil
        }
        model.expanded = false
        panel.ignoresMouseEvents = true
        if menuBar || hiddenForFullscreen { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
    }

    @objc func togglePopover() {
        guard let b = statusItem?.button else { return }
        if popover?.isShown == true { popover?.performClose(nil); return }
        if popover == nil {
            let p = NSPopover()
            p.behavior = .transient
            p.contentViewController = NSHostingController(rootView: ExpandedView(store: store).frame(width: bodySize.width, height: bodyHeight))
            popover = p
        }
        NSApp.activate(ignoringOtherApps: true)
        popover?.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        applyPrivacy() // the popover window exists only once shown
    }

    // ponytail: polled every 1s; no public "app went fullscreen" notification covers every case
    func checkFullscreen() {
        guard !menuBar else { return }
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens[0]
        let fs = fullscreenWindow(on: screen)
        guard fs != hiddenForFullscreen else { return }
        hiddenForFullscreen = fs
        applyDisplay()
    }

    func applicationWillFinishLaunching(_ n: Notification) {
        let ev = NSAppleEventManager.shared().currentAppleEvent
        launchedAtLogin = ev?.eventID == kAEOpenApplication
            && ev?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        launchedByUser = !launchedAtLogin && (ev == nil || ev?.eventID == kAEOpenApplication)
    }

    /// Finder double-click while running lands here; first launch calls it too.
    var onboardingWindow: NSWindow?

    /// Borderless-looking window with a transparent titlebar that sizes itself to its SwiftUI content.
    func glassWindow<V: View>(_ title: String, _ view: V) -> NSWindow {
        let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = title
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.isOpaque = false
        w.backgroundColor = .clear
        w.isReleasedWhenClosed = false
        let hc = NSHostingController(rootView: view)
        hc.sizingOptions = [.preferredContentSize] // window follows content (e.g. the menu bar hint row)
        w.contentViewController = hc
        w.center()
        return w
    }

    func showSettings() {
        if settingsWindow == nil { settingsWindow = glassWindow("TokenWatch Settings", SettingsWindowView(store: store)) }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Gear in the island / popover: fold the panel away and bring up the real settings window.
    func openSettingsFromPanel() {
        popover?.performClose(nil)
        pinned = false
        holdClosed = true // the mouse is still on the notch; don't spring back open over the window
        withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) { model.expanded = false }
        panel.ignoresMouseEvents = true
        showSettings()
    }

    func showOnboarding() {
        settingsWindow?.close()
        if onboardingWindow == nil { onboardingWindow = glassWindow("Welcome to TokenWatch", OnboardingView(store: store)) }
        NSApp.activate(ignoringOtherApps: true)
        onboardingWindow?.makeKeyAndOrderFront(nil)
    }

    func finishOnboarding() {
        UserDefaults.standard.set(true, forKey: "onboarded")
        onboardingWindow?.close()
        onboardingWindow = nil
        if !menuBar { store.show(Peek(icon: "sparkles", text: L("TokenWatch lives here · hover to open"), tint: neon), seconds: 5) }
    }

    /// tokenwatch://attention?project=<name>, sent by the Claude Code Notification hook.
    func application(_ app: NSApplication, open urls: [URL]) {
        for u in urls where u.scheme == "tokenwatch" && u.host == "attention" {
            let project = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "project" }?.value
            store.needsYou(project.flatMap { $0.isEmpty ? nil : $0 } ?? "Claude Code")
        }
    }

    /// NSWindow.sharingType .none keeps the island out of screen shares, recordings and screenshots, but not off your screen.
    func applyPrivacy() {
        let hide = UserDefaults.standard.object(forKey: "hideInShares") as? Bool ?? true
        panel.sharingType = hide ? .none : .readOnly
        popover?.contentViewController?.view.window?.sharingType = hide ? .none : .readOnly
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        appDelegate = self
        let onboarded = UserDefaults.standard.bool(forKey: "onboarded")
        if !CommandLine.arguments.contains("--demo") && onboarded { Alerts.setUp() } // otherwise onboarding asks, with context
        if onboarded, UserDefaults.standard.object(forKey: "respectFocus") as? Bool ?? true,
           INFocusStatusCenter.default.authorizationStatus == .notDetermined {
            INFocusStatusCenter.default.requestAuthorization { _ in }
        }
        applyAppearance(UserDefaults.standard.string(forKey: "appearance") ?? "system")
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
        applyDisplay()
        applyPrivacy()
        setHotKey(UserDefaults.standard.object(forKey: "hotkey") as? Bool ?? true)
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkFullscreen() } }
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshGlow() } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.wallKey = ""; self?.refreshGlow(); self?.checkFullscreen() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
        if CommandLine.arguments.contains("--recap") { // debug: write the card from current data, then quit
            Task { try? await Task.sleep(for: .seconds(store.scanning ? 15 : 0.5)); exportRecap(store.usages["all"] ?? Usage(), label: ""); NSApp.terminate(nil) }
            return
        }
        if CommandLine.arguments.contains("--onboarding") || (CommandLine.arguments.count == 1 && launchedByUser && !onboarded) {
            showOnboarding()
        } else if CommandLine.arguments.count == 1 && launchedByUser {
            showSettings()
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
        guard !menuBar, !hiddenForFullscreen else { return }
        let m = NSEvent.mouseLocation, pf = panel.frame, top = pf.maxY + 4
        let neck = NSRect(x: pf.midX - model.neckW / 2, y: pf.maxY - model.notchH - 2, width: model.neckW, height: model.notchH + 6)
        let body = NSRect(x: pf.midX - bodySize.width / 2 - 12, y: top - model.notchH - bodyHeight - 16,
                          width: bodySize.width + 24, height: bodyHeight + 14)
        let inside = neck.contains(m) || (model.expanded && body.contains(m))
        if holdClosed { if !inside { holdClosed = false }; return }
        if pinned {
            if inside { pinVisited = true; return }
            if !pinVisited { return }
            pinned = false
        }
        guard inside != model.expanded else { return }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) { model.expanded = inside }
        panel.ignoresMouseEvents = !inside
    }
}

@main
struct TokenWatchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    init() {
        // TW_DIR=<config dir> points --dump / --hook at one profile instead of the discovered ones (tests, odd setups)
        let accounts = ProcessInfo.processInfo.environment["TW_DIR"].map { [Account(id: "TW_DIR", name: "TW_DIR", plan: "", dir: URL(fileURLWithPath: $0))] } ?? discoverAccounts()
        if let i = CommandLine.arguments.firstIndex(of: "--hook"), i + 1 < CommandLine.arguments.count {
            let on = CommandLine.arguments[i + 1] == "on"
            for a in accounts where a.dir != nil { print("\(a.name): \(setHook(a, on) ?? (on ? "hook on" : "hook off"))") }
            exit(0)
        }
        if CommandLine.arguments.contains("--csv") { // headless: CSV to stdout, USD only
            let sem = DispatchSemaphore(value: 0)
            Task.detached { print(await LogScanner().csv(accounts, code: "USD", mul: 1), terminator: ""); sem.signal() }
            sem.wait()
            exit(0)
        }
        guard CommandLine.arguments.contains("--dump") else { return }
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
        let scanner = LogScanner()
        let t0 = Date(), all = await scanner.scan(accounts)
        let t1 = Date(), _ = await scanner.scan(accounts)
        print("rescan (incremental) \(Int(-t1.timeIntervalSinceNow * 1000)) ms")
        if let l = await scanner.live(accounts) {
            print("live \(l.project) \(money(l.cost)) since \(clock(l.started)) active \(l.active) done \(l.done) turn \(money(l.turnCost)) \(Int(l.last.timeIntervalSince(l.turnStart)))s")
        }
        print("scan \(String(format: "%.1f", -t0.timeIntervalSinceNow))s  \(accounts.count) account(s)")
        for a in accounts + [Account(id: "all", name: "ALL", plan: "", dir: nil)] {
            let u = all[a.id] ?? Usage()
            print("[\(a.name)] \(a.plan)  \(a.dir?.path ?? (a.id == "all" ? "" : "no config dir found"))  \(a.id)")
            print("  today \(money(u.today))  7d \(money(u.week))  30d \(money(u.month))")
            u.projects.prefix(3).forEach { print("  proj30 \($0.id) \(money($0.value))") }
        }
        if let sc = NSScreen.screens.first, let c = wallpaperGlow(sc), let n = NSColor(c).usingColorSpace(.sRGB) {
            print(String(format: "glow #%02X%02X%02X", Int(n.redComponent * 255), Int(n.greenComponent * 255), Int(n.blueComponent * 255)))
        }
            for a in accounts {
            let p = await fetchClaude(a)
            print("[\(a.name)]", p.note ?? "", p.updated.map(ago) ?? "")
            p.limits.forEach { print("  \($0.name) \(Int($0.effective))% reset \(clock($0.resetsAt)) proj \(Int($0.projected))% hit \($0.hitDate.map(clock) ?? "-")") }
            }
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

// MARK: - Notch views

struct NotchView: View {
    @ObservedObject var store: Store
    @ObservedObject var model: NotchModel
    @Environment(\.colorScheme) var scheme
    @AppStorage("activity") private var activity = true // redraws the island when its height changes

    var body: some View {
        let worst = store.worst
        let limits = store.limits(worst?.id)
        let idx = store.accounts.count > 1 ? worst.flatMap { w in store.accounts.firstIndex { $0.id == w.id } }.map { "\($0 + 1)" } : nil
        let session = limits.first, weekly = limits.dropFirst().first
        let alarm = limits.map(sev).max() ?? 0
        let working = store.live?.active == true
        let needsYou = store.attention != nil
        let glow = needsYou ? palette(70)[0] : model.glow ?? neon[0]
        let e = model.expanded
        let peek = e ? nil : store.peek
        let shape = IslandShape(neckW: model.neckW, neckH: e || peek != nil ? model.notchH : model.notchH - 11,
                                bodyW: e ? bodySize.width : peek != nil ? max(model.neckW, 470) : model.neckW,
                                bodyH: e ? bodyHeight : peek != nil ? 40 : 11, radius: e ? 30 : peek != nil ? 20 : 11)
        ZStack(alignment: .top) {
            TimelineView(.animation(paused: e || (alarm < 70 && !working && !needsYou))) { t in
                let now = t.date.timeIntervalSinceReferenceDate
                let pulse = 0.5 + 0.5 * sin(now * 2.2), breath = 0.5 + 0.5 * sin(now * 1.3)
                // alarm pulse beats the calmer breathing while an agent works
                let o = e ? 0.45 : alarm >= 70 || needsYou ? 0.3 + 0.7 * pulse : working ? 0.35 + 0.5 * breath : 0.55
                // collapsed stays solid black to melt into the hardware notch; open, it turns to tinted glass
                ZStack {
                    shape.fill(.black).opacity(e ? 0 : 1)
                    if e {
                        Color.clear.glass(shape, tint: islandFill.opacity(0.45))
                        // same brand glows as the settings window, caught inside the glass
                        ZStack {
                            RadialGradient(colors: [neon[1].opacity(0.22), .clear], center: .topTrailing, startRadius: 0, endRadius: 380)
                            RadialGradient(colors: [neon[0].opacity(0.14), .clear], center: .bottomLeading, startRadius: 0, endRadius: 340)
                        }
                        .clipShape(shape)
                    }
                }
                    .overlay(shape.stroke(LinearGradient(colors: [.clear, glow.opacity(e ? 0.45 : 0.25)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                    .shadow(color: glow.opacity(o), radius: e ? 26 : working && alarm < 70 ? 8 + 6 * breath : 10)
            }

            HStack(spacing: 5) {
                if let idx { Text(idx).font(jb(8, .bold)).opacity(0.5) }
                if let s = session, let fx = worst.flatMap({ store.resetFx[$0.id + s.name] }) {
                    ResetRing(fx: fx, width: 2.6).frame(width: 13, height: 13)
                    Text("\(Int(s.effective.rounded()))%")
                } else if let s = session {
                    Ring(value: s.effective, width: 2.6, colors: palette(sev(s)), glow: 3).frame(width: 13, height: 13)
                    Text("\(Int(s.effective.rounded()))%")
                } else {
                    Spinner(size: 13, width: 2.2)
                }
                Spacer(minLength: model.notchW)
                if let w = weekly, let fx = worst.flatMap({ store.resetFx[$0.id + w.name] }) {
                    Text("\(Int(w.effective.rounded()))%")
                    ResetRing(fx: fx, width: 2.6).frame(width: 13, height: 13)
                } else if let w = weekly {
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
            .foregroundStyle(Color.primary.opacity(0.9))
            .padding(.horizontal, 7)
            .frame(width: model.neckW, height: model.notchH)
            .environment(\.colorScheme, e ? scheme : .dark)

            if let peek {
                HStack(spacing: 9) {
                    if let fx = peek.ring {
                        ResetRing(fx: fx, width: 3).frame(width: 18, height: 18)
                    } else {
                        Image(systemName: peek.icon).font(.system(size: 13, weight: .bold))
                            .foregroundStyle(LinearGradient(colors: peek.tint, startPoint: .topLeading, endPoint: .bottomTrailing))
                            .shadow(color: peek.tint[0].opacity(0.7), radius: 6)
                    }
                    Text(peek.text).font(jb(12, .semibold)).foregroundStyle(.white.opacity(0.92)).lineLimit(1)
                }
                .frame(width: max(model.neckW, 470) - 28, height: 40)
                .padding(.top, model.notchH)
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
            }

            if e {
                ExpandedView(store: store)
                    .frame(width: bodySize.width, height: bodyHeight)
                    .padding(.top, model.notchH)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.92, anchor: .top)).animation(.easeOut(duration: 0.25).delay(0.08)),
                                            removal: .opacity.animation(.easeIn(duration: 0.1))))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Shareable 1200×675 weekly card, always dark. Rendered at 2x into ~/Downloads.
struct RecapCard: View {
    let u: Usage
    let label: String

    func cap(_ s: String) -> some View { Text(s).font(jb(15, .semibold)).tracking(3).foregroundStyle(.white.opacity(0.45)) }
    func stat(_ k: String, _ v: String) -> some View {
        HStack { cap(k); Spacer(); Text(v).font(jb(22, .bold)).foregroundStyle(.white.opacity(0.9)) }.frame(width: 420)
    }

    var body: some View {
        let week = Array(u.days.suffix(7)), cur = week.reduce(0) { $0 + $1.cost }
        let prev = u.days.dropLast(7).reduce(0) { $0 + $1.cost }
        let delta = prev > 0 ? (cur / prev - 1) * 100 : nil
        let days = u.days.reversed().drop { $0.cost == 0 && Calendar.current.isDateInToday($0.id) }
        let streak = days.prefix { $0.cost > 0 }.count
        let maxD = max(week.map(\.cost).max() ?? 1, 0.01), maxP = max(u.weekProjects.first?.value ?? 1, 0.0001)
        let df = { (f: String) -> DateFormatter in let d = DateFormatter(); d.locale = uiLocale; d.dateFormat = f; return d }
        let grad = LinearGradient(colors: [Color(hex: 0x5EF2FF), Color(hex: 0x9B6BFF)], startPoint: .leading, endPoint: .trailing)
        VStack(alignment: .leading, spacing: 40) {
            HStack {
                Text("TOKENWATCH").font(jb(22, .heavy)).tracking(7).foregroundStyle(grad)
                Spacer()
                cap("\(L("WEEKLY RECAP")) · \(week.first.map { df("d MMM").string(from: $0.id) } ?? "") – \(df("d MMM yyyy").string(from: Date()))".uppercased())
            }
            HStack(alignment: .bottom, spacing: 70) {
                VStack(alignment: .leading, spacing: 10) {
                    cap(label.isEmpty ? L("API VALUE · 7 DAYS") : "\(L("API VALUE · 7 DAYS")) · \(label.uppercased())")
                    Text(money(cur)).font(jb(104, .heavy)).monospacedDigit().foregroundStyle(grad)
                        .shadow(color: Color(hex: 0x5EF2FF).opacity(0.5), radius: 24)
                    if let delta {
                        Text(L("%@%.0f%% vs last week", delta >= 0 ? "↑" : "↓", abs(delta)))
                            .font(jb(22, .semibold)).foregroundStyle(.white.opacity(0.6))
                    }
                }
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 22) {
                    ForEach(week) { d in
                        VStack(spacing: 10) {
                            Capsule().fill(LinearGradient(colors: [Color(hex: 0x9B6BFF), Color(hex: 0x5EF2FF)], startPoint: .bottom, endPoint: .top))
                                .frame(width: 50, height: max(8, 200 * d.cost / maxD))
                                .shadow(color: Color(hex: 0x9B6BFF).opacity(0.6), radius: 10)
                            Text(df("EEE").string(from: d.id).uppercased()).font(jb(14, .semibold)).foregroundStyle(.white.opacity(0.45))
                        }
                    }
                }
            }
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 14) {
                    cap(L("TOP PROJECTS"))
                    ForEach(u.weekProjects.prefix(3)) { r in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(r.id).lineLimit(1).foregroundStyle(.white.opacity(0.9))
                                Spacer()
                                Text(money(r.value)).foregroundStyle(.white.opacity(0.55))
                            }
                            .font(jb(20, .semibold))
                            Capsule().fill(grad).frame(width: max(6, 460 * r.value / maxP), height: 5)
                        }
                        .frame(width: 460)
                    }
                }
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 16) {
                    cap(L("THE WEEK"))
                    stat(L("STREAK"), L(streak == 1 ? "%d day" : "%d days", streak))
                    stat(L("ACTIVE DAYS"), "\(week.filter { $0.cost > 0 }.count)/7")
                    stat(L("TOKENS"), toks(u.weekTokens))
                    stat(L("TOP MODEL"), u.weekModels.first?.id ?? "-")
                }
            }
        }
        .padding(64)
        .frame(width: 1200, height: 675, alignment: .topLeading)
        .background(
            ZStack {
                Color.black
                RadialGradient(colors: [Color(hex: 0x9B6BFF).opacity(0.28), .clear], center: .topTrailing, startRadius: 0, endRadius: 700)
                RadialGradient(colors: [Color(hex: 0x5EF2FF).opacity(0.16), .clear], center: .bottomLeading, startRadius: 0, endRadius: 600)
            }
        )
        .environment(\.colorScheme, .dark)
    }
}

@MainActor
func exportRecap(_ u: Usage, label: String) {
    let r = ImageRenderer(content: RecapCard(u: u, label: label))
    r.scale = 2
    guard let cg = r.cgImage, let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]),
          let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd"
    let url = dir.appendingPathComponent("TokenWatch-recap-\(f.string(from: Date())).png")
    guard (try? png.write(to: url)) != nil else { return }
    NSWorkspace.shared.activateFileViewerSelecting([url])
}

/// Today's spend per hour beside a 30-day weekday × hour heatmap of when you work.
struct ActivityRow: View {
    let u: Usage

    var body: some View {
        let hourNow = Calendar.current.component(.hour, from: Date())
        let maxH = max(u.hours.max() ?? 0, 0.0001), maxHeat = max(u.heat.flatMap { $0 }.max() ?? 0, 0.0001)
        var cal = Calendar(identifier: .gregorian)
        let _ = cal.locale = uiLocale
        let days = Array(cal.veryShortWeekdaySymbols[1...] + cal.veryShortWeekdaySymbols[..<1]) // Monday first
        HStack(alignment: .top, spacing: 26) {
            VStack(alignment: .leading, spacing: 6) {
                caption(L("TODAY · BY HOUR"))
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(0..<24, id: \.self) { h in
                        let v = u.hours[h]
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(v > 0 ? AnyShapeStyle(LinearGradient(colors: [neon[1], neon[0]], startPoint: .bottom, endPoint: .top))
                                        : AnyShapeStyle(Color.primary.opacity(h > hourNow ? 0.04 : 0.09)))
                            .frame(height: max(3, 30 * v / maxH))
                            .overlay(alignment: .bottom) { if h == hourNow { Circle().fill(neon[0]).frame(width: 3, height: 3).offset(y: 6) } }
                            .shadow(color: v > 0 ? neon[1].opacity(0.4) : .clear, radius: 3)
                            .help(String(format: "%02d:00  %@", h, money(v)))
                    }
                }
                .frame(height: 30, alignment: .bottom)
                HStack { ForEach(["00", "06", "12", "18", "24"], id: \.self) { Text($0); if $0 != "24" { Spacer() } } }
                    .font(jb(8)).foregroundStyle(Color.primary.opacity(0.35)).padding(.top, 2)
            }
            .frame(width: 266)
            VStack(alignment: .leading, spacing: 6) {
                caption(L("WHEN YOU WORK · 30D"))
                HStack(alignment: .top, spacing: 5) {
                    VStack(spacing: 1.5) { ForEach(0..<7, id: \.self) { Text(days[$0]).frame(height: 5) } }
                        .font(jb(6, .bold)).foregroundStyle(Color.primary.opacity(0.35))
                    VStack(spacing: 1.5) {
                        ForEach(0..<7, id: \.self) { d in
                            HStack(spacing: 1.5) {
                                ForEach(0..<24, id: \.self) { h in
                                    let v = u.heat[d][h] / maxHeat
                                    RoundedRectangle(cornerRadius: 1).fill(v > 0 ? neon[1].opacity(0.15 + 0.85 * v) : Color.primary.opacity(0.05))
                                        .frame(height: 5)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

/// Header icon: dim at rest; on hover it lifts into a glass bubble with the neon gradient and a glow.
struct HeaderButton: View {
    @AppStorage("language") private var language = "system"
    let icon: String
    let help: String
    var tint: [Color] = neon
    var spinning = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            TimelineView(.animation(paused: !spinning)) { t in
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .rotationEffect(.degrees(spinning ? t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360 : 0))
            }
            .foregroundStyle(hover ? AnyShapeStyle(LinearGradient(colors: tint, startPoint: .topLeading, endPoint: .bottomTrailing))
                                   : AnyShapeStyle(Color.primary.opacity(0.5)))
            .frame(width: 26, height: 26)
            .background {
                if hover {
                    Circle().fill(tint[1].opacity(0.14))
                        .glass(Circle(), interactive: true)
                        .overlay(Circle().stroke(LinearGradient(colors: tint.map { $0.opacity(0.7) }, startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.75))
                        .shadow(color: tint[1].opacity(0.55), radius: 8)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .scaleEffect(hover ? 1.12 : 1)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(L(help))
        .onHover { h in withAnimation(.spring(response: 0.28, dampingFraction: 0.65)) { hover = h } }
    }
}

struct LiveBadge: View {
    @AppStorage("language") private var language = "system"
    let live: Live
    let currency: String // input only so a currency switch re-renders the badge

    var body: some View {
        HStack(spacing: 7) {
            TimelineView(.animation(paused: !live.active)) { t in
                Circle().fill(live.active ? neon[0] : Color.primary.opacity(0.3)).frame(width: 6, height: 6)
                    .shadow(color: neon[0].opacity(live.active ? 0.5 + 0.5 * sin(t.date.timeIntervalSinceReferenceDate * 4) : 0), radius: 4)
            }
            caption(L(live.active ? "LIVE" : "LAST SESSION"))
            Text(live.project).lineLimit(1).foregroundStyle(Color.primary.opacity(0.75)).frame(maxWidth: 130, alignment: .leading)
            Text(money(live.cost)).bold().monospacedDigit()
                .foregroundStyle(LinearGradient(colors: neon, startPoint: .leading, endPoint: .trailing))
                .contentTransition(.numericText(value: live.cost))
            Text(dur(Date().addingTimeInterval(-live.started.timeIntervalSinceNow))).foregroundStyle(Color.primary.opacity(0.45))
        }
        .font(jb(10.5))
        .fixedSize()
    }
}

/// Registers or removes the login item; returns a message to show when it did not work.
func setLaunchAtLogin(_ on: Bool) -> String? {
    do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() } catch { return error.localizedDescription }
    return SMAppService.mainApp.status == .requiresApproval ? L("Allow TokenWatch in System Settings › Login Items") : nil
}

extension View {
    /// Liquid Glass on macOS 26+, frosted material before that.
    @ViewBuilder
    func glass<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(macOS 26, *) {
            let g = tint.map { Glass.regular.tint($0) } ?? .regular
            glassEffect(interactive ? g.interactive() : g, in: shape)
        } else {
            background(tint?.opacity(0.2) ?? .clear, in: shape).background(.ultraThinMaterial, in: shape)
        }
    }
}

/// Desktop blur behind the whole settings window, under the titlebar too.
struct WindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .underWindowBackground
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// The window Finder opens: brand header, glass cards, sliding segmented controls.
struct SettingsWindowView: View {
    @ObservedObject var store: Store
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("display") private var display = "notch"
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var picker = false
    @AppStorage("language") private var language = "system"
    @AppStorage("alerts") private var alerts = true
    @AppStorage("hideInShares") private var hideInShares = true
    @AppStorage("activity") private var activity = true
    @AppStorage("hotkey") private var hotkey = true
    @AppStorage("respectFocus") private var respectFocus = true
    @State private var focusDenied = false
    @State private var blocked = false
    @State private var hookOn = false
    @State private var hookError: String?
    @Namespace private var ns

    let grad = LinearGradient(colors: neon, startPoint: .leading, endPoint: .trailing)
    var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
    let columnWidth: CGFloat = 470

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            header
            // two columns: the single column grew taller than a laptop screen
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 22) {
                    section(L("LOOK")) {
                        row(L("Appearance"), L("Follows macOS unless you pick one")) {
                            segmented("appearance", [("system", L("System")), ("light", L("Light")), ("dark", L("Dark"))], $appearance) { applyAppearance($0) }
                        }
                        Divider().opacity(0.4)
                        row(L("Language"), L("Follows macOS unless you pick one")) {
                            segmented("language", [("system", L("System")), ("en", "English"), ("bs", "Bosanski")], $language) { _ in appDelegate?.store.languageChanged() }
                        }
                        Divider().opacity(0.4)
                        row(L("Show in"), L(display == "menubar" ? "Menu bar icon, panel opens on click" : "Island around the notch, opens on hover")) {
                            segmented("display", [("notch", L("Notch")), ("menubar", L("Menu bar"))], $display) { _ in appDelegate?.applyDisplay() }
                        }
                        if display == "menubar" {
                            Button { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")!) } label: {
                                Label(L("Not showing? Allow TokenWatch in System Settings › Menu Bar"), systemImage: "arrow.up.forward.app")
                                    .font(jb(10.5)).foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        Divider().opacity(0.4)
                        row(L("Activity timeline"), L("Today by hour and a 30-day heatmap")) {
                            Toggle("", isOn: $activity).toggleStyle(NeonToggle()).labelsHidden()
                                .onChange(of: activity) { _, _ in appDelegate?.popover = nil } // popover is sized at creation
                        }
                    }
                    section(L("MONEY")) {
                        row(L("Currency"), store.currency == "USD" ? L("List API prices, no exchange rates fetched")
                            : fxCode == store.currency ? "1 USD = \(String(format: fxMul >= 10 ? "%.2f" : "%.4f", fxMul)) \(fxCode) · ECB \(store.fx?.day ?? "")"
                            : L("Fetching today's rates…")) {
                            Button { picker.toggle() } label: {
                                HStack(spacing: 7) {
                                    Text(flag(store.currency)).font(.system(size: 15))
                                    Text(store.currency).font(jb(12, .bold))
                                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                                        .rotationEffect(.degrees(picker ? 180 : 0))
                                }
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .glass(Capsule(), interactive: true)
                            .popover(isPresented: $picker, arrowEdge: .bottom) { CurrencyPicker(store: store) { picker = false } }
                        }
                        Divider().opacity(0.4)
                        row(L("Export CSV"), L("30 days by day, account, project and model")) {
                            PillButton(icon: "square.and.arrow.down", label: L("Export"), showsLabel: true) { Task { await store.exportCSV() } }
                        }
                    }
                }
                .frame(width: columnWidth)
                VStack(alignment: .leading, spacing: 22) {
                    section(L("SYSTEM")) {
                        row(L("Limit alerts"), alerts && blocked ? L("Blocked by macOS, allow in System Settings ↗") : L("Notify at 80% and 95%")) {
                            Toggle("", isOn: $alerts).toggleStyle(NeonToggle()).labelsHidden()
                                .onChange(of: alerts) { _, on in if on { Alerts.setUp() } }
                        }
                        .onTapGesture {
                            guard alerts && blocked else { return }
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")")!)
                        }
                        .task(id: alerts) { blocked = await Alerts.blocked() }
                        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { blocked = await Alerts.blocked() } }
                        Divider().opacity(0.4)
                        row(L("Ping when Claude needs you"), hookError ?? (hookOn ? L("Hook installed in %d profile(s)", store.accounts.filter(hookInstalled).count) : L("Adds a Notification hook to Claude Code"))) {
                            Toggle("", isOn: Binding(get: { hookOn }, set: { on in
                                hookError = store.accounts.compactMap { setHook($0, on) }.first
                                hookOn = store.accounts.contains(where: hookInstalled)
                            }))
                            .toggleStyle(NeonToggle()).labelsHidden()
                        }
                        .onAppear { hookOn = store.accounts.contains(where: hookInstalled) }
                        Divider().opacity(0.4)
                        row(L("Hide from screen sharing"), L("You see it, Teams, Zoom and recordings don't")) {
                            Toggle("", isOn: $hideInShares).toggleStyle(NeonToggle()).labelsHidden()
                                .onChange(of: hideInShares) { _, _ in appDelegate?.applyPrivacy() }
                        }
                        Divider().opacity(0.4)
                        row(L("Quiet during Focus"), respectFocus && focusDenied ? L("Allow Focus status in System Settings ↗") : L("No notch strips while Focus or Do Not Disturb is on")) {
                            Toggle("", isOn: $respectFocus).toggleStyle(NeonToggle()).labelsHidden()
                                .onChange(of: respectFocus) { _, on in
                                    if on { INFocusStatusCenter.default.requestAuthorization { st in DispatchQueue.main.async { focusDenied = st == .denied } } }
                                }
                        }
                        .onAppear { focusDenied = INFocusStatusCenter.default.authorizationStatus == .denied }
                        .onTapGesture {
                            guard respectFocus && focusDenied else { return }
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Focus")!)
                        }
                        Divider().opacity(0.4)
                        row(L("Keyboard shortcut"), L("⌥⌘T opens the panel and keeps it open")) {
                            Toggle("", isOn: $hotkey).toggleStyle(NeonToggle()).labelsHidden()
                                .onChange(of: hotkey) { _, on in setHotKey(on) }
                        }
                        Divider().opacity(0.4)
                        row(L("Launch at login"), loginError ?? L("Start quietly, no window")) {
                            Toggle("", isOn: Binding(get: { login }, set: { on in
                                loginError = setLaunchAtLogin(on)
                                login = SMAppService.mainApp.status == .enabled
                            }))
                            .toggleStyle(NeonToggle()).labelsHidden()
                        }
                    }
                }
                .frame(width: columnWidth)
            }
            HStack(spacing: 8) {
                Image(systemName: "lock.shield")
                Text(L("No accounts, no telemetry. Your data stays on this Mac."))
                Spacer()
                PillButton(icon: "sparkles", label: L("Welcome tour")) { appDelegate?.showOnboarding() }
                PillButton(icon: "power", label: L("Quit"), tint: palette(95)) { NSApp.terminate(nil) }
            }
            .font(jb(10.5)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 28).padding(.bottom, 24).padding(.top, 44)
        .frame(width: columnWidth * 2 + 20 + 56)
        .background {
            ZStack {
                WindowBlur()
                Circle().fill(neon[1].opacity(0.35)).frame(width: 340).blur(radius: 90).offset(x: 220, y: -200)
                Circle().fill(neon[0].opacity(0.22)).frame(width: 300).blur(radius: 90).offset(x: -230, y: 220)
            }
            .ignoresSafeArea()
        }
    }

    var header: some View {
        HStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                .shadow(color: neon[1].opacity(0.45), radius: 14, y: 4)
            VStack(alignment: .leading, spacing: 5) {
                Text("TOKENWATCH").font(jb(20, .heavy)).tracking(5).foregroundStyle(grad)
                Text(L("Claude limits and spend, living in your notch")).font(jb(11)).foregroundStyle(.secondary)
            }
            Spacer()
            Text("v\(version)").font(jb(10.5, .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.vertical, 5).glass(Capsule())
        }
    }

    func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            caption(title).padding(.leading, 6)
            VStack(alignment: .leading, spacing: 12) { content() }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glass(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    func row<C: View>(_ title: String, _ subtitle: String, @ViewBuilder _ control: () -> C) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(jb(13, .semibold))
                Text(subtitle).font(jb(10.5)).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            control()
        }
    }

    /// Glass track with a neon thumb that slides between options.
    func segmented(_ id: String, _ options: [(String, String)], _ sel: Binding<String>, onPick: @escaping (String) -> Void) -> some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, label in
                let on = sel.wrappedValue == value
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { sel.wrappedValue = value }
                    onPick(value)
                } label: {
                    Text(label).font(jb(11.5, on ? .bold : .medium)).lineLimit(1).fixedSize()
                        .foregroundStyle(on ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background {
                            if on {
                                Capsule().fill(LinearGradient(colors: neon.map { $0.opacity(0.45) }, startPoint: .leading, endPoint: .trailing))
                                    .overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 0.5))
                                    .shadow(color: neon[1].opacity(0.4), radius: 6)
                                    .matchedGeometryEffect(id: id, in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .glass(Capsule())
    }
}

/// Terminal-style snippet: title bar, highlighted lines, copy button that flips to a check for a moment.
struct CodeBlock: View {
    let title: String
    let copy: String
    let lines: [Text]
    @State private var copied = false
    @State private var hover = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                ForEach([Color(hex: 0xFF5F57), Color(hex: 0xFEBC2E), Color(hex: 0x28C840)], id: \.self) { Circle().fill($0.opacity(0.85)).frame(width: 7, height: 7) }
                Text(title).font(jb(9.5, .semibold)).foregroundStyle(Color.primary.opacity(0.45)).padding(.leading, 6)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(copy, forType: .string)
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { copied = true }
                    Task { try? await Task.sleep(for: .seconds(1.5)); withAnimation { copied = false } }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 10, weight: .bold))
                            .contentTransition(.symbolEffect(.replace))
                        Text(copied ? L("Copied") : L("Copy")).font(jb(10, .semibold))
                    }
                    .foregroundStyle(copied || hover ? AnyShapeStyle(LinearGradient(colors: neon, startPoint: .leading, endPoint: .trailing))
                                                     : AnyShapeStyle(Color.primary.opacity(0.6)))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Capsule().fill(Color.primary.opacity(hover ? 0.1 : 0.05)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Color.primary.opacity(0.04))
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(lines.indices, id: \.self) { i in
                    HStack(spacing: 10) {
                        Text(i == 0 ? "$" : " ").foregroundStyle(Color.primary.opacity(0.25))
                        lines[i].lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            .font(jb(10.5))
            .textSelection(.enabled)
            .padding(.horizontal, 12).padding(.vertical, 10)
        }
        .background(shape.fill(Color(light: 0xF4F4F7, dark: 0x0B0B12).opacity(0.75)))
        .overlay(shape.stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
        .clipShape(shape)
    }
}

/// First-launch tour: what TokenWatch is, which accounts it found, and the few things worth switching on.
struct OnboardingView: View {
    @ObservedObject var store: Store
    @AppStorage("language") private var language = "system"
    @State private var step = 0
    @State private var notif: Bool? // nil = not asked yet in this tour
    @State private var hookOn = false
    @State private var login = SMAppService.mainApp.status == .enabled
    let grad = LinearGradient(colors: neon, startPoint: .leading, endPoint: .trailing)
    let alias = "alias claude-work='CLAUDE_CONFIG_DIR=~/.claude-work claude'"

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                    .shadow(color: neon[1].opacity(0.45), radius: 12, y: 4)
                VStack(alignment: .leading, spacing: 4) {
                    Text("TOKENWATCH").font(jb(18, .heavy)).tracking(5).foregroundStyle(grad)
                    Text(L("Step %d of 3", step + 1)).font(jb(10.5)).foregroundStyle(.secondary)
                }
            }
            Group {
                switch step {
                case 0: welcome
                case 1: accounts
                default: extras
                }
            }
            .frame(maxWidth: .infinity, minHeight: 250, alignment: .topLeading)
            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 30)), removal: .opacity.combined(with: .offset(x: -30))))
            .id(step)
            HStack {
                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { i in
                        Capsule().fill(i == step ? AnyShapeStyle(grad) : AnyShapeStyle(Color.primary.opacity(0.2)))
                            .frame(width: i == step ? 22 : 7, height: 7)
                    }
                }
                Spacer()
                if step > 0 { Button(L("Back")) { go(-1) }.font(jb(11.5, .semibold)).modifier(GlassButton()) }
                Button(step < 2 ? L("Next") : L("Start")) { step < 2 ? go(1) : appDelegate?.finishOnboarding() }
                    .font(jb(11.5, .bold)).modifier(GlassButton()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 28).padding(.bottom, 24).padding(.top, 44)
        .frame(width: 560)
        .background {
            ZStack {
                WindowBlur()
                Circle().fill(neon[1].opacity(0.35)).frame(width: 340).blur(radius: 90).offset(x: 220, y: -200)
                Circle().fill(neon[0].opacity(0.22)).frame(width: 300).blur(radius: 90).offset(x: -230, y: 220)
            }
            .ignoresSafeArea()
        }
        .task {
            hookOn = store.accounts.contains(where: hookInstalled)
            if await Alerts.blocked() { notif = false }
        }
    }

    func go(_ d: Int) { withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { step += d } }

    func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) { c() }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .glass(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    func tip(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(grad).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(jb(13, .semibold))
                Text(text).font(jb(10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Your Claude limits, in the notch.")).font(jb(17, .bold))
            card {
                tip("cursorarrow.motionlines", L("Hover the notch"), L("The island opens below the menu bar. Move away and it tucks back in."))
                tip("command", L("⌥⌘T keeps it open"), L("Press again, or move the mouse in and out, to close it."))
                tip("bolt.horizontal.circle", L("Live, local, private"), L("Limits come from Anthropic, costs from your local Claude Code logs. Nothing else leaves your Mac."))
            }
        }
    }

    var accounts: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Accounts found")).font(jb(17, .bold))
            card {
                if store.accounts.isEmpty {
                    tip("exclamationmark.triangle", L("No Claude Code login yet"), L("Run claude and /login, TokenWatch picks it up within a minute."))
                }
                ForEach(store.accounts) { a in
                    HStack(spacing: 10) {
                        Image(systemName: "person.crop.circle.fill").font(.system(size: 18)).foregroundStyle(grad)
                        Text(a.name).font(jb(13, .semibold))
                        if !a.plan.isEmpty { Text(a.plan).font(jb(10.5, .semibold)).padding(.horizontal, 8).padding(.vertical, 3).glass(Capsule()) }
                        Spacer()
                        Text(a.dir.map { "~/" + $0.lastPathComponent } ?? "").font(jb(10.5)).foregroundStyle(.secondary)
                    }
                }
            }
            card {
                tip("plus.circle", L("More accounts?"), L("Each one is a Claude Code profile. Log in once with it and it shows up as a tab:"))
                CodeBlock(title: "zsh · ~/.zshrc", copy: alias, lines: [
                    Text("alias ").foregroundStyle(neon[1]) + Text("claude-work").foregroundStyle(neon[0])
                        + Text("=").foregroundStyle(Color.primary.opacity(0.6))
                        + Text("'CLAUDE_CONFIG_DIR=~/.claude-work claude'").foregroundStyle(Color(light: 0xB45309, dark: 0xFFB13D)),
                    Text(L("# then run claude-work and /login once")).foregroundStyle(Color.primary.opacity(0.4)),
                ])
            }
        }
    }

    var extras: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("A few extras")).font(jb(17, .bold))
            card {
                HStack {
                    tip("bell.badge", L("Limit alerts"), notif == false ? L("Blocked by macOS, allow in System Settings ↗") : L("Notify at 80% and 95%"))
                    Spacer()
                    if notif == true {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(grad)
                    } else {
                        Button(notif == false ? L("Open") : L("Allow")) {
                            if notif == false {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")")!)
                            } else {
                                Task { notif = await Alerts.request() }
                            }
                        }
                        .font(jb(10.5, .semibold)).modifier(GlassButton())
                    }
                }
                Divider().opacity(0.4)
                HStack {
                    tip("hand.raised", L("Ping when Claude needs you"), L("Adds a Notification hook to Claude Code"))
                    Spacer()
                    Toggle("", isOn: Binding(get: { hookOn }, set: { on in
                        _ = store.accounts.compactMap { setHook($0, on) }
                        hookOn = store.accounts.contains(where: hookInstalled)
                    })).toggleStyle(NeonToggle()).labelsHidden()
                }
                Divider().opacity(0.4)
                HStack {
                    tip("power", L("Launch at login"), L("Start quietly, no window"))
                    Spacer()
                    Toggle("", isOn: Binding(get: { login }, set: { on in
                        _ = setLaunchAtLogin(on)
                        login = SMAppService.mainApp.status == .enabled
                    })).toggleStyle(NeonToggle()).labelsHidden()
                }
            }
            Text(L("Everything here lives in Settings too: open TokenWatch from Finder.")).font(jb(10.5)).foregroundStyle(.secondary)
        }
    }
}

/// Grouped tiles instead of a long native menu: flag, code, full name, neon outline on the current one.
struct CurrencyPicker: View {
    @ObservedObject var store: Store
    @AppStorage("language") private var language = "system"
    let close: () -> Void
    @State private var hover: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(currencyGroups, id: \.0) { group, items in
                VStack(alignment: .leading, spacing: 8) {
                    caption(L(group)).padding(.leading, 2)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                        ForEach(items, id: \.code) { tile($0.code, $0.flag, $0.name) }
                    }
                }
            }
            Text(L("ECB reference rates · BAM pegged to EUR · RSD, MKD, ALL: open.er-api.com"))
                .font(jb(9.5)).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 520)
    }

    func tile(_ code: String, _ flag: String, _ name: String) -> some View {
        let on = store.currency == code
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button {
            store.setCurrency(code)
            close()
        } label: {
            HStack(spacing: 9) {
                Text(flag).font(.system(size: 20))
                VStack(alignment: .leading, spacing: 2) {
                    Text(code).font(jb(12.5, .bold))
                    Text(L(name)).font(jb(9)).foregroundStyle(Color.primary.opacity(on ? 0.75 : 0.5)).lineLimit(1)
                }
                Spacer(minLength: 0)
                if on { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(neon[0]) }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(shape.fill(on ? AnyShapeStyle(LinearGradient(colors: neon.map { $0.opacity(0.28) }, startPoint: .leading, endPoint: .trailing))
                                       : AnyShapeStyle(Color.primary.opacity(hover == code ? 0.10 : 0.04))))
            .overlay(shape.stroke(on ? AnyShapeStyle(LinearGradient(colors: neon, startPoint: .leading, endPoint: .trailing))
                                     : AnyShapeStyle(Color.primary.opacity(0.08)), lineWidth: on ? 1 : 0.5))
            .shadow(color: on ? neon[1].opacity(0.35) : .clear, radius: 8)
            .contentShape(shape)
            .animation(.easeOut(duration: 0.12), value: hover)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 ? code : (hover == code ? nil : hover) }
    }
}

/// Brand switch: neon gradient track with glow when on, quiet glass when off, spring knob.
struct NeonToggle: ToggleStyle {
    func makeBody(configuration c: Configuration) -> some View {
        let on = c.isOn
        ZStack(alignment: on ? .trailing : .leading) {
            Capsule().fill(Color.primary.opacity(0.06)).glass(Capsule())
            Capsule().fill(LinearGradient(colors: neon, startPoint: .leading, endPoint: .trailing))
                .overlay(Capsule().stroke(.white.opacity(0.35), lineWidth: 0.75))
                .shadow(color: neon[1].opacity(0.55), radius: 8)
                .opacity(on ? 1 : 0)
            Circle()
                .fill(LinearGradient(colors: [.white, Color(white: 0.9)], startPoint: .top, endPoint: .bottom))
                .overlay {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(LinearGradient(colors: neon.reversed(), startPoint: .topLeading, endPoint: .bottomTrailing))
                        .opacity(on ? 1 : 0).scaleEffect(on ? 1 : 0.4)
                }
                .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                .shadow(color: on ? neon[0].opacity(0.6) : .clear, radius: 6)
                .padding(3)
        }
        .frame(width: 48, height: 28)
        .contentShape(Capsule())
        .onTapGesture { withAnimation(.spring(response: 0.32, dampingFraction: 0.68)) { c.isOn.toggle() } }
        .accessibilityRepresentation { Toggle(isOn: c.$isOn) { c.label } }
    }
}

/// Glass capsule button. Icon-only by default: on hover the label slides out next to the icon,
/// the icon picks up the neon gradient and the capsule glows. `showsLabel` keeps the label visible.
struct PillButton: View {
    let icon: String
    let label: String
    var tint: [Color] = neon
    var showsLabel = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let open = hover || showsLabel
        let grad = LinearGradient(colors: tint, startPoint: .leading, endPoint: .trailing)
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                if open {
                    Text(label).font(jb(11, .semibold)).lineLimit(1).fixedSize()
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                }
            }
            .foregroundStyle(hover ? AnyShapeStyle(grad) : AnyShapeStyle(Color.primary.opacity(0.75)))
            .padding(.horizontal, open ? 13 : 0)
            .frame(minWidth: 32, minHeight: 32)
            .background(Capsule().fill(tint[1].opacity(hover ? 0.16 : 0)))
            .glass(Capsule(), interactive: true)
            .overlay(Capsule().stroke(LinearGradient(colors: tint.map { $0.opacity(hover ? 0.7 : 0) }, startPoint: .leading, endPoint: .trailing), lineWidth: 0.75))
            .shadow(color: tint[1].opacity(hover ? 0.45 : 0), radius: 8)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(label)
        .onHover { h in withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { hover = h } }
    }
}

struct GlassButton: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) { content.buttonStyle(.glass) } else { content.buttonStyle(.bordered) }
    }
}

struct ExpandedView: View {
    @ObservedObject var store: Store
    @State private var shown = false
    @State private var tab: String? // account id or "all"; nil = riskiest account
    @AppStorage("language") private var language = "system"
    @AppStorage("activity") private var activity = true

    var body: some View {
        let sel = tab ?? store.worst?.id ?? "all"
        // "all" shows the riskiest account's rings with everyone's cost
        let claude = store.providers[sel == "all" ? store.worst?.id ?? "" : sel]
        let u = store.usages[sel] ?? Usage()
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 0) {
                Text("TOKENWATCH").font(jb(10, .bold)).tracking(3)
                    .foregroundStyle(LinearGradient(colors: neon, startPoint: .leading, endPoint: .trailing))
                if store.accounts.count > 1 {
                    HStack(spacing: 14) {
                        ForEach(store.accounts) { a in
                            choice(a.plan.isEmpty ? a.name : "\(a.name)·\(a.plan)", sel == a.id, size: 10.5) { tab = a.id }
                        }
                        choice(L("all"), sel == "all", size: 10.5) { tab = "all" }
                    }
                    .padding(.leading, 18)
                }
                Spacer()
                Text(claude?.note ?? claude?.updated.map(ago) ?? L("offline")).font(jb(10))
                HStack(spacing: 4) {
                    HeaderButton(icon: "arrow.clockwise", help: "Refresh now", spinning: store.scanning) {
                        Task { await store.refreshLimits(force: true); await store.refreshUsage() }
                    }
                    HeaderButton(icon: "square.and.arrow.up", help: "Save weekly recap PNG to Downloads") {
                        exportRecap(u, label: sel == "all" ? "all accounts" : store.accounts.count > 1 ? store.accounts.first { $0.id == sel }?.name ?? "" : "")
                    }
                    HeaderButton(icon: "gearshape", help: "Settings") { appDelegate?.openSettingsFromPanel() }
                    HeaderButton(icon: "power", help: "Quit TokenWatch", tint: palette(95)) { NSApp.terminate(nil) }
                }
                .padding(.leading, 8)
            }
            .font(jb(11, .semibold))
            .foregroundStyle(Color.primary.opacity(0.5))

            Group {
                HStack(alignment: .top, spacing: 26) {
                    gauge(claude)
                    cost(u)
                    projects(u)
                }
                if activity { ActivityRow(u: u).frame(height: activityHeight - 16) }

                HStack(spacing: 10) {
                    if let l = store.live {
                        LiveBadge(live: l, currency: fxCode)
                        Spacer(minLength: 14)
                    }
                    caption(L("MODELS · 30D"))
                    Text(u.models.prefix(store.live == nil ? 3 : 2).map { "\($0.id) \(money($0.value))" }.joined(separator: "  ·  "))
                        .lineLimit(1)
                        .foregroundStyle(Color.primary.opacity(0.55))
                    Spacer()
                }
                .font(jb(10.5))
            }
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
                        Text(w.map { "\(Int($0.effective.rounded()))" } ?? "--").font(jb(30, .heavy)).foregroundStyle(Color.primary)
                        Text("%").font(jb(13, .bold)).foregroundStyle(Color.primary.opacity(0.5))
                    }
                    caption(L(w == nil ? "SYNCING" : "WEEK"))
                }
            }
            .frame(width: 168, height: 168)
            VStack(alignment: .leading, spacing: 4) {
                if let s { legend(L("5H"), s) }
                if let w { legend(lang == "bs" ? "SED" : "WEEK", w) } // "SEDMICA" would truncate the reset time
                if let w { forecast(w) }
            }
            .font(jb(10.5))
        }
        .frame(width: 172, alignment: .leading)
    }

    func legend(_ name: String, _ l: Limit) -> some View {
        HStack(spacing: 6) {
            Text("\(name) \(Int(l.effective.rounded()))%").bold().foregroundStyle(palette(sev(l))[0])
            Text(l.resetsAt < Date() ? L("reset") : l.windowMin > 300 ? L("resets %@", clock(l.resetsAt)) : L("resets in %@", dur(l.resetsAt)))
                .foregroundStyle(Color.primary.opacity(0.45))
        }
    }

    func forecast(_ l: Limit) -> some View {
        let (text, col): (String, Color) = {
            if l.resetsAt < Date() || l.elapsedFrac < 0.1 { return (L("pace: warming up"), Color.primary.opacity(0.4)) }
            if let hit = l.hitDate { return (L("limit hit %@", clock(hit)), palette(95)[0]) }
            return (L("~%d%% by reset", Int(l.projected.rounded())), Color.primary.opacity(0.55))
        }()
        return Text(text).bold().foregroundStyle(col)
    }

    func cost(_ u: Usage) -> some View {
        let maxV = max(u.days.map(\.cost).max() ?? 1, 0.01)
        return VStack(alignment: .leading, spacing: 6) {
            caption(L("API VALUE · TODAY"))
            if u.days.isEmpty {
                HStack(spacing: 10) {
                    Spinner(size: 22, width: 3)
                    caption(L("SCANNING LOGS"))
                }
                .frame(height: 40)
            } else {
                Text(money(u.today))
                    .font(jb(30, .heavy)).monospacedDigit()
                    .foregroundStyle(LinearGradient(colors: neon, startPoint: .leading, endPoint: .trailing))
                    .shadow(color: neon[0].opacity(0.45), radius: 10)
            }
            ViewThatFits { // long currencies (RSD, HUF) stack instead of truncating
                HStack(spacing: 16) { mini("7D", u.week); mini("30D", u.month) }
                VStack(alignment: .leading, spacing: 3) { mini("7D", u.week); mini("30D", u.month) }
            }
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
            caption(L("LAST 14 DAYS"))
        }
        .frame(width: 168, alignment: .leading)
    }

    func mini(_ label: String, _ v: Double) -> some View {
        HStack(spacing: 5) {
            caption(label)
            Text(money(v)).font(jb(12, .semibold)).monospacedDigit().foregroundStyle(Color.primary.opacity(0.85))
        }
    }

    func projects(_ u: Usage) -> some View {
        let top = Array(u.projects.prefix(5)), maxV = max(top.first?.value ?? 1, 0.0001)
        return VStack(alignment: .leading, spacing: 9) {
            caption(L("PROJECTS · 30D"))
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
                        Text(r.id).lineLimit(1).foregroundStyle(Color.primary.opacity(0.88))
                        Spacer()
                        Text(money(r.value)).monospacedDigit().foregroundStyle(Color.primary.opacity(0.5))
                    }
                    .font(jb(11.5, .medium))
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.06))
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
