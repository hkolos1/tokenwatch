import CryptoKit
import Foundation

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
