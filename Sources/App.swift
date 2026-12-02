import Carbon.HIToolbox
import ImageIO
import Intents
import ServiceManagement
import SwiftUI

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
        w.setContentSize(hc.view.fittingSize) // real size before centring; it was still 0×0 and grew from that corner
        return w
    }

    /// Dead centre of the screen under the mouse (NSWindow.center() sits a third from the top instead).
    func present(_ w: NSWindow?) {
        guard let w else { return }
        if !w.isVisible {
            let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
            if let v = screen?.visibleFrame {
                w.setFrameOrigin(NSPoint(x: (v.midX - w.frame.width / 2).rounded(), y: (v.midY - w.frame.height / 2).rounded()))
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func showSettings() {
        if settingsWindow == nil { settingsWindow = glassWindow("TokenWatch Settings", SettingsWindowView(store: store)) }
        present(settingsWindow)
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
        present(onboardingWindow)
    }

    func finishOnboarding() {
        UserDefaults.standard.set(true, forKey: "onboarded")
        onboardingWindow?.close()
        onboardingWindow = nil
        if !menuBar { store.show(Peek(icon: "sparkles", text: L("TokenWatch lives here · hover to open"), tint: neon), seconds: 5) }
    }

    /// tokenwatch://attention?project=<name>, sent by the Claude Code Notification hook.
    func application(_ app: NSApplication, open urls: [URL]) {
        // tokenwatch://toggle opens / closes the panel, same as ⌥⌘T (Raycast, Shortcuts, scripts)
        if urls.contains(where: { $0.scheme == "tokenwatch" && $0.host == "toggle" }) { togglePin() }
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
        if CommandLine.arguments.contains("--wrapped") { // debug: write the Wrapped card once history is in, then quit
            Task {
                while !store.historyReady { try? await Task.sleep(for: .seconds(0.5)) }
                exportWrapped(store, year: wrappedYear() ?? Calendar.current.component(.year, from: Date()))
                NSApp.terminate(nil)
            }
            return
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
            print("live \(l.project) \(money(l.cost)) since \(clock(l.started)) active \(l.active) done \(l.done) turn \(money(l.turnCost)) \(Int(l.last.timeIntervalSince(l.turnStart)))s expired \(l.expired) recache \(money(l.recache))")
        }
        print("scan \(String(format: "%.1f", -t0.timeIntervalSinceNow))s  \(accounts.count) account(s)")
        let days = await scanner.dayStats(accounts, since: nil) // from the logs only; --dump never touches history.json
        let st = streaks(Dictionary(days.map { ($0.day, $0) }) { a, _ in a })
        print("streak current \(st.current) longest \(st.longest)")
        for a in accounts + [Account(id: "all", name: "ALL", plan: "", dir: nil)] {
            let u = all[a.id] ?? Usage()
            print("[\(a.name)] \(a.plan)  \(a.dir?.path ?? (a.id == "all" ? "" : "no config dir found"))  \(a.id)")
            print("  today \(money(u.today))  7d \(money(u.week))  30d \(money(u.month))")
            u.projects.prefix(3).forEach { print("  proj30 \($0.id) \(money($0.value))") }
            if let line = standupLine(u, weekly: nil) { print("  standup \(line)") }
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
