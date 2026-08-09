# Subscription Hub — plan fees, Kimi/Grok, key heatmap

**Status:** implemented 2026-08-09  
**App:** SpendTracker (`live-spending-tracker`)

## Decisions (receipt-backed)

- Dollar model **C**: plan fee (real bill) + shadow (API-rate, not a bill) + utilization %.
- Claude Max **20× = $200/mo** from Anthropic Stripe PDFs (not $100).
- Seats: amastro1996, aura.se.lab, antoniomastropaolo1, **amastropaolo@wm.edu** (all Max 20×).
- antoniomastropaolo1 is **Max**, not Team (invoice line item).
- Kimi membership **$199**, SuperGrok Heavy promo **$99** (operator audit Aug 2026).
- OpenRouter = pure API bill (credit top-ups).
- Hub metrics ignore `tracked:false` prefs so the UI cannot zero itself.

## Files

- `SpendTrackerApp/Sources/SubscriptionCatalog.swift` — PlanCatalog, seeded seats
- `SpendTrackerApp/Sources/SubscriptionHubView.swift` — tiles, cards, key heatmap
- `SpendTrackerApp/Sources/SpendingStore.swift` — hubApiUSD / hubPlanUSD / hubShadowUSD
- `~/.ai-spending/subscription_bindings.json` — monthly_fees + plan_labels

## Totals expected at open

SUB PLANS ≈ **$1,098/mo** (4×$200 + $199 + $99).  
API BILL / SUB SHADOW from live proxy state.
