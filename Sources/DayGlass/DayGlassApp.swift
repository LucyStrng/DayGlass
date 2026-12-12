import AppKit
import SwiftUI

@main
struct DayGlassApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = TodoStore.shared

    var body: some Scene {
        MenuBarExtra {
            TodoPanelView(store: store, style: .menu)
                .frame(width: 360, height: 540)
        } label: {
            let open = store.openCount
            Image(systemName: open == 0 ? "checkmark.circle" : "checklist")
            if open > 0 { Text("\(open)") }
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = TodoStore.shared
    private var desktopPanel: DesktopPanel?
    private var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        #if DEMO
        DemoStage.shared.show()
        return
        #endif

        store.onDesktopWidgetChange = { [weak self] show in self?.setDesktopWidget(visible: show) }
        setDesktopWidget(visible: store.showDesktopWidget)

        // Every 2 minutes: sync the Notes list and check whether today's import is due.
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { _ in
            Task { @MainActor in TodoStore.shared.tick() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in TodoStore.shared.tick() }
        }
        if Reminders.enabled { Reminders.requestPermission() }
        store.tick()
        if !Setup.isDone { SetupWindow.shared.show() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        WhatsAppBridge.shared.stop()
    }

    private func setDesktopWidget(visible: Bool) {
        if visible {
            if desktopPanel == nil { desktopPanel = DesktopPanel(store: store) }
            desktopPanel?.orderFrontRegardless()
        } else {
            desktopPanel?.orderOut(nil)
        }
    }
}

/// A borderless glass panel that sits on the desktop, behind normal windows, on every Space.
final class DesktopPanel: NSPanel {
    init(store: TodoStore) {
        let size = NSSize(width: 350, height: 560)
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        level = Self.desktopLevel
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        isMovableByWindowBackground = false   // moved by its header instead, so rows can be dragged
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false

        let glass = NSGlassEffectView()
        glass.cornerRadius = 28
        glass.style = .regular
        let host = NSHostingView(rootView: TodoPanelView(store: store, style: .desktop))
        host.sizingOptions = []
        glass.contentView = host
        contentView = glass

        setFrameAutosaveName("DayGlassDesktopWidget")
        if !setFrameUsingName("DayGlassDesktopWidget"), let screen = NSScreen.main {
            let visible = screen.visibleFrame
            setFrameOrigin(NSPoint(x: visible.maxX - size.width - 28, y: visible.maxY - size.height - 28))
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    // MARK: Coming to the front

    /// Resting place: on the desktop, behind all windows.
    static let desktopLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
    private var clickElsewhere: Any?

    /// A click on the widget brings it (and its popovers) in front of other windows, even when a
    /// window half covers it.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown { raise() }
        super.sendEvent(event)
    }

    private func raise() {
        guard level != .floating else { return }
        level = .floating
        orderFrontRegardless()
        // The next click in another app sends it back to the desktop.
        clickElsewhere = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.lower() }
        }
    }

    private func lower() {
        if let clickElsewhere { NSEvent.removeMonitor(clickElsewhere) }
        clickElsewhere = nil
        level = Self.desktopLevel
    }
}
