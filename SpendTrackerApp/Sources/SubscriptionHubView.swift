import SwiftUI

// MARK: - Hub overview (email-first subscription list)

struct SubscriptionHubOverview: View {
    @EnvironmentObject private var store: SpendingStore
    @State private var showAccounts = false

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

            // Dual metric tiles
            HubMetricTiles(
                apiUSD: store.trackedApiUSD,
                subUSD: store.trackedSubscriptionShadowUSD,
                emailCount: store.subscriptionRollups.count
            )

            // By email
            HStack(spacing: 8) {
                Image(systemName: "envelope.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.labelSoft)
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.white.opacity(0.05))
                    )
                Text("Accounts by email")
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

            // API keys (pay-as-you-go)
            let apiKeys = store.state.byKey.filter { $0.kind == .api && ($0.tracked || store.keyPrefs.showUntracked) && ($0.usd > 0 || $0.requests > 0) }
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
                    Text("API keys")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.labelSoft)
                    Spacer()
                    Text(formatSpendUSD(store.trackedApiUSD))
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
                        Image(systemName: rollup.account.isGmail ? "envelope.fill" : "building.2.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(width: 16, height: 16)
                            .background(Circle().fill(Color(white: 0.12)))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
                            .offset(x: 3, y: 3)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text(rollup.account.email)
                            .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(Palette.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 5) {
                            MetaChip(icon: "sparkles", text: rollup.account.plan, accent: true)
                            MetaChip(icon: "key.fill", text: "\(rollup.keys.count)", accent: false)
                            MetaChip(icon: "circle.grid.3x3.fill", text: compactTokens(rollup.tokens), accent: false)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .trailing, spacing: 3) {
                        Text(approxMoney(rollup.usd))
                            .font(.system(size: 16, weight: .bold, design: .monospaced))
                            .foregroundStyle(Palette.amber)
                            .shadow(color: Palette.amber.opacity(0.25), radius: 8)
                        HStack(spacing: 3) {
                            Image(systemName: "circle.lefthalf.filled")
                                .font(.system(size: 9))
                            Text("not a bill")
                                .font(.system(size: 9.5))
                        }
                        .foregroundStyle(Palette.labelMuted)
                    }
                }

                // Share bar
                HStack(spacing: 8) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.06))
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [Color(red: 0.77, green: 0.54, blue: 0.16), Palette.amber],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: max(4, geo.size.width * min(rollup.shareOfTotal, 1)))
                                .shadow(color: Palette.amber.opacity(0.4), radius: 4)
                        }
                    }
                    .frame(height: 4)
                    Text("\(Int((rollup.shareOfTotal * 100).rounded()))%")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Palette.labelMuted)
                        .frame(width: 32, alignment: .trailing)
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.12), Color(white: 0.09)],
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

    private func approxMoney(_ usd: Double) -> String {
        "≈" + formatSpendUSD(usd)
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
    let subUSD: Double
    let emailCount: Int

    var body: some View {
        HStack(spacing: 8) {
            metricTile(
                icon: "creditcard.fill",
                label: "API BILL",
                value: formatSpendUSD(apiUSD),
                subtitle: "pay-as-you-go · real $",
                accent: Palette.cyan,
                isAPI: true
            )
            metricTile(
                icon: "sparkles",
                label: "SUB SHADOW",
                value: "≈" + formatSpendUSD(subUSD),
                subtitle: "\(emailCount) emails · not a bill",
                accent: Palette.amber,
                isAPI: false
            )
        }
    }

    private func metricTile(icon: String, label: String, value: String, subtitle: String, accent: Color, isAPI: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(accent.opacity(0.15))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(accent.opacity(0.25), lineWidth: 0.5)
                    )
                Text(label)
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(Palette.labelMuted)
            }
            Text(value)
                .font(.system(size: 20, weight: .bold, design: .monospaced))
                .foregroundStyle(isAPI ? Color.white.opacity(0.92) : Palette.amber)
                .monospacedDigit()
                .minimumScaleFactor(0.7)
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 10))
                .foregroundStyle(Palette.labelMuted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: isAPI
                            ? [Color(red: 0.10, green: 0.14, blue: 0.22), Color(white: 0.08)]
                            : [Color(red: 0.16, green: 0.12, blue: 0.07), Color(white: 0.08)],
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
                    Text("No tracked keys bound to this email yet.")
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
