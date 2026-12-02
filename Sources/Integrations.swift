import AppIntents
import SwiftUI
import UserNotifications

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
