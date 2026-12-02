import SwiftUI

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

/// One line for a standup in Slack or Teams, about the last day with any Claude Code spend.
func standupLine(_ u: Usage, weekly: Limit?) -> String? {
    guard let day = u.lastDay else { return nil }
    let cal = Calendar.current
    let when: String
    if cal.isDateInYesterday(day) {
        when = L("Yesterday")
    } else {
        let f = DateFormatter()
        f.locale = uiLocale
        f.dateFormat = "EEEE"
        when = f.string(from: day).capitalized
    }
    let top = u.lastDayProjects.prefix(2).map(\.id).joined(separator: ", ") + (u.lastDayProjects.count > 2 ? " (+\(u.lastDayProjects.count - 2))" : "")
    var s = L("%@ with Claude Code: %@ on %@, %@ API value", when, sessions(u.lastDaySessions), top, money(u.lastDayCost))
    if let w = weekly { s += L(", weekly limit at %d%%", Int(w.effective.rounded())) }
    return s + "."
}

/// "1 session" / "3 sessions"; Bosnian has three forms (1 sesija, 2–4 sesije, 5+ sesija, but 11–14 sesija).
func sessions(_ n: Int) -> String {
    guard lang == "bs" else { return "\(n) session\(n == 1 ? "" : "s")" }
    let d = n % 10, h = n % 100
    return "\(n) " + (d == 1 && h != 11 ? "sesija" : (2...4).contains(d) && !(12...14).contains(h) ? "sesije" : "sesija")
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
