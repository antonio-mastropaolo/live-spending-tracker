import Combine
import Foundation

// MARK: - v2 model types
//
// The store decodes ~/.ai-spending/state.json (schema_version 2). It also
// tolerates v1-only files written by older proxies that haven't picked up
// the v2 helpers — those appear as empty `accounts` and the UI falls back
// to v1 fields (proxy total / by_provider / by_key) automatically.

struct WorkspaceEntry: Identifiable, Hashable {
    let id: String           // workspace_id (Anthropic) or project_id (OpenAI)
    let label: String
    let usd: Double
}

struct AccountKeyEntry: Identifiable, Hashable {
    let id: String           // api_key_id (vendor-canonical)
    let label: String
    let tail: String
    let usd: Double
}

struct AccountYesterday {
    let date: String
    let usd: Double
    let workspaces: [WorkspaceEntry]
    let keys: [AccountKeyEntry]
}

struct AccountBudgets: Hashable {
    let dailyUSD: Double?
    let monthlyUSD: Double?

    var isSet: Bool { dailyUSD != nil || monthlyUSD != nil }
}

struct AccountState: Identifiable, Hashable {
    let id: String           // operator-chosen registry id
    let label: String
    let provider: String
    let yesterday: AccountYesterday
    let trend7d: [Double]
    var error: AccountError? = nil
    var budgets: AccountBudgets = AccountBudgets(dailyUSD: nil, monthlyUSD: nil)
    /// vendor-side ``api_key_id`` strings the operator has discarded from
    /// tracking. The keys are still polled (vendor data is untouched);
    /// the UI just filters them out of the breakdown and excludes their
    /// spend from displayed totals.
    var mutedKeyIDs: Set<String> = []

    /// Visible keys for ``yesterday`` (drops anything in mutedKeyIDs).
    var visibleKeys: [AccountKeyEntry] {
        guard !mutedKeyIDs.isEmpty else { return yesterday.keys }
        return yesterday.keys.filter { !mutedKeyIDs.contains($0.id) }
    }

    /// Yesterday total minus the sum of muted keys' spend on yesterday.
    /// This is what the UI should display anywhere it would otherwise
    /// show ``yesterday.usd``.
    var displayedYesterdayUSD: Double {
        guard !mutedKeyIDs.isEmpty else { return yesterday.usd }
        let mutedSum = yesterday.keys
            .filter { mutedKeyIDs.contains($0.id) }
            .reduce(0.0) { $0 + $1.usd }
        return max(0, yesterday.usd - mutedSum)
    }

    static func == (lhs: AccountState, rhs: AccountState) -> Bool { lhs.id == rhs.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

struct AccountError: Hashable {
    let kind: String         // "auth" | "network" | "http" | "parse" | "internal"
    let message: String
    let at: Date?
}

struct TodayEstimate: Hashable {
    let usd: Double
    let lastUpdated: Date?
    let burnRateCentsPerMin: Double  // 0 when idle; > 0 while proxy is hot
}

// MARK: - Key billing kind (subscription shadow vs real API $)

/// How a proxy-observed key should be counted in the UI.
/// - ``subscription``: flat-fee plan (Claude Max, ChatGPT Plus, …). The
///   dollar figure is **metered API-rate shadow value**, NOT a bill.
/// - ``api``: pay-as-you-go (OpenRouter, raw Anthropic/OpenAI API keys).
enum KeyBillingKind: String, Codable, Hashable {
    case subscription
    case api
}

struct KeyPref: Codable, Hashable {
    var kind: KeyBillingKind
    /// When false, key is hidden from the compact list and excluded from
    /// "tracked" totals. Operator can still reveal via "show untracked".
    var tracked: Bool
    var label: String?
    /// Session Manager subscription account id (`claude:org:…`) for Hub grouping.
    var subscriptionId: String?

    static func defaultFor(provider: String) -> KeyPref {
        let p = provider.lowercased()
        // Anthropic traffic on this laptop is almost always Claude Max /
        // subscription — never treat as real API burn by default.
        if p == "anthropic" {
            return KeyPref(kind: .subscription, tracked: true, label: nil, subscriptionId: nil)
        }
        // OpenRouter is always real pay-as-you-go.
        if p == "openrouter" {
            return KeyPref(kind: .api, tracked: true, label: nil, subscriptionId: nil)
        }
        return KeyPref(kind: .api, tracked: true, label: nil, subscriptionId: nil)
    }
}

struct KeyPrefsStore {
    static let fileURL = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent(".ai-spending/key_prefs.json")

    var keys: [String: KeyPref] = [:]
    var showUntracked: Bool = false

    static func load() -> KeyPrefsStore {
        var store = KeyPrefsStore()
        guard let data = try? Data(contentsOf: fileURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return store }
        if let show = json["show_untracked"] as? Bool {
            store.showUntracked = show
        }
        if let map = json["keys"] as? [String: [String: Any]] {
            for (fp, info) in map {
                let kindRaw = (info["kind"] as? String) ?? "api"
                let kind = KeyBillingKind(rawValue: kindRaw) ?? .api
                let tracked = (info["tracked"] as? Bool) ?? true
                let label = info["label"] as? String
                let subId = info["subscription_id"] as? String
                store.keys[fp] = KeyPref(kind: kind, tracked: tracked, label: label, subscriptionId: subId)
            }
        }
        return store
    }

    func save() {
        var map: [String: Any] = ["show_untracked": showUntracked, "keys": [:] as [String: Any]]
        var keysOut: [String: Any] = [:]
        for (fp, pref) in keys {
            var entry: [String: Any] = [
                "kind": pref.kind.rawValue,
                "tracked": pref.tracked,
            ]
            if let label = pref.label, !label.isEmpty {
                entry["label"] = label
            }
            if let sid = pref.subscriptionId, !sid.isEmpty {
                entry["subscription_id"] = sid
            }
            keysOut[fp] = entry
        }
        map["keys"] = keysOut
        guard let data = try? JSONSerialization.data(withJSONObject: map, options: [.prettyPrinted, .sortedKeys])
        else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
        // 0600
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: Self.fileURL.path
        )
    }

    mutating func pref(for fp: String, provider: String) -> KeyPref {
        if let existing = keys[fp] { return existing }
        let def = KeyPref.defaultFor(provider: provider)
        keys[fp] = def
        return def
    }
}

// MARK: - Legacy v1 carriers (still surfaced when accounts is empty)

struct KeyEntry: Identifiable {
    let id: String           // fingerprint
    let tail: String
    let provider: String
    let usd: Double
    /// Wire-observed request count (proxy). 0 when unknown/legacy.
    var requests: Int = 0
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    /// subscription = shadow metered (not a bill); api = real pay-as-you-go.
    var kind: KeyBillingKind = .api
    var tracked: Bool = true
    var displayLabel: String? = nil
    /// Bound Session Manager subscription (`claude:org:…`) for Hub grouping.
    var subscriptionId: String? = nil

    var isSubscription: Bool { kind == .subscription }
    var tokens: Int { inputTokens + outputTokens }
}

struct DriftEntry: Identifiable {
    let id: String
    let provider: String
    let state: String
    let proxyUSD: Double
    let vendorUSD: Double
    let deltaPct: Double
}

struct VendorTruth {
    let provider: String
    let usd: Double
    let fetchedAt: Date?
    let covers: String
}

// MARK: - SpendingState

struct SpendingState {
    // v2 fields (primary source of truth when accounts is non-empty).
    var accounts: [AccountState] = []
    var totalsYesterdayUSD: Double = 0
    var todayEstimate: TodayEstimate? = nil
    var errorsByAccount: [String: AccountError] = [:]

    // v1 fields (kept around for the additive period and proxy ghost row).
    var totalUSD: Double = 0           // proxy intra-day total ("today on this laptop")
    var byProvider: [(provider: String, usd: Double)] = []
    var byModel: [(model: String, usd: Double)] = []
    var byKey: [KeyEntry] = []
    var drift: [DriftEntry] = []
    var anyDrift: Bool = false
    var vendorTruthByProvider: [String: VendorTruth] = [:]

    func vendorTruth(for provider: String) -> VendorTruth? { vendorTruthByProvider[provider] }
    var date: String = ""
    var lastUpdated: Date? = nil
    var lastReconciled: Date? = nil
    var cacheCreationTokens: Int = 0
    var cacheReadTokens: Int = 0

    /// True when the v2 registry path is populated — the UI uses this to
    /// pick between the multi-account overview and the legacy provider list.
    var hasV2Accounts: Bool { !accounts.isEmpty }

    /// Headline number shown in the menu bar icon.
    ///
    /// Prefer today's live proxy estimate when it's non-zero — that's the
    /// most useful "what am I spending right now" signal. Fall back to
    /// yesterday's vendor truth when the proxy is idle, and to the v1
    /// proxy total when there's no v2 registry installed.
    ///
    /// (The previous version summed yesterday + today, which conflated
    /// two different windows on a single number.)
    var headlineUSD: Double {
        if let today = todayEstimate?.usd, today > 0.0001 {
            return today
        }
        if hasV2Accounts { return totalsYesterdayUSD }
        return totalUSD
    }
}

// MARK: - Navigation

enum NavTier: Equatable {
    case overview
    case account(id: String)
    case key(accountID: String, keyID: String)
    case history
    /// Subscription Hub detail for one email identity (Session Manager account id).
    case subscription(id: String)
}

/// One day's rich rollup as decoded from history.json. Mirrors the Python
/// shape `{usd, by_workspace, by_key}` (legacy float entries are upgraded
/// when read).
struct DayHistory: Hashable {
    let usd: Double
    let workspaces: [WorkspaceEntry]
    let keys: [AccountKeyEntry]
}

/// One row in the day-detail card's aggregated workspace / key breakdown.
struct DayBreakdownEntry: Identifiable, Hashable {
    let id: String       // ws_id or api_key_id
    let label: String
    let tail: String     // empty for workspaces
    let provider: String // for color coding
    let usd: Double
}

// MARK: - SpendingStore

@MainActor
final class SpendingStore: ObservableObject {
    @Published var state = SpendingState()
    @Published var proxyRunning = false
    @Published var isStale = false
    @Published var nav: NavTier = .overview
    /// Per-key tracking prefs (subscription vs api, track/hide).
    @Published var keyPrefs = KeyPrefsStore.load()
    /// {account_id: {date_iso: DayHistory}}. Loaded lazily and refreshed on
    /// each reload tick. Empty when ~/.ai-spending/history.json doesn't
    /// exist (v1-fallback or first-poll-not-yet-fired). Each day carries
    /// the full workspace + key breakdown so the heatmap detail panel can
    /// inspect any past day, not just yesterday.
    @Published var history: [String: [String: DayHistory]] = [:]
    /// Session Manager + bindings → email subscription identities for the Hub.
    @Published var subscriptionAccounts: [SubscriptionAccount] = []
    @Published var subscriptionRollups: [SubscriptionRollup] = []
    @Published var subscriptionBindings = SubscriptionBindings.load()

    private let stateURL = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent(".ai-spending/state.json")
    private let historyURL = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent(".ai-spending/history.json")
    private let registryURL = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent(".ai-spending/registry.json")
    /// True when the operator has installed a v2 registry — drives the
    /// Overview into multi-account mode even before the first successful
    /// reconcile, so the layout doesn't flip-flop between v1 and v2 as
    /// the reconciler ramps up.
    @Published var registryInstalled: Bool = false
    private var timer: Timer?
    private var lastSMRefresh: Date = .distantPast

    /// Set of alert keys we've already shown a toast for. Backed by
    /// UserDefaults so app restarts don't replay the day's alerts.
    private static let seenAlertsDefaultsKey = "SpendTracker.seenAlertKeys"
    private var seenAlertKeys: Set<String> = {
        let raw = UserDefaults.standard.array(forKey: SpendingStore.seenAlertsDefaultsKey) as? [String] ?? []
        return Set(raw)
    }()
    private var firstReload: Bool = true

    init() {
        reload()
        checkProxy()
        // 2s poll so Hub/$ badge tick as proxy writes state.json per call.
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.reload()
                self?.checkProxy()
            }
        }
    }

    /// Re-read ~/.ai-spending/history.json. Cheap (≤ ~10 KB per account at
    /// 90 days even with full breakdowns). Called from reload() so
    /// heatmap + forecast + WoW always reflect what the reconciler last
    /// wrote. Tolerates both the rich `{usd, by_workspace, by_key}` shape
    /// and legacy bare floats (older history.json files).
    private func reloadHistory() {
        guard let data = try? Data(contentsOf: historyURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            history = [:]
            return
        }
        var out: [String: [String: DayHistory]] = [:]
        for (aid, days) in json {
            guard let dayMap = days as? [String: Any] else { continue }
            var clean: [String: DayHistory] = [:]
            for (d, raw) in dayMap {
                if let entry = decodeDayHistory(raw) {
                    clean[d] = entry
                }
            }
            out[aid] = clean
        }
        history = out
    }

    private func decodeDayHistory(_ raw: Any) -> DayHistory? {
        // Legacy: bare float / number → upgrade to a rich entry with no breakdown.
        if let usd = raw as? Double {
            return DayHistory(usd: usd, workspaces: [], keys: [])
        }
        if let n = raw as? NSNumber {
            return DayHistory(usd: n.doubleValue, workspaces: [], keys: [])
        }
        guard let dict = raw as? [String: Any] else { return nil }
        let usd: Double = {
            if let v = dict["usd"] as? Double { return v }
            if let n = dict["usd"] as? NSNumber { return n.doubleValue }
            return 0
        }()
        let workspaces: [WorkspaceEntry] = {
            guard let bw = dict["by_workspace"] as? [String: [String: Any]] else { return [] }
            return bw.compactMap { (wid, w) -> WorkspaceEntry? in
                let v: Double = (w["usd"] as? Double) ?? ((w["usd"] as? NSNumber)?.doubleValue ?? 0)
                let label = (w["label"] as? String) ?? wid
                return WorkspaceEntry(id: wid, label: label.isEmpty ? wid : label, usd: v)
            }
            .sorted { $0.usd > $1.usd }
        }()
        let keys: [AccountKeyEntry] = {
            guard let bk = dict["by_key"] as? [String: [String: Any]] else { return [] }
            return bk.compactMap { (kid, k) -> AccountKeyEntry? in
                let v: Double = (k["usd"] as? Double) ?? ((k["usd"] as? NSNumber)?.doubleValue ?? 0)
                let label = (k["label"] as? String) ?? ""
                let tail = (k["tail"] as? String) ?? ""
                return AccountKeyEntry(id: kid, label: label, tail: tail, usd: v)
            }
            .sorted { $0.usd > $1.usd }
        }()
        return DayHistory(usd: usd, workspaces: workspaces, keys: keys)
    }

    func reload() {
        reloadHistory()
        // Detect v2 mode by file existence — registry.json holds admin
        // keys so we never read it directly, just probe its presence.
        registryInstalled = FileManager.default.fileExists(atPath: registryURL.path)

        guard let data = try? Data(contentsOf: stateURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            isStale = true
            return
        }

        var s = SpendingState()
        s.totalUSD = (json["total_usd"] as? Double) ?? 0
        s.date = (json["date"] as? String) ?? ""
        s.cacheCreationTokens = (json["cache_creation_tokens"] as? Int) ?? 0
        s.cacheReadTokens = (json["cache_read_tokens"] as? Int) ?? 0

        let isoFmt: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f
        }()
        let isoFmtPlain = ISO8601DateFormatter()

        func parseISO(_ raw: Any?) -> Date? {
            guard let s = raw as? String else { return nil }
            return isoFmt.date(from: s) ?? isoFmtPlain.date(from: s)
        }

        s.lastUpdated = parseISO(json["last_updated"])
        s.lastReconciled = parseISO(json["last_reconciled"])

        if let bp = json["by_provider"] as? [String: Double] {
            s.byProvider = bp.sorted { $0.value > $1.value }.map { (provider: $0.key, usd: $0.value) }
        }
        if let bm = json["by_model"] as? [String: Double] {
            s.byModel = bm.sorted { $0.value > $1.value }.map { (model: $0.key, usd: $0.value) }
        }
        // Refresh prefs from disk each reload so external edits apply.
        keyPrefs = KeyPrefsStore.load()

        if let bk = json["by_key"] as? [String: [String: Any]] {
            var dirtyPrefs = false
            s.byKey = bk.compactMap { (fp, info) -> KeyEntry? in
                guard let usd = info["usd"] as? Double else { return nil }
                let tail = (info["tail"] as? String) ?? ""
                let provider = (info["provider"] as? String) ?? ""
                let requests = (info["requests"] as? Int)
                    ?? (info["requests"] as? NSNumber)?.intValue
                    ?? 0
                let inTok = (info["input_tokens"] as? Int)
                    ?? (info["input_tokens"] as? NSNumber)?.intValue
                    ?? 0
                let outTok = (info["output_tokens"] as? Int)
                    ?? (info["output_tokens"] as? NSNumber)?.intValue
                    ?? 0
                // Seed default pref (anthropic → subscription) on first sight.
                if keyPrefs.keys[fp] == nil {
                    keyPrefs.keys[fp] = KeyPref.defaultFor(provider: provider)
                    dirtyPrefs = true
                }
                let pref = keyPrefs.keys[fp] ?? KeyPref.defaultFor(provider: provider)
                // Merge bindings file → pref.subscriptionId when missing
                var subId = pref.subscriptionId ?? subscriptionBindings.keyBindings[fp]
                if subId == nil, pref.kind == .subscription,
                   let bound = subscriptionBindings.keyBindings[fp] {
                    subId = bound
                }
                return KeyEntry(
                    id: fp, tail: tail, provider: provider, usd: usd,
                    requests: requests, inputTokens: inTok, outputTokens: outTok,
                    kind: pref.kind, tracked: pref.tracked, displayLabel: pref.label,
                    subscriptionId: subId
                )
            }
            .sorted {
                // Tracked first, then real $ (api) by usd, then subscription shadow.
                if $0.tracked != $1.tracked { return $0.tracked && !$1.tracked }
                if $0.kind != $1.kind { return $0.kind == .api && $1.kind != .api }
                if abs($0.usd - $1.usd) > 1e-12 { return $0.usd > $1.usd }
                return $0.requests > $1.requests
            }
            if dirtyPrefs { keyPrefs.save() }
        }
        if let vt = json["vendor_truth"] as? [String: [String: Any]] {
            var map: [String: VendorTruth] = [:]
            for (provider, info) in vt {
                let usd = (info["usd"] as? Double) ?? 0
                let covers = (info["covers"] as? String) ?? ""
                map[provider] = VendorTruth(
                    provider: provider, usd: usd,
                    fetchedAt: parseISO(info["fetched_at"]), covers: covers
                )
            }
            s.vendorTruthByProvider = map
        }
        if let drift = json["drift"] as? [String: [String: Any]] {
            s.drift = drift.compactMap { (provider, info) -> DriftEntry? in
                let st = (info["state"] as? String) ?? "OK"
                let proxy = (info["last_proxy_usd"] as? Double) ?? 0
                let vendor = (info["last_vendor_usd"] as? Double) ?? 0
                let delta = (info["delta_pct"] as? Double) ?? 0
                return DriftEntry(id: provider, provider: provider, state: st,
                                  proxyUSD: proxy, vendorUSD: vendor, deltaPct: delta)
            }
            .sorted { $0.provider < $1.provider }
            s.anyDrift = s.drift.contains { $0.state == "DRIFT" }
        }

        // ---- v2 fields ----

        // errors[]: index by account_id, latest wins.
        var errorsByAccount: [String: AccountError] = [:]
        if let errs = json["errors"] as? [[String: Any]] {
            for e in errs {
                guard let aid = e["account_id"] as? String else { continue }
                let kind = (e["kind"] as? String) ?? "internal"
                let msg = (e["msg"] as? String) ?? ""
                let at = parseISO(e["at"])
                errorsByAccount[aid] = AccountError(kind: kind, message: msg, at: at)
            }
        }
        s.errorsByAccount = errorsByAccount

        if let totals = json["totals"] as? [String: Any] {
            s.totalsYesterdayUSD = (totals["yesterday_usd"] as? Double) ?? 0
        }

        if let te = json["today_estimate"] as? [String: Any] {
            let usd = (te["usd"] as? Double) ?? 0
            let burn = (te["burn_rate_cents_per_min"] as? Double) ?? 0
            s.todayEstimate = TodayEstimate(
                usd: usd,
                lastUpdated: parseISO(te["last_updated"]),
                burnRateCentsPerMin: burn
            )
        }

        if let accts = json["accounts"] as? [String: [String: Any]] {
            s.accounts = accts.compactMap { (id, info) -> AccountState? in
                let label = (info["label"] as? String) ?? id
                let provider = (info["provider"] as? String) ?? ""
                let yest = info["yesterday"] as? [String: Any] ?? [:]
                let yDate = (yest["date"] as? String) ?? ""
                let yUSD = (yest["usd"] as? Double) ?? 0
                let workspaces: [WorkspaceEntry] = {
                    guard let bw = yest["by_workspace"] as? [String: [String: Any]] else { return [] }
                    return bw.compactMap { (wid, w) -> WorkspaceEntry? in
                        guard let usd = w["usd"] as? Double else { return nil }
                        let label = (w["label"] as? String) ?? wid
                        return WorkspaceEntry(id: wid, label: label.isEmpty ? wid : label, usd: usd)
                    }
                    .sorted { $0.usd > $1.usd }
                }()
                let keys: [AccountKeyEntry] = {
                    guard let bk = yest["by_key"] as? [String: [String: Any]] else { return [] }
                    return bk.compactMap { (kid, k) -> AccountKeyEntry? in
                        guard let usd = k["usd"] as? Double else { return nil }
                        let label = (k["label"] as? String) ?? ""
                        let tail = (k["tail"] as? String) ?? ""
                        return AccountKeyEntry(id: kid, label: label, tail: tail, usd: usd)
                    }
                    .sorted { $0.usd > $1.usd }
                }()
                let trend = (info["trend_7d_usd"] as? [Double]) ?? []
                let budgets: AccountBudgets = {
                    guard let b = info["budgets"] as? [String: Any] else {
                        return AccountBudgets(dailyUSD: nil, monthlyUSD: nil)
                    }
                    return AccountBudgets(
                        dailyUSD: b["daily_usd"] as? Double,
                        monthlyUSD: b["monthly_usd"] as? Double
                    )
                }()
                let muted: Set<String> = {
                    guard let arr = info["muted_keys"] as? [String] else { return [] }
                    return Set(arr)
                }()
                return AccountState(
                    id: id,
                    label: label,
                    provider: provider,
                    yesterday: AccountYesterday(date: yDate, usd: yUSD, workspaces: workspaces, keys: keys),
                    trend7d: trend,
                    error: errorsByAccount[id],
                    budgets: budgets,
                    mutedKeyIDs: muted
                )
            }
            .sorted { $0.yesterday.usd > $1.yesterday.usd }
        }

        // Drop any nav target whose account/key no longer exists — keeps
        // the popover from being stuck on a deleted entry.
        switch nav {
        case .overview, .history:
            break
        case .account(let id):
            if !s.accounts.contains(where: { $0.id == id }) { nav = .overview }
        case .key(let aid, let kid):
            let acct = s.accounts.first(where: { $0.id == aid })
            if acct == nil || !(acct?.yesterday.keys.contains(where: { $0.id == kid }) ?? false) {
                nav = .overview
            }
        case .subscription:
            break
        }

        state = s
        refreshSubscriptionHub(forceSM: false)

        // Toast surfacing: pull the alerts_fired dict and find any keys
        // that aren't in our seen-set. New = enqueue a toast. First reload
        // after launch, just absorb whatever's there (avoids replaying
        // earlier-today alerts every time the app boots).
        if let af = json["alerts_fired"] as? [String: Any] {
            let allKeys = Set(af.keys)
            if firstReload {
                seenAlertKeys.formUnion(allKeys)
            } else {
                let newKeys = allKeys.subtracting(seenAlertKeys)
                for k in newKeys {
                    enqueueToast(forKey: k)
                }
                seenAlertKeys.formUnion(newKeys)
            }
            UserDefaults.standard.set(Array(seenAlertKeys), forKey: Self.seenAlertsDefaultsKey)
        }
        firstReload = false

        // Staleness: in v2 mode, the registry reconciler stamps
        // last_reconciled — that's the freshest live signal. If older than
        // 30 minutes, dim. In v1-only mode keep the legacy date+lastUpdated
        // logic so older proxies don't always look stale.
        let todayISO: String = {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            f.timeZone = .current
            return f.string(from: Date())
        }()
        if s.hasV2Accounts {
            if let lr = s.lastReconciled {
                isStale = Date().timeIntervalSince(lr) > 30 * 60
            } else {
                isStale = true
            }
        } else {
            let dateMismatch = !s.date.isEmpty && s.date != todayISO
            let ageStale: Bool = {
                guard let ts = s.lastUpdated else { return true }
                return Date().timeIntervalSince(ts) > 30 * 60
            }()
            isStale = dateMismatch || ageStale
        }
    }

    /// Translate a Python-side alerts_fired key into a Toast and push it
    /// to the floating panel. Key format (notifier/alerts.py):
    ///   daily_<account_id>_<YYYY-MM-DD>
    ///   monthly_<account_id>_<YYYY-MM>
    ///   daily_GLOBAL_<YYYY-MM-DD>  /  monthly_GLOBAL_<YYYY-MM>
    ///
    /// Toasts include the provider id + actual figures so the visual
    /// layer can render the provider-tinted accent stripe, monogram chip,
    /// budget overflow bar, and percentage pill.
    private func enqueueToast(forKey key: String) {
        let parts = key.split(separator: "_", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return }
        let kindToken = String(parts[0])
        let accountID = String(parts[1])
        let kind: ToastKind = (kindToken == "monthly") ? .budgetMonthly : .budgetDaily

        var label: String
        var message: String
        var provider: String? = nil
        var spent: Double? = nil
        var cap: Double? = nil

        if accountID == "GLOBAL" {
            label = "All accounts"
            // Sum across all accounts for the appropriate window.
            let agg: Double
            switch kind {
            case .budgetMonthly:
                agg = state.accounts.reduce(0.0) { $0 + monthToDateSpend(for: $1.id) }
                message = "Cross-account monthly cap exceeded."
            default:
                agg = state.accounts.reduce(0.0) { $0 + todaySpend(for: $1.id) }
                message = "Cross-account daily cap exceeded."
            }
            spent = agg
        } else if let acct = state.accounts.first(where: { $0.id == accountID }) {
            label = acct.label
            provider = acct.provider
            switch kind {
            case .budgetMonthly:
                spent = monthToDateSpend(for: accountID)
                cap = acct.budgets.monthlyUSD
                message = "Month-to-date over the configured cap."
            default:
                spent = todaySpend(for: accountID)
                cap = acct.budgets.dailyUSD
                message = "Today's spend already over the daily cap."
            }
        } else {
            label = accountID
            message = "Budget threshold crossed."
        }

        let t = Toast(
            kind: kind,
            title: label,
            message: message,
            provider: provider,
            spentUSD: spent,
            capUSD: cap
        )
        ToastCenter.shared.enqueue(t)
    }

    func checkProxy() {
        // Prefer a real TCP probe of :7778. The pid file goes stale when the
        // proxy is restarted without rewriting proxy.pid — that falsely
        // painted OFFLINE in the menu.
        if Self.tcpProbeLocalhost(port: 7778, timeoutMs: 150) {
            proxyRunning = true
            return
        }
        let pidURL = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".ai-spending/proxy.pid")
        guard let pidStr = try? String(contentsOf: pidURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              let pid = Int32(pidStr)
        else {
            proxyRunning = false
            return
        }
        proxyRunning = kill(pid, 0) == 0
    }

    /// True if something accepts on 127.0.0.1:port (non-blocking connect).
    private static func tcpProbeLocalhost(port: UInt16, timeoutMs: Int) -> Bool {
        var hints = addrinfo(
            ai_flags: AI_NUMERICHOST,
            ai_family: AF_INET,
            ai_socktype: SOCK_STREAM,
            ai_protocol: IPPROTO_TCP,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo("127.0.0.1", String(port), &hints, &info) == 0, let ai = info else {
            return false
        }
        defer { freeaddrinfo(ai) }
        let fd = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let rc = connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen)
        if rc == 0 { return true }
        if errno != EINPROGRESS { return false }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let pr = poll(&pfd, 1, Int32(timeoutMs))
        guard pr > 0 else { return false }
        var soError: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0 else { return false }
        return soError == 0
    }

    // MARK: - Nav helpers
    func showAccount(_ id: String) { nav = .account(id: id) }
    func showKey(_ accountID: String, _ keyID: String) { nav = .key(accountID: accountID, keyID: keyID) }
    func showHistory() { nav = .history }
    func showSubscription(_ id: String) { nav = .subscription(id: id) }
    func popToOverview() { nav = .overview }
    func popToAccount() {
        if case .key(let aid, _) = nav { nav = .account(id: aid) } else { nav = .overview }
    }

    /// Refresh Session Manager identities + rollups. SM is polled at most every 60s.
    func refreshSubscriptionHub(forceSM: Bool) {
        subscriptionBindings = SubscriptionBindings.load()
        let now = Date()
        if forceSM || now.timeIntervalSince(lastSMRefresh) > 60 {
            lastSMRefresh = now
            // SM fetch is synchronous semaphore on a background-friendly path;
            // keep it off the absolute hot path by only every 60s.
            subscriptionAccounts = SessionManagerClient.buildAccounts(bindings: subscriptionBindings)
            // Preload avatars
            for a in subscriptionAccounts {
                Task { await AvatarCache.shared.ensureLoaded(email: a.email) }
            }
        }
        // Merge key_bindings into prefs for keys that still lack subscriptionId
        var dirty = false
        for (fp, sid) in subscriptionBindings.keyBindings {
            if var pref = keyPrefs.keys[fp], pref.subscriptionId == nil {
                pref.subscriptionId = sid
                keyPrefs.keys[fp] = pref
                dirty = true
            }
        }
        if dirty {
            keyPrefs.save()
            applyKeyPrefsToState()
        }
        let built = SubscriptionRollupBuilder.build(
            accounts: subscriptionAccounts,
            keys: state.byKey,
            bindings: subscriptionBindings
        )
        subscriptionRollups = built.rollups
        // Re-load bindings if builder persisted auto-assigns
        subscriptionBindings = SubscriptionBindings.load()
    }

    func account(id: String) -> AccountState? { state.accounts.first(where: { $0.id == id }) }

    // MARK: - Derived analytics (history-backed)

    private static let isoDayFmt: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .iso8601)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Today's spend for one account (reading history.json — vendor-truth
    /// once reconciled, otherwise empty). Month-to-date for forecast.
    func todaySpend(for accountID: String) -> Double {
        guard let bucket = history[accountID] else { return 0 }
        let today = Self.isoDayFmt.string(from: Date())
        return bucket[today]?.usd ?? 0
    }

    func monthToDateSpend(for accountID: String) -> Double {
        guard let bucket = history[accountID] else { return 0 }
        let prefix = String(Self.isoDayFmt.string(from: Date()).prefix(7)) + "-"
        return bucket
            .filter { $0.key.hasPrefix(prefix) }
            .values
            .reduce(0) { $0 + $1.usd }
    }

    /// Linear projection: MTD ÷ days-elapsed × days-in-month. Returns nil
    /// when there isn't enough data to project meaningfully.
    func forecastEndOfMonth(for accountID: String) -> Double? {
        let mtd = monthToDateSpend(for: accountID)
        guard mtd > 0 else { return nil }
        let cal = Calendar(identifier: .gregorian)
        let now = Date()
        let day = cal.component(.day, from: now)
        guard let range = cal.range(of: .day, in: .month, for: now) else { return nil }
        let daysInMonth = range.count
        return mtd / Double(day) * Double(daysInMonth)
    }

    /// (this 7d / prior 7d − 1). Nil when prior 7d is zero (no
    /// denominator → no meaningful percentage).
    func weekOverWeek(for accountID: String) -> Double? {
        guard let bucket = history[accountID], bucket.count >= 8 else { return nil }
        let cal = Calendar(identifier: .gregorian)
        let today = Date()
        var thisWeek = 0.0
        var lastWeek = 0.0
        for offset in 1...14 {
            guard let d = cal.date(byAdding: .day, value: -offset, to: today) else { continue }
            let key = Self.isoDayFmt.string(from: d)
            if let entry = bucket[key] {
                if offset <= 7 { thisWeek += entry.usd } else { lastWeek += entry.usd }
            }
        }
        guard lastWeek > 0 else { return nil }
        return thisWeek / lastWeek - 1.0
    }

    /// Aggregate forecast across all accounts (sum of per-account
    /// forecasts). Nil when none have data.
    var forecastTotalEndOfMonth: Double? {
        let parts = state.accounts.compactMap { forecastEndOfMonth(for: $0.id) }
        return parts.isEmpty ? nil : parts.reduce(0, +)
    }

    /// Sum of each account's yesterday total minus its muted keys.
    /// Used by the Overview hero so the headline number respects the
    /// operator's per-key discards.
    var displayedTotalsYesterdayUSD: Double {
        state.accounts.reduce(0.0) { $0 + $1.displayedYesterdayUSD }
    }

    /// {date_iso → total_usd} across all accounts, last 90 days. Used by
    /// the History tier heatmap. Stable order isn't required — the view
    /// indexes by date.
    func dailyTotalsAcrossAccounts() -> [String: Double] {
        var out: [String: Double] = [:]
        for (_, days) in history {
            for (d, entry) in days {
                out[d, default: 0] += entry.usd
            }
        }
        return out
    }

    /// Aggregated workspace + key breakdown across all accounts for a
    /// single calendar day. Drives the DayDetailCard's fine-grained
    /// "what was spent on this date" view.
    func dayBreakdown(_ date: String) -> (
        workspaces: [DayBreakdownEntry],
        keys:       [DayBreakdownEntry]
    ) {
        var ws: [DayBreakdownEntry] = []
        var kk: [DayBreakdownEntry] = []
        for (aid, days) in history {
            guard let entry = days[date] else { continue }
            let provider = state.accounts.first { $0.id == aid }?.provider ?? ""
            for w in entry.workspaces where w.usd > 0 {
                // Namespace the row id by account so two accounts with the
                // same workspace_id can't collide in SwiftUI ForEach.
                ws.append(DayBreakdownEntry(
                    id: "\(aid):\(w.id)", label: w.label, tail: "",
                    provider: provider, usd: w.usd
                ))
            }
            for k in entry.keys where k.usd > 0 {
                kk.append(DayBreakdownEntry(
                    id: "\(aid):\(k.id)", label: k.label, tail: k.tail,
                    provider: provider, usd: k.usd
                ))
            }
        }
        return (
            workspaces: ws.sorted { $0.usd > $1.usd },
            keys:       kk.sorted { $0.usd > $1.usd }
        )
    }

    func resetState() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        task.arguments = ["-c", """
import sys, json, os, tempfile
from pathlib import Path
from datetime import date, datetime, timezone
state_dir = Path.home() / ".ai-spending"
state_file = state_dir / "state.json"
# Preserve v2 fields (accounts/totals/errors) — reset only zeros the proxy
# intra-day totals. Vendor-truth lives on its own daily cycle.
existing = {}
try:
    existing = json.loads(state_file.read_text())
except Exception:
    pass
keep_keys = ("schema_version", "accounts", "totals", "errors", "today_estimate", "last_reconciled")
preserved = {k: existing.get(k) for k in keep_keys if k in existing}
state = {
    "date": date.today().isoformat(),
    "total_usd": 0.0, "by_provider": {}, "by_model": {}, "by_key": {},
    "cache_creation_tokens": 0, "cache_read_tokens": 0,
    "last_updated": datetime.now(timezone.utc).isoformat(),
}
state.update({k: v for k, v in preserved.items() if v is not None})
state.setdefault("schema_version", 2)
tmp = tempfile.NamedTemporaryFile(mode="w", dir=state_dir, delete=False, suffix=".tmp")
json.dump(state, tmp, indent=2)
tmp.flush(); os.fsync(tmp.fileno()); tmp.close()
os.replace(tmp.name, state_file)
"""]
        try? task.run()
        task.waitUntilExit()
        reload()
    }

    /// Flip the `enabled` flag on a registry entry by shelling out to the
    /// CLI. After success, force a reload so the popover updates and the
    /// Account Detail tier pops back to Overview if the account is now
    /// hidden. The reconciler's next tick (≤5 min) finalizes the removal
    /// from state.json; this just kicks the UI immediately.
    func setAccountEnabled(_ accountID: String, enabled: Bool) {
        let action = enabled ? "enable" : "disable"
        let projectRoot = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .path
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        task.arguments = ["-m", "registry", action, accountID]
        task.environment = ProcessInfo.processInfo.environment
        var env = task.environment ?? [:]
        env["PYTHONPATH"] = projectRoot
        task.environment = env
        task.currentDirectoryURL = URL(fileURLWithPath: projectRoot)
        try? task.run()
        task.waitUntilExit()

        // Pop nav back so the user isn't stuck on a now-hidden detail page.
        if !enabled, case .account(let aid) = nav, aid == accountID {
            popToOverview()
        }
        if !enabled, case .key(let aid, _) = nav, aid == accountID {
            popToOverview()
        }
        reload()
    }

    /// Mute or unmute a single api_key_id within an account by shelling
    /// out to `python3 -m registry mute|unmute <id> <api_key_id>`. After
    /// the CLI returns, force a reload so the popover updates without
    /// waiting for the next 5s poll. Symmetric to ``setAccountEnabled``.
    func setKeyMuted(_ accountID: String, _ apiKeyID: String, muted: Bool) {
        let action = muted ? "mute" : "unmute"
        let projectRoot = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .path
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        task.arguments = ["-m", "registry", action, accountID, apiKeyID]
        var env = ProcessInfo.processInfo.environment
        env["PYTHONPATH"] = projectRoot
        task.environment = env
        task.currentDirectoryURL = URL(fileURLWithPath: projectRoot)
        try? task.run()
        task.waitUntilExit()

        // If we're sitting on the muted key's KeyDetail page, pop up so
        // the user isn't left on a now-hidden page.
        if muted, case .key(let aid, let kid) = nav, aid == accountID, kid == apiKeyID {
            popToAccount()
        }
        reload()
    }

    // MARK: - Proxy key prefs (subscription vs API, track/hide)

    /// Mark a proxy key as subscription (shadow) or pay-as-you-go API.
    func setProxyKeyKind(_ fingerprint: String, _ kind: KeyBillingKind) {
        var pref = keyPrefs.keys[fingerprint]
            ?? KeyPref.defaultFor(provider: state.byKey.first(where: { $0.id == fingerprint })?.provider ?? "")
        pref.kind = kind
        keyPrefs.keys[fingerprint] = pref
        keyPrefs.save()
        applyKeyPrefsToState()
    }

    /// Track or hide a proxy key from the compact list + tracked totals.
    func setProxyKeyTracked(_ fingerprint: String, _ tracked: Bool) {
        var pref = keyPrefs.keys[fingerprint]
            ?? KeyPref.defaultFor(provider: state.byKey.first(where: { $0.id == fingerprint })?.provider ?? "")
        pref.tracked = tracked
        keyPrefs.keys[fingerprint] = pref
        keyPrefs.save()
        applyKeyPrefsToState()
    }

    func setShowUntrackedKeys(_ show: Bool) {
        keyPrefs.showUntracked = show
        keyPrefs.save()
        objectWillChange.send()
    }

    /// Optional human label for a proxy key (e.g. "Claude Max · primary").
    func setProxyKeyLabel(_ fingerprint: String, _ label: String?) {
        var pref = keyPrefs.keys[fingerprint]
            ?? KeyPref.defaultFor(provider: state.byKey.first(where: { $0.id == fingerprint })?.provider ?? "")
        pref.label = label
        keyPrefs.keys[fingerprint] = pref
        keyPrefs.save()
        applyKeyPrefsToState()
    }

    private func applyKeyPrefsToState() {
        state.byKey = state.byKey.map { entry in
            var e = entry
            let pref = keyPrefs.keys[entry.id] ?? KeyPref.defaultFor(provider: entry.provider)
            e.kind = pref.kind
            e.tracked = pref.tracked
            e.displayLabel = pref.label
            e.subscriptionId = pref.subscriptionId ?? subscriptionBindings.keyBindings[entry.id]
            return e
        }
        // Keep Hub rollups in sync when prefs change
        let built = SubscriptionRollupBuilder.build(
            accounts: subscriptionAccounts,
            keys: state.byKey,
            bindings: subscriptionBindings
        )
        subscriptionRollups = built.rollups
        objectWillChange.send()
    }

    func setKeySubscription(_ fingerprint: String, _ subscriptionId: String?) {
        var pref = keyPrefs.keys[fingerprint]
            ?? KeyPref.defaultFor(provider: state.byKey.first(where: { $0.id == fingerprint })?.provider ?? "")
        pref.subscriptionId = subscriptionId
        keyPrefs.keys[fingerprint] = pref
        keyPrefs.save()
        if let sid = subscriptionId {
            subscriptionBindings.keyBindings[fingerprint] = sid
            subscriptionBindings.save()
        }
        applyKeyPrefsToState()
    }

    /// Real pay-as-you-go dollars today (tracked API keys only).
    /// Prefer ``hubApiUSD`` for Subscription Hub (includes untracked keys with spend).
    var trackedApiUSD: Double {
        state.byKey.filter { $0.tracked && $0.kind == .api }.reduce(0) { $0 + $1.usd }
    }

    /// Subscription shadow (API-rate equivalent) — NOT a bill.
    var trackedSubscriptionShadowUSD: Double {
        state.byKey.filter { $0.tracked && $0.kind == .subscription }.reduce(0) { $0 + $1.usd }
    }

    var trackedSubscriptionTokens: Int {
        state.byKey.filter { $0.tracked && $0.kind == .subscription }.reduce(0) { $0 + $1.tokens }
    }

    // MARK: - Hub aggregates (tracked keys drive day $ + tokens)

    /// Active keys with spend/requests (inventory source).
    var hubKeyInventory: [KeyEntry] {
        state.byKey
            .filter { $0.usd > 0 || $0.requests > 0 }
            .sorted {
                // Tracked first, then burn.
                if $0.tracked != $1.tracked { return $0.tracked && !$1.tracked }
                if abs($0.usd - $1.usd) > 1e-12 { return $0.usd > $1.usd }
                return $0.requests > $1.requests
            }
    }

    /// Keys opted into day consumption (eye on).
    var hubTrackedKeys: [KeyEntry] {
        hubKeyInventory.filter(\.tracked)
    }

    /// Pay-as-you-go $ today for **tracked** API keys only.
    var hubApiUSD: Double {
        hubTrackedKeys.filter { $0.kind == .api }.reduce(0.0) { $0 + $1.usd }
    }

    /// Sum of receipt-backed monthly plan fees across Hub seats (catalog, not key-scoped).
    var hubPlanUSD: Double {
        subscriptionRollups.reduce(0.0) { $0 + $1.planUSD }
    }

    /// Shadow metered $ for **tracked** subscription keys.
    var hubShadowUSD: Double {
        hubTrackedKeys.filter { $0.kind == .subscription }.reduce(0.0) { $0 + $1.usd }
    }

    /// Combined tracked day burn (API real + sub shadow).
    var hubTrackedUSD: Double {
        hubTrackedKeys.reduce(0.0) { $0 + $1.usd }
    }

    /// Tokens today across tracked keys (input + output).
    var hubTrackedTokens: Int {
        hubTrackedKeys.reduce(0) { $0 + $1.tokens }
    }

    var hubTrackedRequests: Int {
        hubTrackedKeys.reduce(0) { $0 + $1.requests }
    }

    var hubTrackedInputTokens: Int {
        hubTrackedKeys.reduce(0) { $0 + $1.inputTokens }
    }

    var hubTrackedOutputTokens: Int {
        hubTrackedKeys.reduce(0) { $0 + $1.outputTokens }
    }

    /// Bulk track/untrack every active key (inventory).
    func setAllActiveKeysTracked(_ tracked: Bool) {
        var dirty = false
        for entry in hubKeyInventory {
            var pref = keyPrefs.keys[entry.id]
                ?? KeyPref.defaultFor(provider: entry.provider)
            if pref.tracked != tracked {
                pref.tracked = tracked
                keyPrefs.keys[entry.id] = pref
                dirty = true
            }
        }
        if dirty {
            keyPrefs.save()
            applyKeyPrefsToState()
        }
    }

    func startProxy() {
        let script = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("proxy/server.py")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        task.arguments = [script.path]
        try? task.run()
    }
}
