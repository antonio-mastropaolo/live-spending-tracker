import AppKit
import Combine
import SwiftUI

@main
struct SpendTrackerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    var body: some Scene {
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private let store = SpendingStore()

    private var flashIntensity: CGFloat = 0
    private var lastTotal: Double = -1
    private var cancellables = Set<AnyCancellable>()
    private var eventMonitor: Any?

    private static let neon  = NSColor(calibratedRed: 0.18, green: 1.0,  blue: 0.34, alpha: 1.0)
    private static let amber = NSColor(calibratedRed: 1.0,  green: 0.62, blue: 0.0,  alpha: 1.0)
    private static let popoverSize = NSSize(width: 400, height: 520)

    private func log(_ msg: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(msg)\n"
        let url = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".ai-spending/spendtracker-launch.log")
        if let data = line.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: url.path),
               let h = try? FileHandle(forWritingTo: url) {
                defer { try? h.close() }
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
        NSLog("SpendTracker %@", msg)
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        log("applicationDidFinishLaunching begin")
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        if #available(macOS 11.0, *) {
            NSWindow.allowsAutomaticWindowTabbing = false
        }
        // Menu-bar-only utility: UI drops from the status item, not a free window.
        let ok = NSApp.setActivationPolicy(.accessory)
        log("setActivationPolicy(.accessory) -> \(ok)")

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.isVisible = true
        item.autosaveName = "SpendTracker.main"
        if let btn = item.button {
            btn.target = self
            btn.action = #selector(togglePopover(_:))
            btn.imagePosition = .imageOnly
            btn.title = ""
            btn.toolTip = "SpendTracker — AI API spend"
            btn.appearsDisabled = false
            btn.image = renderIcon(total: store.state.headlineUSD, stale: store.isStale)
            log("statusItem.button ok")
        } else {
            log("STATUS ITEM BUTTON NIL")
        }
        self.statusItem = item

        // Popover attached under the menu-bar icon — not detachable / not free-floating.
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.appearance = NSAppearance(named: .darkAqua)
        pop.contentSize = Self.popoverSize
        pop.delegate = self
        pop.contentViewController = NSHostingController(
            rootView: MenuBarView()
                .environmentObject(store)
                .frame(width: Self.popoverSize.width, height: Self.popoverSize.height)
        )
        self.popover = pop
        log("popover ready (menu-bar attached, transient)")

        // Debug / proof capture: open popover once after first paint when requested.
        if ProcessInfo.processInfo.environment["SPENDTRACKER_OPEN_POPOVER"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, let btn = self.statusItem?.button else { return }
                self.showPopover(relativeTo: btn)
                self.log("auto-opened popover (SPENDTRACKER_OPEN_POPOVER=1)")
            }
        }

        store.$state
            .combineLatest(store.$isStale)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, isStale in
                guard let self else { return }
                // Menu bar neon = REAL API $ only (OpenRouter etc).
                // Subscription shadow lives in the popover, not the badge.
                let api = self.store.hubApiUSD
                let sub = self.store.hubShadowUSD
                if self.lastTotal >= 0, abs(api - self.lastTotal) > 1e-9 {
                    self.flashIntensity = 1.0
                }
                self.flashIntensity = max(0, self.flashIntensity - 0.25)
                self.lastTotal = api
                if let btn = self.statusItem?.button {
                    btn.image = self.renderIcon(total: api, stale: isStale)
                    btn.title = ""
                    btn.imagePosition = .imageOnly
                    let plan = self.store.hubPlanUSD
                    btn.toolTip = String(
                        format: "API (real) $%.4f · plans $%.0f/mo · shadow ≈$%.2f",
                        api, plan, sub
                    )
                }
                self.statusItem?.isVisible = true
            }
            .store(in: &cancellables)
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let popover, let btn = statusItem?.button else {
            log("togglePopover: missing popover or button")
            return
        }
        if popover.isShown {
            closePopover()
        } else {
            showPopover(relativeTo: btn)
        }
    }

    private func showPopover(relativeTo btn: NSStatusBarButton) {
        guard let popover else { return }
        // Activate so transient popover stays up while interacting.
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: btn.bounds, of: btn, preferredEdge: .minY)
        // Click outside closes (transient helps; global monitor as backup).
        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.closePopover()
        }
        log("popover shown under status item")
    }

    private func closePopover() {
        popover?.performClose(nil)
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    // MARK: - NSPopoverDelegate

    func popoverDidClose(_ notification: Notification) {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    // MARK: - Menu bar icon

    private func renderIcon(total: Double, stale: Bool) -> NSImage {
        let neon = AppDelegate.neon
        let amber = AppDelegate.amber
        let main: NSColor = stale ? amber : neon
        let glow: CGFloat = stale ? 0.5 : (0.65 + 0.35 * flashIntensity)

        let totalStr = String(format: "$%.2f", total)
        let costFont = NSFont.monospacedSystemFont(ofSize: 14, weight: .bold)
        let costShadow = NSShadow()
        costShadow.shadowColor = main.withAlphaComponent(min(1.0, glow * 0.9))
        costShadow.shadowBlurRadius = 3 + 4 * glow
        costShadow.shadowOffset = .zero
        let costAttrs: [NSAttributedString.Key: Any] = [
            .font: costFont,
            .foregroundColor: main,
        ]
        let costSize = (totalStr as NSString).size(withAttributes: costAttrs)

        let circleD: CGFloat = 18
        let gap: CGFloat = 5
        let leftPad: CGFloat = 6
        let rightPad: CGFloat = 7
        let totalW = leftPad + circleD + gap + ceil(costSize.width) + rightPad
        let totalH: CGFloat = 22

        let img = NSImage(size: NSSize(width: totalW, height: totalH))
        img.lockFocus()
        defer { img.unlockFocus() }

        let circleRect = NSRect(x: leftPad, y: (totalH - circleD) / 2, width: circleD, height: circleD)

        let circleShadow = NSShadow()
        circleShadow.shadowColor = main.withAlphaComponent(min(1.0, glow))
        circleShadow.shadowBlurRadius = 5 + 5 * glow
        circleShadow.shadowOffset = .zero
        circleShadow.set()
        main.setFill()
        NSBezierPath(ovalIn: circleRect).fill()

        let clearShadow = NSShadow()
        clearShadow.shadowColor = .clear
        clearShadow.set()

        let dollar = "$" as NSString
        let dollarFont = NSFont.systemFont(ofSize: 13, weight: .black)
        let dollarAttrs: [NSAttributedString.Key: Any] = [
            .font: dollarFont,
            .foregroundColor: NSColor.black.withAlphaComponent(0.92),
        ]
        let dSize = dollar.size(withAttributes: dollarAttrs)
        let dPoint = NSPoint(
            x: circleRect.midX - dSize.width / 2,
            y: circleRect.midY - dSize.height / 2 + 0.5
        )
        dollar.draw(at: dPoint, withAttributes: dollarAttrs)

        let costPoint = NSPoint(
            x: leftPad + circleD + gap,
            y: (totalH - costSize.height) / 2
        )
        NSGraphicsContext.saveGraphicsState()
        costShadow.set()
        (totalStr as NSString).draw(at: costPoint, withAttributes: costAttrs)
        NSGraphicsContext.restoreGraphicsState()

        img.isTemplate = false
        return img
    }
}
