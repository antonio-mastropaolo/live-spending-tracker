import AppKit
import Foundation

// MARK: - Models

/// One Claude/OpenAI login identity from Session Manager — **email is the display identity**.
struct SubscriptionAccount: Identifiable, Hashable {
    /// Stable id, e.g. `claude:org:uuid` from Session Manager `accountId`.
    let id: String
    /// Primary identity for the Hub. Never org name.
    var email: String
    var plan: String
    var domain: String
    var smSessionId: String
    var colorIndex: Int

    var monogram: String {
        let local = email.split(separator: "@").first.map(String.init) ?? "?"
        return local.first.map { String($0).uppercased() } ?? "?"
    }

    var isGmail: Bool {
        let e = email.lowercased()
        return e.hasSuffix("@gmail.com") || e.hasSuffix("@googlemail.com")
    }
}

/// Aggregated spend for one subscription email (proxy keys bound to it).
struct SubscriptionRollup: Identifiable {
    var id: String { account.id }
    let account: SubscriptionAccount
    let keys: [KeyEntry]
    var usd: Double { keys.reduce(0) { $0 + $1.usd } }
    var tokens: Int { keys.reduce(0) { $0 + $1.tokens } }
    var requests: Int { keys.reduce(0) { $0 + $1.requests } }
    var shareOfTotal: Double // 0...1 of all subscription shadow
}

// MARK: - Bindings file (~/.ai-spending/subscription_bindings.json)

struct SubscriptionBindings {
    static let fileURL = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent(".ai-spending/subscription_bindings.json")

    /// accountId → email override (when SM only has org name)
    var emails: [String: String] = [:]
    /// key fingerprint → subscription accountId
    var keyBindings: [String: String] = [:]

    static func load() -> SubscriptionBindings {
        var b = SubscriptionBindings()
        if let data = try? Data(contentsOf: fileURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let em = json["emails"] as? [String: String] { b.emails = em }
            if let kb = json["key_bindings"] as? [String: String] { b.keyBindings = kb }
        }
        b.applySeededDefaults()
        return b
    }

    func save() {
        let map: [String: Any] = [
            "emails": emails,
            "key_bindings": keyBindings,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: map, options: [.prettyPrinted, .sortedKeys])
        else { return }
        try? FileManager.default.createDirectory(
            at: Self.fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: Self.fileURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: Self.fileURL.path
        )
    }

    /// Known operator mappings (Session Manager orgs + mail accounts on this Mac).
    mutating func applySeededDefaults() {
        let a = "claude:org:697c6fe7-48a9-47ad-9595-406f0372d104"
        let b = "claude:org:b4174b21-b5f6-43fa-9fcd-0772f84f6a80"
        let c = "claude:org:d7e51162-0617-4956-b413-e5183cdf4c2d"
        let defaults: [String: String] = [
            a: "amastro1996@gmail.com",
            b: "aura.se.lab@gmail.com",
            c: "antoniomastropaolo1@gmail.com",
        ]
        for (k, v) in defaults where emails[k] == nil {
            emails[k] = v
        }
        let keyDefaults: [String: String] = [
            "73d6ac6c": a,
            "7a21b662": b,
            "aa89f6e1": c,
            "1edbec54": c,
            "ca81ff2c": c,
            "134c0034": c,
            "884a6f0c": c,
            "54bd9049": c,
            "974a4045": c,
        ]
        for (k, v) in keyDefaults where keyBindings[k] == nil {
            keyBindings[k] = v
        }
    }
}

// MARK: - Session Manager client

enum SessionManagerClient {
    static let baseURL = URL(string: "http://127.0.0.1:8787")!
    static let tokenURL = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Application Support/SessionManager/.secrets/pairing-token")

    static func loadToken() -> String? {
        guard let data = try? Data(contentsOf: tokenURL),
              let s = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !s.isEmpty
        else { return nil }
        return s
    }

    /// Fetch AI-related sessions (claude / openai). Masked cookies are fine — we only need labels.
    static func fetchAISessions() -> [[String: Any]] {
        guard let token = loadToken() else { return [] }
        var req = URLRequest(url: baseURL.appendingPathComponent("sessions"))
        req.setValue(token, forHTTPHeaderField: "X-SM-Token")
        req.timeoutInterval = 3
        let sem = DispatchSemaphore(value: 0)
        var result: [[String: Any]] = []
        URLSession.shared.dataTask(with: req) { data, _, _ in
            defer { sem.signal() }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return }
            let sessions = (json["sessions"] as? [[String: Any]]) ?? []
            result = sessions.filter { s in
                let dom = ((s["domain"] as? String) ?? "").lowercased()
                return dom.contains("claude") || dom.contains("openai") || dom.contains("anthropic")
            }
        }.resume()
        _ = sem.wait(timeout: .now() + 3.5)
        return result
    }

    static func buildAccounts(bindings: SubscriptionBindings) -> [SubscriptionAccount] {
        let sessions = fetchAISessions()
        var accounts: [SubscriptionAccount] = []
        var color = 0

        for s in sessions {
            let domain = (s["domain"] as? String) ?? ""
            // Prefer claude.ai over claude.com duplicates
            if domain == "claude.com" { continue }
            let accountId = (s["accountId"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let smId = (s["id"] as? String) ?? ""
            let label = (s["accountLabel"] as? String) ?? ""

            // Need a stable id
            let id: String = {
                if !accountId.isEmpty { return accountId }
                if !smId.isEmpty { return "sm:\(smId)" }
                return "sm:\(domain)-\(color)"
            }()

            // Email ONLY — from SM label if it's an email, else bindings override
            var email: String?
            if label.contains("@") {
                email = label.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if email == nil, let bound = bindings.emails[id] {
                email = bound
            }
            // Prefix match for short org ids in bindings
            if email == nil {
                for (k, v) in bindings.emails where id.hasPrefix(k) || k.hasPrefix(id) {
                    email = v
                    break
                }
            }
            guard let finalEmail = email, finalEmail.contains("@") else {
                // Skip org-name-only identities — Hub is email-first
                continue
            }

            let plan: String = {
                if domain.contains("openai") { return "Plus/Team" }
                if finalEmail.contains("wm.edu") { return "Team" }
                // W&M admin org uses gmail login
                if id.contains("d7e51162") { return "Team" }
                return "Max"
            }()

            accounts.append(SubscriptionAccount(
                id: id,
                email: finalEmail,
                plan: plan,
                domain: domain,
                smSessionId: smId,
                colorIndex: color % 4
            ))
            color += 1
        }

        // If SM is down / unpaired, still show bound emails so Hub isn't empty
        if accounts.isEmpty {
            var seen = Set<String>()
            var i = 0
            for (id, email) in bindings.emails.sorted(by: { $0.key < $1.key }) {
                guard email.contains("@"), !seen.contains(email) else { continue }
                // Prefer full claude:org: ids
                guard id.contains("claude:org:") || id.hasPrefix("claude:") else { continue }
                if id.filter({ $0 == "-" }).count < 2 && !id.contains("claude:org:") { continue }
                // Only full uuid form
                if id.count < 20 { continue }
                seen.insert(email)
                accounts.append(SubscriptionAccount(
                    id: id,
                    email: email,
                    plan: id.contains("d7e51162") ? "Team" : "Max",
                    domain: "claude.ai",
                    smSessionId: "",
                    colorIndex: i % 4
                ))
                i += 1
            }
        }

        // Dedupe by email (prefer longer accountId)
        var byEmail: [String: SubscriptionAccount] = [:]
        for a in accounts {
            let e = a.email.lowercased()
            if let existing = byEmail[e] {
                if a.id.count > existing.id.count { byEmail[e] = a }
            } else {
                byEmail[e] = a
            }
        }
        return byEmail.values.sorted { $0.email < $1.email }
    }
}

// MARK: - Rollup helper

enum SubscriptionRollupBuilder {
    static func build(
        accounts: [SubscriptionAccount],
        keys: [KeyEntry],
        bindings: SubscriptionBindings
    ) -> (rollups: [SubscriptionRollup], unassigned: [KeyEntry]) {
        var bindings = bindings
        let subKeys = keys.filter { $0.kind == .subscription }
        let totalSub = subKeys.filter(\.tracked).reduce(0.0) { $0 + $1.usd }

        var buckets: [String: [KeyEntry]] = [:]
        var unassigned: [KeyEntry] = []

        for k in subKeys {
            let bound = k.subscriptionId ?? bindings.keyBindings[k.id]
            if let bid = bound,
               let match = accounts.first(where: { $0.id == bid || bid.hasPrefix($0.id) || $0.id.hasPrefix(bid) }) {
                buckets[match.id, default: []].append(k)
            } else {
                unassigned.append(k)
            }
        }

        // Auto-bind unbound subscription keys → Team (or heaviest) account so the Hub stays clean.
        if !unassigned.isEmpty && !accounts.isEmpty {
            let target = accounts.first(where: { $0.plan == "Team" })
                ?? accounts.max(by: { (buckets[$0.id] ?? []).reduce(0.0) { $0 + $1.usd }
                    < (buckets[$1.id] ?? []).reduce(0.0) { $0 + $1.usd } })
                ?? accounts[0]
            var dirty = false
            for k in unassigned {
                buckets[target.id, default: []].append(k)
                if bindings.keyBindings[k.id] != target.id {
                    bindings.keyBindings[k.id] = target.id
                    dirty = true
                }
            }
            if dirty { bindings.save() }
            unassigned = []
        }

        var rollups: [SubscriptionRollup] = accounts.map { acc in
            let ks = (buckets[acc.id] ?? []).filter(\.tracked)
            let usd = ks.reduce(0.0) { $0 + $1.usd }
            let share = totalSub > 0 ? usd / totalSub : 0
            return SubscriptionRollup(
                account: acc,
                keys: ks.sorted { $0.usd > $1.usd },
                shareOfTotal: share
            )
        }
        rollups.sort { $0.usd > $1.usd }
        return (rollups, unassigned)
    }
}
