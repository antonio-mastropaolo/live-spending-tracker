import SwiftUI

// MARK: - Hub overview (email-first subscription list)

struct SubscriptionHubOverview: View {
    @EnvironmentObject private var store: SpendingStore
    @State private var showAccounts = false
    @State private var showAllKeys = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(white: 0.18), Color(white: 0.12)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 32, height: 32)
                    Image(systemName: "circle.grid.cross.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.cyan)
                }
                Text("Subscription Hub")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Palette.textPrimary)
                Spacer(minLength: 6)
                LivePulsePill(running: store.proxyRunning, stale: store.isStale)
            }

            // Triple metric tiles: API bill · plan fees · shadow
            HubMetricTiles(
                apiUSD: store.hubApiUSD,
                planUSD: store.hubPlanUSD,
                shadowUSD: store.hubShadowUSD,
                emailCount: store.subscriptionRollups.count
            )

            // By email / product
            HStack(spacing: 8) {
                Image(systemName: "envelope.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.labelSoft)
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.white.opacity(0.05))
                    )
                Text("Plans by email")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Palette.labelSoft)
                Spacer()
                Text("\(store.subscriptionRollups.count)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Palette.labelMuted)
            }

            if store.subscriptionRollups.isEmpty {
                Text("No email subscriptions yet. Open Session Manager with Claude sessions, or check ~/.ai-spending/subscription_bindings.json")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.labelMuted)
                    .padding(.vertical, 8)
            } else {
                ForEach(store.subscriptionRollups) { roll in
                    SubscriptionEmailCard(rollup: roll) {
                        store.showSubscription(roll.account.id)
                    }
                }
            }

            // Key inventory heatmap (most used first)
            let inventory = store.hubKeyInventory
            if !inventory.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "chart.bar.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.cyan)
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Palette.cyan.opacity(0.12))
                        )
                    Text("Key inventory")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.labelSoft)
                    Spacer()
                    Text("\(inventory.count) keys")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(Palette.labelMuted)
                    Button {
                        showAllKeys.toggle()
                    } label: {
                        Text(showAllKeys ? "top 8" : "all")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Palette.cyan)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)

                KeyUsageHeatmap(keys: showAllKeys ? inventory : Array(inventory.prefix(8)))
            }

            // API keys (pay-as-you-go) summary strip
            let apiKeys = store.state.byKey.filter {
                $0.kind == .api && ($0.usd > 0 || $0.requests > 0)
            }
            if !apiKeys.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "creditcard.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.cyan)
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Palette.cyan.opacity(0.12))
                        )
                    Text("API keys (real $)")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.labelSoft)
                    Spacer()
                    Text(formatSpendUSD(store.hubApiUSD))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Palette.cyan)
                }
                .padding(.top, 4)

                VStack(spacing: 0) {
                    ForEach(apiKeys.sorted { $0.usd > $1.usd }) { k in
                        QuickKeyRow(entry: k)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Palette.cardFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Palette.stroke, lineWidth: 0.5)
                )
            }

            // Vendor accounts
            DisclosureGroup(isExpanded: $showAccounts) {
                VStack(alignment: .leading, spacing: 0) {
                    if store.state.accounts.isEmpty {
                        Text("No vendor accounts yet")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.labelMuted)
                            .padding(8)
                    } else {
                        ForEach(store.state.accounts) { acct in
                            AccountRow(account: acct, total: max(store.displayedTotalsYesterdayUSD, 0.0001))
                        }
                    }
                    HistoryLinkButton()
                        .padding(.top, 6)
                }
                .padding(.top, 4)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "building.2.fill")
                        .font(.system(size: 11))
                    Text("Vendor cost accounts & history")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(Palette.labelSoft)
            }
            .tint(Palette.labelMuted)
        }
    }
}

// MARK: - Key usage heatmap

private struct KeyUsageHeatmap: View {
    let keys: [KeyEntry]

    private var maxUSD: Double {
        max(keys.map(\.usd).max() ?? 0.0001, 0.0001)
    }

    private var maxReq: Int {
        max(keys.map(\.requests).max() ?? 1, 1)
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(keys.enumerated()), id: \.element.id) { idx, k in
                HStack(spacing: 8) {
                    // Heat cell
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(heatColor(for: k))
                        .frame(width: 14, height: 14)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(k.displayLabel ?? "…\(k.tail)")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Palette.textPrimary)
                                .lineLimit(1)
                            Text(k.provider)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(Palette.labelMuted)
                            if k.kind == .subscription {
                                Text("shadow")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(Palette.amber)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Palette.amber.opacity(0.12)))
                            }
                        }
                        // Mini heat bar
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.06))
                                Capsule()
                                    .fill(heatColor(for: k))
                                    .frame(width: max(3, geo.size.width * intensity(for: k)))
                            }
                        }
                        .frame(height: 3)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .trailing, spacing: 1) {
                        Text(k.kind == .subscription ? "≈" + formatSpendUSD(k.usd) : formatSpendUSD(k.usd))
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(k.kind == .subscription ? Palette.amber : Palette.cyan)
                        Text("\(k.requests) req · \(compactTokens(k.tokens))")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(Palette.labelMuted)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                if idx < keys.count - 1 {
                    Rectangle().fill(Color.white.opacity(0.05)).frame(height: 0.5)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Palette.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Palette.stroke, lineWidth: 0.5)
        )
    }

    private func intensity(for k: KeyEntry) -> Double {
        // Blend $ and request volume so zero-priced sub keys still light up.
        let u = min(1, k.usd / maxUSD)
        let r = min(1, Double(k.requests) / Double(maxReq))
        return max(u, r * 0.85)
    }

    private func heatColor(for k: KeyEntry) -> Color {
        let t = intensity(for: k)
        // Cool → hot: deep blue → cyan → amber → red
        if t < 0.25 {
            return Color(red: 0.15, green: 0.25, blue: 0.45).opacity(0.5 + t)
        } else if t < 0.5 {
            return Palette.cyan.opacity(0.35 + t * 0.5)
        } else if t < 0.8 {
            return Palette.amber.opacity(0.45 + t * 0.4)
        } else {
            return Color(red: 0.95, green: 0.35, blue: 0.25).opacity(0.55 + t * 0.35)
        }
    }

    private func compactTokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1_000) }
        return "\(n)"
    }
}

// MARK: - Email card

private struct SubscriptionEmailCard: View {
    let rollup: SubscriptionRollup
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 11) {
                    AccountAvatarView(
                        email: rollup.account.email,
                        size: 48,
                        colorIndex: rollup.account.colorIndex,
                        monogram: rollup.account.monogram
                    )
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: badgeIcon)
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(width: 16, height: 16)
                            .background(Circle().fill(Color(white: 0.12)))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
                            .offset(x: 3, y: 3)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text(displayEmail)
                            .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(Palette.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 5) {
                            MetaChip(icon: rollup.account.product.systemImage, text: rollup.account.plan, accent: true)
                            MetaChip(icon: "key.fill", text: "\(rollup.keys.count)", accent: false)
                            if rollup.tokens > 0 {
                                MetaChip(icon: "circle.grid.3x3.fill", text: compactTokens(rollup.tokens), accent: false)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .trailing, spacing: 3) {
                        // Real plan fee (receipt-backed)
                        Text(formatSpendUSD(rollup.planUSD))
                            .font(.system(size: 16, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color(red: 0.55, green: 0.92, blue: 0.72))
                            .shadow(color: Color(red: 0.55, green: 0.92, blue: 0.72).opacity(0.2), radius: 8)
                        Text("plan / mo")
                            .font(.system(size: 9))
                            .foregroundStyle(Palette.labelMuted)
                        if rollup.shadowUSD > 0.0001 || rollup.requests > 0 {
                            Text("≈" + formatSpendUSD(rollup.shadowUSD))
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Palette.amber)
                            Text(utilLabel)
                                .font(.system(size: 9))
                                .foregroundStyle(Palette.labelMuted)
                        } else {
                            HStack(spacing: 3) {
                                Image(systemName: "circle.lefthalf.filled")
                                    .font(.system(size: 9))
                                Text("no shadow yet")
                                    .font(.system(size: 9.5))
                            }
                            .foregroundStyle(Palette.labelMuted)
                        }
                    }
                }

                // Utilization bar (shadow vs plan fee) — not share of total
                HStack(spacing: 8) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.06))
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: utilBarColors,
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: max(4, geo.size.width * min(max(rollup.utilization, 0.02), 1.2) / 1.2))
                                .shadow(color: Palette.amber.opacity(0.35), radius: 4)
                        }
                    }
                    .frame(height: 4)
                    Text(utilPct)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Palette.labelMuted)
                        .frame(width: 40, alignment: .trailing)
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: cardGradient,
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
    }

    private var displayEmail: String {
        let e = rollup.account.email
        // Friendlier labels for synthetic Kimi/Grok seats
        if rollup.account.product == .kimi { return "Kimi · \(e)" }
        if rollup.account.product == .grok { return "Grok · \(e)" }
        return e
    }

    private var badgeIcon: String {
        switch rollup.account.product {
        case .kimi: return "moon.stars.fill"
        case .grok: return "bolt.fill"
        default:
            return rollup.account.isGmail || rollup.account.email.contains("@")
                ? "envelope.fill" : "building.2.fill"
        }
    }

    private var cardGradient: [Color] {
        switch rollup.account.product {
        case .kimi:
            return [Color(red: 0.12, green: 0.10, blue: 0.18), Color(white: 0.09)]
        case .grok:
            return [Color(red: 0.14, green: 0.12, blue: 0.08), Color(white: 0.09)]
        default:
            return [Color(white: 0.12), Color(white: 0.09)]
        }
    }

    private var utilLabel: String {
        if rollup.planUSD < 0.01 { return "not a bill" }
        let pct = Int((rollup.utilization * 100).rounded())
        return "\(pct)% of plan value"
    }

    private var utilPct: String {
        if rollup.planUSD < 0.01 { return "—" }
        return "\(Int((rollup.utilization * 100).rounded()))%"
    }

    private var utilBarColors: [Color] {
        if rollup.utilization >= 1.0 {
            return [Color(red: 0.85, green: 0.25, blue: 0.2), Palette.amber]
        }
        return [Color(red: 0.77, green: 0.54, blue: 0.16), Palette.amber]
    }

    private func compactTokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1_000) }
        return "\(n)"
    }
}

private struct MetaChip: View {
    let icon: String
    let text: String
    var accent: Bool = false

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
            Text(text)
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(accent ? Palette.amber : Palette.labelSoft)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(accent ? Palette.amber.opacity(0.12) : Color.white.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(accent ? Palette.amber.opacity(0.22) : Color.white.opacity(0.07), lineWidth: 0.5)
        )
    }
}

// MARK: - Metric tiles

private struct HubMetricTiles: View {
    let apiUSD: Double
    let planUSD: Double
    let shadowUSD: Double
    let emailCount: Int

    var body: some View {
        HStack(spacing: 8) {
            metricTile(
                icon: "creditcard.fill",
                label: "API BILL",
                value: formatSpendUSD(apiUSD),
                subtitle: "pay-as-you-go · real $",
                accent: Palette.cyan,
                style: .api
            )
            metricTile(
                icon: "sparkles",
                label: "SUB PLANS",
                value: formatSpendUSD(planUSD),
                subtitle: "\(emailCount) seats · real bill",
                accent: Color(red: 0.55, green: 0.92, blue: 0.72),
                style: .plan
            )
            metricTile(
                icon: "circle.lefthalf.filled",
                label: "SUB SHADOW",
                value: "≈" + formatSpendUSD(shadowUSD),
                subtitle: "API-rate · not a bill",
                accent: Palette.amber,
                style: .shadow
            )
        }
    }

    private enum TileStyle { case api, plan, shadow }

    private func metricTile(
        icon: String,
        label: String,
        value: String,
        subtitle: String,
        accent: Color,
        style: TileStyle
    ) -> some View {
        let bg: [Color] = {
            switch style {
            case .api: return [Color(red: 0.10, green: 0.14, blue: 0.22), Color(white: 0.08)]
            case .plan: return [Color(red: 0.08, green: 0.16, blue: 0.13), Color(white: 0.08)]
            case .shadow: return [Color(red: 0.16, green: 0.12, blue: 0.07), Color(white: 0.08)]
            }
        }()
        let valueColor: Color = {
            switch style {
            case .api: return Color.white.opacity(0.92)
            case .plan: return Color(red: 0.55, green: 0.92, blue: 0.72)
            case .shadow: return Palette.amber
            }
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(accent.opacity(0.15))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(accent.opacity(0.25), lineWidth: 0.5)
                    )
                Text(label)
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(Palette.labelMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .monospaced))
                .foregroundStyle(valueColor)
                .monospacedDigit()
                .minimumScaleFactor(0.65)
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 9))
                .foregroundStyle(Palette.labelMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: bg,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(accent.opacity(0.25), lineWidth: 0.5)
        )
    }
}

private struct LivePulsePill: View {
    let running: Bool
    let stale: Bool

    var body: some View {
        let ok = running && !stale
        let color: Color = !running ? Palette.danger : (stale ? Palette.amber : Palette.neon)
        let label = !running ? "Offline" : (stale ? "Stale" : "Live")
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .shadow(color: ok ? color.opacity(0.6) : .clear, radius: 4)
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            Capsule().fill(color.opacity(0.10))
        )
        .overlay(
            Capsule().strokeBorder(color.opacity(0.22), lineWidth: 0.5)
        )
    }
}

// MARK: - Subscription detail

struct SubscriptionDetailView: View {
    let subscriptionID: String
    @EnvironmentObject private var store: SpendingStore

    private var rollup: SubscriptionRollup? {
        store.subscriptionRollups.first(where: { $0.account.id == subscriptionID })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Button {
                    store.popToOverview()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.labelSoft)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Palette.cardFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Palette.stroke, lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)

                if let r = rollup {
                    AccountAvatarView(
                        email: r.account.email,
                        size: 28,
                        colorIndex: r.account.colorIndex,
                        monogram: r.account.monogram
                    )
                    Text(r.account.email)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                LivePulsePill(running: store.proxyRunning, stale: store.isStale)
            }

            if let r = rollup {
                SubscriptionEmailCard(rollup: r) {}
                    .disabled(true)

                // Plan fee callout
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PLAN FEE")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Palette.labelMuted)
                        Text(formatSpendUSD(r.planUSD) + "/mo")
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color(red: 0.55, green: 0.92, blue: 0.72))
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("SHADOW TODAY")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Palette.labelMuted)
                        Text("≈" + formatSpendUSD(r.shadowUSD))
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .foregroundStyle(Palette.amber)
                    }
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Palette.cardFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Palette.stroke, lineWidth: 0.5)
                )

                HStack(spacing: 8) {
                    Image(systemName: "key.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.labelSoft)
                    Text("Keys on this email")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.labelSoft)
                    Spacer()
                    Text("\(r.keys.count)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Palette.labelMuted)
                }

                if r.keys.isEmpty {
                    Text(r.account.isExternalProduct
                         ? "No proxy keys for this product yet (plan fee still counted)."
                         : "No tracked keys bound to this email yet.")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.labelMuted)
                } else {
                    VStack(spacing: 0) {
                        ForEach(r.keys) { k in
                            QuickKeyRow(entry: k)
                            if k.id != r.keys.last?.id {
                                Rectangle().fill(Color.white.opacity(0.05)).frame(height: 0.5)
                            }
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Palette.cardFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Palette.stroke, lineWidth: 0.5)
                    )
                }
            } else {
                Text("Subscription not found.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.labelMuted)
            }

            FooterButtons()
        }
        .padding(14)
    }
}
