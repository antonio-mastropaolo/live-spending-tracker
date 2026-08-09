import AppKit
import Foundation

// MARK: - Models

/// Product family for Hub styling and grouping.
enum SubscriptionProduct: String, Hashable {
    case claudeMax
    case claudeTeam
    case claudePro
    case kimi
    case grok
    case other

    var displayLabel: String {
        switch self {
        case .claudeMax: return "Max 20×"
        case .claudeTeam: return "Team"
        case .claudePro: return "Pro"
        case .kimi: return "Kimi"
        case .grok: return "SuperGrok Heavy"
        case .other: return "Plan"
        }
    }

    var systemImage: String {
        switch self {
        case .claudeMax, .claudeTeam, .claudePro: return "sparkles"
        case .kimi: return "moon.stars.fill"
        case .grok: return "bolt.fill"
        case .other: return "creditcard.fill"
        }
    }
}

/// One Claude/OpenAI/Kimi/Grok login identity — **email is the display identity**.
struct SubscriptionAccount: Identifiable, Hashable {
    /// Stable id, e.g. `claude:org:uuid` from Session Manager `accountId`, or seeded `kimi:…` / `grok:…`.
    let id: String
    /// Primary identity for the Hub. Never org name.
    var email: String
    /// Short plan chip (e.g. "Max 20×", "Kimi", "SuperGrok Heavy").
    var plan: String
    var product: SubscriptionProduct
    /// Known monthly plan fee from receipts / operator catalog. 0 for pure PAYG.
    var monthlyUSD: Double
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

    var isExternalProduct: Bool {
        product == .kimi || product == .grok
    }
}

/// Aggregated spend for one subscription email (proxy keys bound to it).
struct SubscriptionRollup: Identifiable {
    var id: String { account.id }
    let account: SubscriptionAccount
    let keys: [KeyEntry]
    /// Real monthly plan fee (receipt-backed catalog).
    var planUSD: Double { account.monthlyUSD }
    /// API-rate shadow of tokens burned under this email (NOT a bill).
    var shadowUSD: Double { keys.reduce(0) { $0 + $1.usd } }
    var tokens: Int { keys.reduce(0) { $0 + $1.tokens } }
    var requests: Int { keys.reduce(0) { $0 + $1.requests } }
    /// shadow / plan — how much API-value squeezed from the plan (can exceed 1).
    var utilization: Double {
        guard planUSD > 0.01 else { return 0 }
        return shadowUSD / planUSD
    }
    /// Share of total **plan fees** across all Hub rows (0…1).
    var shareOfTotal: Double
}

// MARK: - Receipt-backed plan catalog

/// Known monthly fees from Anthropic/Kimi/xAI receipts + operator audit
/// (`fixtures/live` PDFs + subscriptions-audit-may-aug-2026.html).
enum PlanCatalog {
    /// Claude Max 20× — line item "Max plan - 20x" @ $200.00 on every Max PDF.
    static let claudeMax20xUSD: Double = 200
    /// Claude Pro (legacy).
    static let claudeProUSD: Double = 20
    /// Claude Team seat (fallback; no Team seat PDFs in current harvest for gmail Max seats).
    static let claudeTeamSeatUSD: Double = 30
    /// Moonshot Kimi membership — operator audit Aug 2026.
    static let kimiMembershipUSD: Double = 199
    /// SuperGrok Heavy promo rate (audit); list ~$300 when promo ends.
    static let superGrokHeavyPromoUSD: Double = 99

    /// Seeded email → (product, plan label, monthly USD).
    /// Receipt bill-to mapping:
    /// - amastro1996@gmail.com → Max 20× $200 (e.g. #2700-3881-7239)
    /// - aura.se.lab@gmail.com → Max 20× $200 (#2200-3510-6545)
    /// - antoniomastropaolo1@gmail.com → Max 20× $200 (NOT Team)
    /// - amastropaolo@wm.edu → Max 20× $200 (#2145-9525-6973)
    static let emailPlans: [String: (SubscriptionProduct, String, Double)] = [
        "amastro1996@gmail.com": (.claudeMax, "Max 20×", claudeMax20xUSD),
        "aura.se.lab@gmail.com": (.claudeMax, "Max 20×", claudeMax20xUSD),
        "auraselab@gmail.com": (.claudeMax, "Max 20×", claudeMax20xUSD),
        "antoniomastropaolo1@gmail.com": (.claudeMax, "Max 20×", claudeMax20xUSD),
        "amastropaolo@wm.edu": (.claudeMax, "Max 20×", claudeMax20xUSD),
        "kimi@moonshot.cn": (.kimi, "Kimi", kimiMembershipUSD),
        "kimi.membership": (.kimi, "Kimi", kimiMembershipUSD),
        "grok@x.ai": (.grok, "SuperGrok Heavy", superGrokHeavyPromoUSD),
        "supergrok.heavy": (.grok, "SuperGrok Heavy", superGrokHeavyPromoUSD),
    ]

    static func resolve(email: String, accountId: String = "") -> (SubscriptionProduct, String, Double) {
        let e = email.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let hit = emailPlans[e] { return hit }
        // Domain heuristics
        if e.hasSuffix("@wm.edu") {
            return (.claudeMax, "Max 20×", claudeMax20xUSD)
        }
        if accountId.contains("d7e51162") {
            // Was mislabeled Team in Hub — receipts are Max 20× on antoniomastropaolo1.
            return (.claudeMax, "Max 20×", claudeMax20xUSD)
        }
        if e.contains("kimi") || e.contains("moonshot") {
            return (.kimi, "Kimi", kimiMembershipUSD)
        }
        if e.contains("grok") || e.contains("x.ai") {
            return (.grok, "SuperGrok Heavy", superGrokHeavyPromoUSD)
        }
        // Default Claude Max for claude.org sessions
        return (.claudeMax, "Max 20×", claudeMax20xUSD)
    }
}

// MARK: - Bindings file (~/.ai-spending/subscription_bindings.json)

struct SubscriptionBindings {
    static let fileURL = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent(".ai-spending/subscription_bindings.json")

    /// accountId → email override (when SM only has org name)
    var emails: [String: String] = [:]
    /// key fingerprint → subscription accountId
    var keyBindings: [String: String] = [:]
    /// Optional per-account monthly fee overrides (USD).
    var monthlyFees: [String: Double] = [:]
    /// Optional per-account plan label overrides.
    var planLabels: [String: String] = [:]

    static func load() -> SubscriptionBindings {
        var b = SubscriptionBindings()
        if let data = try? Data(contentsOf: fileURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let em = json["emails"] as? [String: String] { b.emails = em }
            if let kb = json["key_bindings"] as? [String: String] { b.keyBindings = kb }
            if let fees = json["monthly_fees"] as? [String: Double] {
                b.monthlyFees = fees
            } else if let fees = json["monthly_fees"] as? [String: NSNumber] {
                b.monthlyFees = fees.mapValues { $0.doubleValue }
            }
            if let plans = json["plan_labels"] as? [String: String] { b.planLabels = plans }
        }
        b.applySeededDefaults()
        return b
    }

    func save() {
        let map: [String: Any] = [
            "emails": emails,
            "key_bindings": keyBindings,
            "monthly_fees": monthlyFees,
            "plan_labels": planLabels,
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

    /// Known operator mappings (Session Manager orgs + receipt bill-tos + Kimi/Grok).
    mutating func applySeededDefaults() {
        let a = "claude:org:697c6fe7-48a9-47ad-9595-406f0372d104"
        let b = "claude:org:b4174b21-b5f6-43fa-9fcd-0772f84f6a80"
        let c = "claude:org:d7e51162-0617-4956-b413-e5183cdf4c2d"
        let wm = "claude:wm:amastropaolo"
        let kimi = "kimi:membership"
        let grok = "grok:supergrok-heavy"

        let defaults: [String: String] = [
            a: "amastro1996@gmail.com",
            b: "aura.se.lab@gmail.com",
            c: "antoniomastropaolo1@gmail.com",
            wm: "amastropaolo@wm.edu",
            kimi: "kimi@moonshot.cn",
            grok: "grok@x.ai",
        ]
        for (k, v) in defaults where emails[k] == nil {
            emails[k] = v
        }

        // Receipt-backed fees (only seed missing — operator overrides stick).
        let feeDefaults: [String: Double] = [
            a: PlanCatalog.claudeMax20xUSD,
            b: PlanCatalog.claudeMax20xUSD,
            c: PlanCatalog.claudeMax20xUSD,
            wm: PlanCatalog.claudeMax20xUSD,
            kimi: PlanCatalog.kimiMembershipUSD,
            grok: PlanCatalog.superGrokHeavyPromoUSD,
        ]
        for (k, v) in feeDefaults where monthlyFees[k] == nil {
            monthlyFees[k] = v
        }
        let planDefaults: [String: String] = [
            a: "Max 20×",
            b: "Max 20×",
            c: "Max 20×",
            wm: "Max 20×",
            kimi: "Kimi",
            grok: "SuperGrok Heavy",
        ]
        for (k, v) in planDefaults where planLabels[k] == nil {
            planLabels[k] = v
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
            "d7aad24c": c,
            "e928d1b4": c,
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

    /// Fetch AI-related sessions (claude / openai / xai / moonshot). Masked cookies are fine.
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
                return dom.contains("claude")
                    || dom.contains("openai")
                    || dom.contains("anthropic")
                    || dom.contains("x.ai")
                    || dom.contains("xai")
                    || dom.contains("grok")
                    || dom.contains("moonshot")
                    || dom.contains("kimi")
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

            let id: String = {
                if !accountId.isEmpty { return accountId }
                if !smId.isEmpty { return "sm:\(smId)" }
                return "sm:\(domain)-\(color)"
            }()

            var email: String?
            if label.contains("@") {
                email = label.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if email == nil, let bound = bindings.emails[id] {
                email = bound
            }
            if email == nil {
                for (k, v) in bindings.emails where id.hasPrefix(k) || k.hasPrefix(id) {
                    email = v
                    break
                }
            }
            guard let finalEmail = email, finalEmail.contains("@") else {
                continue
            }

            let resolved = PlanCatalog.resolve(email: finalEmail, accountId: id)
            let planLabel = bindings.planLabels[id] ?? resolved.1
            let monthly = bindings.monthlyFees[id] ?? resolved.2

            accounts.append(SubscriptionAccount(
                id: id,
                email: finalEmail,
                plan: planLabel,
                product: resolved.0,
                monthlyUSD: monthly,
                domain: domain,
                smSessionId: smId,
                colorIndex: color % 6
            ))
            color += 1
        }

        // Always merge seeded identities (W&M, Kimi, Grok, known Max seats)
        // so Hub is never empty / incomplete when SM is down or incomplete.
        accounts.append(contentsOf: seededAccounts(bindings: bindings, startingColor: color))

        // Dedupe by email (prefer longer / SM accountId; keep higher monthly if conflict)
        var byEmail: [String: SubscriptionAccount] = [:]
        for a in accounts {
            let e = a.email.lowercased()
            if let existing = byEmail[e] {
                // Prefer real claude:org / claude:wm over synthetic sm:
                let preferNew = a.id.count > existing.id.count
                    || (a.id.contains("claude:org:") && !existing.id.contains("claude:org:"))
                    || (a.id.hasPrefix("claude:wm:") && !existing.id.hasPrefix("claude:wm:"))
                if preferNew { byEmail[e] = a }
            } else {
                byEmail[e] = a
            }
        }
        return byEmail.values.sorted { $0.email < $1.email }
    }

    /// Always-present receipt-backed seats + Kimi/Grok.
    private static func seededAccounts(
        bindings: SubscriptionBindings,
        startingColor: Int
    ) -> [SubscriptionAccount] {
        let seeds: [(id: String, email: String, domain: String)] = [
            ("claude:org:697c6fe7-48a9-47ad-9595-406f0372d104", "amastro1996@gmail.com", "claude.ai"),
            ("claude:org:b4174b21-b5f6-43fa-9fcd-0772f84f6a80", "aura.se.lab@gmail.com", "claude.ai"),
            ("claude:org:d7e51162-0617-4956-b413-e5183cdf4c2d", "antoniomastropaolo1@gmail.com", "claude.ai"),
            ("claude:wm:amastropaolo", "amastropaolo@wm.edu", "claude.ai"),
            ("kimi:membership", "kimi@moonshot.cn", "kimi.com"),
            ("grok:supergrok-heavy", "grok@x.ai", "x.ai"),
        ]
        var out: [SubscriptionAccount] = []
        var i = startingColor
        for seed in seeds {
            let email = bindings.emails[seed.id] ?? seed.email
            let resolved = PlanCatalog.resolve(email: email, accountId: seed.id)
            let plan = bindings.planLabels[seed.id] ?? resolved.1
            let monthly = bindings.monthlyFees[seed.id] ?? resolved.2
            out.append(SubscriptionAccount(
                id: seed.id,
                email: email,
                plan: plan,
                product: resolved.0,
                monthlyUSD: monthly,
                domain: seed.domain,
                smSessionId: "",
                colorIndex: i % 6
            ))
            i += 1
        }
        return out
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
        // Hub uses ALL subscription keys (tracked or not) so untracked prefs cannot zero the UI.
        let subKeys = keys.filter { $0.kind == .subscription }
        let totalPlan = accounts.reduce(0.0) { $0 + $1.monthlyUSD }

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

        // Auto-bind unbound subscription keys → heaviest Claude Max account.
        if !unassigned.isEmpty && !accounts.isEmpty {
            let claude = accounts.filter { $0.product == .claudeMax || $0.product == .claudeTeam }
            let target = claude.max(by: { (buckets[$0.id] ?? []).reduce(0.0) { $0 + $1.usd }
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
            let ks = (buckets[acc.id] ?? []).sorted { $0.usd > $1.usd }
            let share = totalPlan > 0 ? acc.monthlyUSD / totalPlan : 0
            return SubscriptionRollup(
                account: acc,
                keys: ks,
                shareOfTotal: share
            )
        }
        // Sort: by plan fee desc, then shadow desc
        rollups.sort {
            if abs($0.planUSD - $1.planUSD) > 0.01 { return $0.planUSD > $1.planUSD }
            return $0.shadowUSD > $1.shadowUSD
        }
        return (rollups, unassigned)
    }
}
