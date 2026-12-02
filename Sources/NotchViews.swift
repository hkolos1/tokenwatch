import Charts
import SwiftUI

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
            // Low Power Mode: no breathing, only the alarm pulse
            TimelineView(.animation(paused: e || (alarm < 70 && (!working || store.slow > 1) && !needsYou))) { t in
                let now = t.date.timeIntervalSinceReferenceDate
                let pulse = 0.5 + 0.5 * sin(now * 2.2), breath = 0.5 + 0.5 * sin(now * 1.3)
                // alarm pulse beats the calmer breathing while an agent works
                let o = e ? 0.45 : alarm >= 70 || needsYou ? 0.3 + 0.7 * pulse : working ? 0.35 + 0.5 * breath : 0.55
                // collapsed stays solid black to melt into the hardware notch; open, it turns to tinted glass
                ZStack {
                    shape.fill(.black).opacity(e ? 0 : 1)
                    if e {
                        Color.clear.glass(shape, tint: islandFill.opacity(0.45))
                        // light glass over a dark window turns grey and washes out the neon; a milky layer keeps contrast
                        if scheme == .light { shape.fill(islandFill.opacity(0.78)) }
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
            if live.expired && live.recache >= 0.05 {
                Text(L("cache expired · next ≈ %@", money(live.recache))).foregroundStyle(palette(70)[0])
                    .help(L("Idle past the prompt cache lifetime: the next reply re-writes the whole context. /compact or a new session is cheaper for a long one."))
            }
        }
        .font(jb(10.5))
        .fixedSize()
    }
}

struct ExpandedView: View {
    @ObservedObject var store: Store
    @State private var shown = false
    @State private var tab: String? // account id or "all"; nil = riskiest account
    @AppStorage("language") private var language = "system"
    @AppStorage("activity") private var activity = true
    @AppStorage("standup") private var standup = true
    @State private var copiedStandup = false

    var body: some View {
        let sel = tab ?? store.worst?.id ?? "all"
        // "all" shows the riskiest account's rings with everyone's cost
        let claude = store.providers[sel == "all" ? store.worst?.id ?? "" : sel]
        let u = store.usages[sel] ?? Usage()
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 0) {
                Text("TOKENWATCH").font(jb(10, .bold)).tracking(3)
                    .foregroundStyle(LinearGradient(colors: neon, startPoint: .leading, endPoint: .trailing))
                let st = store.streak
                if st.current >= 2 {
                    HStack(spacing: 3) {
                        Image(systemName: "flame.fill").font(.system(size: 10, weight: .bold))
                        Text("\(st.current)").font(jb(10.5, .bold))
                    }
                    .foregroundStyle(LinearGradient(colors: gold, startPoint: .top, endPoint: .bottom))
                    .shadow(color: gold[1].opacity(0.5), radius: 4)
                    .padding(.leading, 10)
                    .help(L("%d-day streak · longest %d", st.current, st.longest))
                }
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
                    if standup, let line = standupLine(u, weekly: claude?.limits.first { $0.name == "Weekly" }) {
                        HeaderButton(icon: copiedStandup ? "checkmark" : "text.bubble", help: "Copy standup line") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(line, forType: .string)
                            copiedStandup = true
                            Task { try? await Task.sleep(for: .seconds(1.5)); copiedStandup = false }
                        }
                    }
                    if let year = wrappedYear(), store.historyReady {
                        HeaderButton(icon: "gift.fill", help: "Your year in review", tint: gold) { exportWrapped(store, year: year) }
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
