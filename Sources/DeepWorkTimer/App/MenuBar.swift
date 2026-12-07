import SwiftUI

/// The menu bar item and its window. NSStatusItem rather than MenuBarExtra so the window can be opened from code
/// (e.g. when a timer finishes). Idle, nothing runs; during a phase it wakes only when what it shows changes.
@MainActor
final class MenuBarController: NSObject {
    static private(set) var shared: MenuBarController?
    private let timer: TimerModel
    private let popover = PopoverState()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let panel: MenuPanel
    private var clickMonitor: Any?
    private var ticker: Timer?
    private var prefs: PrefObserver?
    private var pendingShrink: DispatchWorkItem?
    private let idealSize: () -> NSSize
    var isOpen: Bool { panel.isVisible }
    init(timer: TimerModel) {
        self.timer = timer
        var fit: (CGFloat) -> Void = { _ in }
        let host = NSHostingController(rootView: PopoverHost(state: popover, fit: { fit($0) }).environment(timer))
        host.sizingOptions = []
        idealSize = { host.sizeThatFits(in: .zero) }
        panel = MenuPanel(contentViewController: host)
        super.init()
        fit = { [weak self] in self?.fit(height: $0) }
        Self.shared = self
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        }
        observeTimer()
        prefs = PrefObserver([.showTimeInMenuBar]) { [weak self] _ in self?.updateButton() }
    }

    // MARK: Opening and closing
    /// `focus: false` shows it without taking the keyboard (used when a timer finishes on its own).
    func show(focus: Bool = true) {
        if !popover.isOpen {
            timer.forgetStaleTitle()
            // The content only exists while the window is open; build it before placing the window.
            popover.isOpen = true
            pendingShrink?.cancel()
            // Its exact size before it's shown, so the first frame is already laid out where it stays.
            panel.setContentSize(idealSize())
            panel.contentViewController?.view.layoutSubtreeIfNeeded()
        }
        position()
        if focus {
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
        } else { panel.orderFrontRegardless() }
        statusItem.button?.highlight(true)
        MusicController.shared.refresh()
        guard clickMonitor == nil else { return }
        // Close on a click anywhere else, like a menu.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    func close() {
        popover.willClose(timer: timer)
        panel.orderOut(nil)
        popover.isOpen = false
        statusItem.button?.highlight(false)
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            close()
            let menu = NSMenu()
            menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit Deep End", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else { isOpen ? close() : show() }
    }
    @objc private func openSettings() { SettingsWindow.show() }
    /// Just under the status item, kept on screen.
    private func position() {
        guard let buttonFrame = statusItem.button?.window?.frame,
              let screen = statusItem.button?.window?.screen ?? NSScreen.main else { return }
        let size = panel.frame.size, visible = screen.visibleFrame
        let x = min(max(buttonFrame.midX - size.width / 2, visible.minX + 8), visible.maxX - size.width - 8)
        panel.setFrameTopLeftPoint(NSPoint(x: x, y: buttonFrame.minY - 6))
    }

    /// The window follows the content's height with its top held under the menu bar. SwiftUI's own window sizing
    /// centres the old content in the new size and slides it, which moves everything; this keeps it still.
    /// Growing happens at once so the content animates into the room; shrinking waits until it has animated away.
    private func fit(height: CGFloat) {
        pendingShrink?.cancel()
        let resize = { [weak self] in
            guard let self, self.panel.frame.height != height else { return }
            let frame = self.panel.frame
            self.panel.setFrame(NSRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height), display: true)
            self.panel.invalidateShadow()
        }
        guard height < panel.frame.height, panel.isVisible else { return resize() }
        let work = DispatchWorkItem { MainActor.assumeIsolated { resize() } }
        pendingShrink = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    // MARK: Status item
    private func observeTimer() {
        withObservationTracking { updateButton() } onChange: { [weak self] in DispatchQueue.main.async { self?.observeTimer() } }
    }
    private func updateButton() {
        guard let button = statusItem.button else { return }
        ticker?.invalidate()
        ticker = nil
        guard timer.phase != .idle else {
            button.image = MenuBarIcon.idle(breakWaiting: timer.pendingBreak != nil)
            button.title = ""
            return
        }
        let showTime = Pref.showTimeInMenuBar.bool
        let title = showTime ? " " + TimerModel.format(timer.remaining()) : ""
        if button.title != title { button.title = title }
        let image = MenuBarIcon.ring(step: MenuBarIcon.step(1 - timer.progress()), paused: timer.isPaused)
        if button.image !== image { button.image = image }
        guard !timer.isPaused, let end = timer.state.endDate else { return }
        // Wake when the next second (or ring step) ticks over, not on a fixed beat.
        let interval = showTime ? 1 : max(1, timer.phaseDuration / Double(MenuBarIcon.steps))
        let left = end.timeIntervalSinceNow
        let next = end.addingTimeInterval(-(left / interval).rounded(.down) * interval + 0.01)
        let ticker = Timer(fire: next, interval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        ticker.tolerance = min(0.1, interval / 10)
        RunLoop.main.add(ticker, forMode: .common)
        self.ticker = ticker
    }

    private func tick() {
        guard let button = statusItem.button else { return }
        if Pref.showTimeInMenuBar.bool { button.title = " " + TimerModel.format(timer.remaining()) }
        let image = MenuBarIcon.ring(step: MenuBarIcon.step(1 - timer.progress()), paused: timer.isPaused)
        if button.image !== image { button.image = image }
    }
}

/// A borderless panel that takes keyboard input without making the app take over the screen.
private final class MenuPanel: NSPanel {
    init(contentViewController: NSViewController) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        self.contentViewController = contentViewController
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    }
    override var canBecomeKey: Bool { true }

    /// Escape closes it, like a menu.
    override func cancelOperation(_ sender: Any?) { MainActor.assumeIsolated { MenuBarController.shared?.close() } }
}

/// Only exists while the popover is open: a closed popover does no work at all.
private struct PopoverHost: View {
    let state: PopoverState
    let fit: (CGFloat) -> Void
    var body: some View {
        if state.isOpen {
            MenuContentView()
                .environment(state)
                // Always its full height: squeezed into the old window for a frame, the rows would pile up and then spring apart.
                .fixedSize(horizontal: false, vertical: true)
                .background(VisualEffectBackground())
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fit($0) }
                // Pinned to the top, so while the window is taller than the content (it shrinks last) nothing moves.
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }
}

private struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Template images for the menu bar: a small ring showing time remaining, each step drawn once and reused.
@MainActor
enum MenuBarIcon {
    static let steps = 100
    private static var cache: [Int: NSImage] = [:]
    private static var idleImages: [Bool: NSImage] = [:]
    static func step(_ remaining: Double) -> Int { Int((remaining * Double(steps)).rounded()) }
    static func idle(breakWaiting: Bool) -> NSImage? {
        if let image = idleImages[breakWaiting] { return image }
        let image = NSImage(systemSymbolName: breakWaiting ? "cup.and.saucer" : "timer", accessibilityDescription: "Deep End")
        image?.isTemplate = true
        idleImages[breakWaiting] = image
        return image
    }

    static func ring(step: Int, paused: Bool) -> NSImage {
        let key = step * 2 + (paused ? 1 : 0)
        if let image = cache[key] { return image }
        let image = ring(remaining: Double(step) / Double(steps), paused: paused)
        cache[key] = image
        return image
    }

    static func ring(remaining: Double, paused: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            let inset = rect.insetBy(dx: 1.75, dy: 1.75)
            let center = NSPoint(x: rect.midX, y: rect.midY)
            let track = NSBezierPath(ovalIn: inset)
            track.lineWidth = 2
            NSColor.black.withAlphaComponent(0.3).setStroke()
            track.stroke()
            if remaining > 0.001 {
                let arc = NSBezierPath()
                arc.appendArc(withCenter: center, radius: inset.width / 2, startAngle: 90,
                              endAngle: 90 - 360 * min(remaining, 0.999), clockwise: true)
                arc.lineWidth = 2
                arc.lineCapStyle = .round
                NSColor.black.setStroke()
                arc.stroke()
            }
            if paused {
                NSColor.black.setFill()
                for x in [center.x - 2.5, center.x + 0.75] {
                    NSBezierPath(roundedRect: NSRect(x: x, y: center.y - 2.5, width: 1.75, height: 5), xRadius: 0.8, yRadius: 0.8).fill()
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
