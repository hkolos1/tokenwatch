import SwiftUI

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
