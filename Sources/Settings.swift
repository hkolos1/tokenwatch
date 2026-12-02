import Intents
import ServiceManagement
import SwiftUI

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
    @AppStorage("standup") private var standup = true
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
                        Divider().opacity(0.4)
                        row(L("Standup line"), L("Panel button that copies yesterday's summary")) {
                            Toggle("", isOn: $standup).toggleStyle(NeonToggle()).labelsHidden()
                        }
                    }
                    section(L("SPEND & SHARING")) {
                        // the code leads the subtitle, so the icon-only button can stay a flag
                        row(L("Currency"), store.currency + " · " + (store.currency == "USD" ? L("List API prices, no exchange rates fetched")
                            : fxCode == store.currency ? "1 USD = \(String(format: fxMul >= 10 ? "%.2f" : "%.4f", fxMul)) · ECB \(store.fx?.day ?? "")"
                            : L("Fetching today's rates…"))) {
                            PillButton(icon: "", emoji: flag(store.currency), label: store.currency + " ▾") { picker.toggle() }
                                .popover(isPresented: $picker, arrowEdge: .bottom) { CurrencyPicker(store: store) { picker = false } }
                        }
                        Divider().opacity(0.4)
                        row(L("Export CSV"), L("30 days by day, account, project and model")) {
                            PillButton(icon: "square.and.arrow.down", label: L("Export")) { Task { await store.exportCSV() } }
                        }
                        Divider().opacity(0.4)
                        row(L("Year in review"), L("Wrapped card with streaks and %d/%d achievements", (store.demoUnlocked ?? Set(UserDefaults.standard.stringArray(forKey: "achievements") ?? [])).count, achievements.count)) {
                            PillButton(icon: "gift.fill", label: L("Create"), tint: gold) {
                                exportWrapped(store, year: wrappedYear() ?? Calendar.current.component(.year, from: Date()))
                            }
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
            VersionBadge(version: version)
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
    func makeBody(configuration c: Configuration) -> some View { NeonSwitch(c: c) }
}

/// The switch itself. Animates on the value, not on the tap, because most toggles are bound to
/// @AppStorage, whose writes land outside any withAnimation transaction.
private struct NeonSwitch: View {
    let c: ToggleStyleConfiguration
    @State private var pressed = false

    var body: some View {
        let on = c.isOn
        ZStack {
            Capsule().fill(Color.primary.opacity(0.06)).glass(Capsule())
            Capsule().fill(LinearGradient(colors: neon, startPoint: .leading, endPoint: .trailing))
                .overlay(Capsule().stroke(.white.opacity(0.3), lineWidth: 0.75))
                .shadow(color: neon[1].opacity(on ? 0.35 : 0), radius: 5)
                .opacity(on ? 1 : 0)
            Capsule()
                .fill(LinearGradient(colors: [.white, Color(white: 0.9)], startPoint: .top, endPoint: .bottom))
                .overlay {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(LinearGradient(colors: neon.reversed(), startPoint: .topLeading, endPoint: .bottomTrailing))
                        .opacity(on ? 1 : 0).scaleEffect(on ? 1 : 0.3)
                }
                .frame(width: pressed ? 27 : 22, height: 22) // knob stretches a little while pressed, like the system switch
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                .offset(x: on ? 10 - (pressed ? 2.5 : 0) : -10 + (pressed ? 2.5 : 0))
        }
        .frame(width: 48, height: 28)
        .contentShape(Capsule())
        .animation(.spring(response: 0.38, dampingFraction: 0.78), value: on)
        .animation(.easeOut(duration: 0.15), value: pressed)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in pressed = true }
            .onEnded { _ in pressed = false; c.isOn.toggle() })
        .accessibilityRepresentation { Toggle(isOn: c.$isOn) { c.label } }
    }
}

/// Header version tag: sparkle and version in the neon gradient on glass. Hover reveals the build
/// date, click opens the project page.
struct VersionBadge: View {
    let version: String
    @State private var hover = false

    var built: String {
        let d = Bundle.main.executableURL.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate } ?? Date()
        let f = DateFormatter()
        f.locale = uiLocale
        f.dateFormat = "d MMM"
        return f.string(from: d)
    }

    var body: some View {
        let grad = LinearGradient(colors: neon, startPoint: .leading, endPoint: .trailing)
        Button { NSWorkspace.shared.open(URL(string: "https://github.com/hkolos1/tokenwatch")!) } label: {
            HStack(spacing: 6) {
                Image(systemName: "sparkle").font(.system(size: 10, weight: .bold))
                    .rotationEffect(.degrees(hover ? 90 : 0))
                Text("v\(version)").font(jb(11.5, .bold))
                if hover {
                    Text("· \(built)").font(jb(10.5, .medium)).foregroundStyle(Color.primary.opacity(0.55))
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                }
            }
            .foregroundStyle(grad)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(neon[1].opacity(hover ? 0.18 : 0.1)))
            .glass(Capsule(), interactive: true)
            .overlay(Capsule().stroke(LinearGradient(colors: neon.map { $0.opacity(hover ? 0.8 : 0.45) }, startPoint: .leading, endPoint: .trailing), lineWidth: 0.75))
            .shadow(color: neon[1].opacity(hover ? 0.5 : 0.25), radius: hover ? 9 : 5)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(L("TokenWatch %@ · built %@ · open the project page", version, built))
        .onHover { h in withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { hover = h } }
    }
}

/// Glass capsule button. Icon-only by default: on hover the label slides out next to the icon,
/// the icon picks up the neon gradient and the capsule glows. `showsLabel` keeps the label visible.
struct PillButton: View {
    let icon: String
    var emoji: String? = nil // shown instead of the SF Symbol, e.g. a currency flag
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
                if let emoji { Text(emoji).font(.system(size: 15)) } else { Image(systemName: icon).font(.system(size: 12, weight: .semibold)) }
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
