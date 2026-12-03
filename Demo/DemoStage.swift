#if DEMO
import AppKit
import ScreenCaptureKit
import AVFoundation
import SwiftUI

// The demo: the real DayGlass panel on a stage, filled with made-up tasks. Nothing is read from
// Calendar, Mail or WhatsApp and nothing is written to disk.
//   ./demo.sh                          play with it
//   ./demo.sh --script F --record M    plays script F and records the stage to movie M

@MainActor @Observable
final class DemoScene {
    static let shared = DemoScene()
    var title = "DayGlass"
    var text = "meine kleine To-do-App"
    var chips: [Chip] = []
    var top = false
    var desktop = false
    var cards: [DemoCard] = []
    /// Title prefix of the row shown as hovered (recordings have no real mouse).
    var hovered: String?
    struct Chip: Identifiable { let id: String; let symbol: String; let color: Color; var on = false }
}

struct DemoBackdrop: View {
    let scene = DemoScene.shared
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.07, green: 0.08, blue: 0.20), Color(red: 0.15, green: 0.12, blue: 0.36),
                                    Color(red: 0.07, green: 0.22, blue: 0.38)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color(red: 0.50, green: 0.35, blue: 1)).frame(width: 520).blur(radius: 130).opacity(0.55).offset(x: 330, y: -210)
            Circle().fill(Color(red: 0.15, green: 0.75, blue: 1)).frame(width: 440).blur(radius: 120).opacity(0.50).offset(x: 480, y: 250)
            Circle().fill(Color(red: 1, green: 0.40, blue: 0.65)).frame(width: 340).blur(radius: 130).opacity(0.32).offset(x: 120, y: 120)
            VStack(alignment: .leading, spacing: 14) {
                Text(scene.title)
                    .font(.system(size: 32, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.95)).fixedSize(horizontal: false, vertical: true)
                if !scene.text.isEmpty {
                    Text(scene.text)
                        .font(.system(size: 18, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.65))
                }
                if !scene.cards.isEmpty { DemoCards(cards: scene.cards) }
                if !scene.chips.isEmpty {
                    HStack(spacing: 10) {
                        ForEach(scene.chips) { c in
                            Label(c.id, systemImage: c.symbol)
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 14).padding(.vertical, 9)
                                .background(Capsule().fill(c.on ? AnyShapeStyle(c.color.opacity(0.85)) : AnyShapeStyle(.white.opacity(0.10))))
                                .foregroundStyle(.white.opacity(c.on ? 1 : 0.5))
                                .scaleEffect(c.on ? 1 : 0.95)
                        }
                    }
                    .padding(.top, 8)
                }
            }
            .id(scene.title)
            .transition(.asymmetric(insertion: .offset(y: 26).combined(with: .opacity), removal: .opacity))
            .frame(width: 620, alignment: .leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: scene.top ? .topLeading : .leading)
            .padding(.leading, 70)
            .padding(.top, scene.top ? 70 : 0)
        }
        .clipped()
        .environment(\.colorScheme, .dark)
    }
}

final class StageWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class DemoStage {
    static let shared = DemoStage()
    static let size = NSSize(width: 1280, height: 720)
    static let panel = NSRect(x: 750, y: 34, width: 380, height: 652)
    var window: StageWindow!
    var cursorWindow: NSWindow!
    let cursor = NSImageView()
    var pos = CGPoint(x: 700, y: 760)   // top-left coordinates of the stage
    var recorder: Recorder?
    var scripted: String?
    let note = NoteMirror()
    var glass: NSView!

    func arg(_ n: String) -> String? {
        let a = CommandLine.arguments
        return a.firstIndex(of: n).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil }
    }

    func show() {
        scripted = arg("--script")
        let screen = NSScreen.main!.frame
        let rect = NSRect(x: screen.midX - 640, y: screen.midY - 360, width: 1280, height: 720)
        window = StageWindow(contentRect: rect, styleMask: scripted == nil ? [.titled, .closable] : [.borderless], backing: .buffered, defer: false)
        window.title = "DayGlass Demo"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let root = NSView(frame: NSRect(origin: .zero, size: Self.size))
        let back = NSHostingView(rootView: DemoBackdrop().ignoresSafeArea())
        back.sizingOptions = []
        back.frame = root.bounds
        root.addSubview(back)
        let desk = NSHostingView(rootView: DemoDesktop().ignoresSafeArea())
        desk.sizingOptions = []
        desk.frame = root.bounds
        root.addSubview(desk)
        let glass = NSGlassEffectView(frame: Self.panel)
        self.glass = glass
        glass.cornerRadius = 28
        let host = NSHostingView(rootView: TodoPanelView(store: TodoStore.shared, style: .menu))
        host.sizingOptions = []
        glass.contentView = host
        root.addSubview(glass)
        window.contentView = root
        NSApp.setActivationPolicy(scripted == nil ? .regular : .accessory)
        if scripted != nil {
            window.level = .floating
            // Stays visible when another Space or a full-screen app comes to the front.
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            window.acceptsMouseMovedEvents = true
            window.ignoresMouseEvents = true      // the real mouse must not disturb the recording
        } else {
            for s in ["calendar", "mail", "whatsapp", "note"] { insert(s) }
            insert("extra")
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        guard let file = scripted else { return }

        cursorWindow = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        cursorWindow.level = .screenSaver
        cursorWindow.collectionBehavior = window.collectionBehavior
        cursorWindow.isOpaque = false
        cursorWindow.backgroundColor = .clear
        cursorWindow.hasShadow = false
        cursorWindow.ignoresMouseEvents = true
        cursor.image = NSCursor.arrow.image
        cursor.imageScaling = .scaleProportionallyUpOrDown
        cursorWindow.contentView!.addSubview(cursor)
        cursorWindow.orderFrontRegardless()
        place()
        Task { await run(file); exit(0) }
    }

    // MARK: Made-up tasks

    func insert(_ source: String) {
        let cal = Calendar.current, day = TodoStore.shared.today
        func at(_ h: Int, _ m: Int = 0) -> Date { cal.date(bySettingHour: h, minute: m, second: 0, of: day)! }
        func make(_ t: String, _ s: TodoSource, _ note: String? = nil, _ time: Date? = nil, _ end: Date? = nil) -> TodoItem {
            var i = TodoItem(title: t, note: note, source: s, time: time, day: day)
            i.endTime = end
            i.externalID = s == .note ? "note:\(t.lowercased())" : "demo:\(t)"
            i.attachmentsChecked = true
            return i
        }
        var new: [TodoItem] = []
        switch source {
        case "calendar":
            var a = make("Team-Standup", .calendar, "Videocall", at(9, 30), at(9, 45)); a.calendarName = "Arbeit"
            var b = make("Kaffee mit Mia", .calendar, "Café Central", at(15, 0), at(16, 0)); b.calendarName = "Privat"
            new = [a, b]
        case "mail":
            var a = make("Buch bis Freitag zurückgeben", .mail, "Stadtbibliothek")
            a.attachments = ["/tmp/dayglass-demo/Ausleihe.pdf"]
            new = [a]
        case "whatsapp":
            new = [make("Jonas antworten: Filmabend am Samstag?", .whatsapp, "Fragt, ob 20 Uhr passt")]
        case "gift": new = [make("Geschenk für Mama besorgen", .note)]
        case "extra":
            TodoStore.shared.addRecurring("Vokabeln lernen", rule: .daily, start: day, time: nil)
        default: break
        }
        withAnimation(.spring(duration: 0.5, bounce: 0.25)) { TodoStore.shared.demoInsert(new) }
    }

    // MARK: Cursor

    func place() {
        cursor.frame = NSRect(x: pos.x - 8, y: 720 - pos.y - 38, width: 34, height: 48)
    }

    func glide(to p: CGPoint, _ seconds: Double) async {
        let from = pos, start = CACurrentMediaTime()
        while true {
            let t = min(1, (CACurrentMediaTime() - start) / seconds)
            let e = t * t * (3 - 2 * t)
            pos = CGPoint(x: from.x + (p.x - from.x) * e, y: from.y + (p.y - from.y) * e)
            place()
            if t >= 1 { break }
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    /// Delivers a mouse event to whichever of our windows is under the drawn cursor.
    func send(_ type: NSEvent.EventType) {
        let g = NSPoint(x: window.frame.minX + pos.x, y: window.frame.minY + 720 - pos.y)
        // Popovers first: they sit in front of the stage.
        let target = NSApp.windows.first {
            $0 !== cursorWindow && $0 !== window && $0.isVisible && $0.className.contains("Popover") && $0.frame.contains(g)
        } ?? window!
        let p = target.convertPoint(fromScreen: g)
        guard let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: target.windowNumber, context: nil, eventNumber: 0,
                                         clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else { return }
        NSApp.postEvent(e, atStart: false)
    }

    func press(_ hold: Double) async {
        cursor.alphaValue = 0.6
        send(.leftMouseDown)
        try? await Task.sleep(for: .seconds(hold))
        send(.leftMouseUp)
        cursor.alphaValue = 1
    }

    func type(_ s: String) async {
        for ch in s {
            let w = NSApp.keyWindow ?? window!
            if let tv = w.firstResponder as? NSTextView { tv.insertText(String(ch), replacementRange: tv.selectedRange()) }
            try? await Task.sleep(for: .milliseconds(38))
        }
    }

    func key(_ code: UInt16, _ chars: String) {
        let w = NSApp.keyWindow ?? window!
        for t in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: w.windowNumber, context: nil, characters: chars,
                                        charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }
        }
    }

    // MARK: Script

    func run(_ file: String) async {
        let lines = (try? String(contentsOfFile: file, encoding: .utf8))?.components(separatedBy: "\n") ?? []
        try? await Task.sleep(for: .seconds(1))
        if let out = arg("--record") {
            recorder = Recorder()
            do { try await recorder!.start(stage: window.frame, to: URL(fileURLWithPath: out)) } catch { print("record:", error); exit(1) }
        }
        let begin = CACurrentMediaTime()
        let scene = DemoScene.shared
        for line in lines where !line.hasPrefix("#") && !line.isEmpty {
            let cmd = line.prefix { $0 != " " }
            let rest = String(line.dropFirst(cmd.count + 1))
            let n = rest.split(separator: " ").compactMap { Double($0) }
            print(String(format: "%.2f", CACurrentMediaTime() - begin), line)
            switch cmd {
            case "wait": try? await Task.sleep(for: .seconds(n[0]))
            case "move": await glide(to: CGPoint(x: n[0], y: n[1]), n.count > 2 ? n[2] : 0.6)
            case "click": await press(0.07)
            case "hold": await press(n[0])
            case "type": await type(rest)
            case "hover": scene.hovered = rest.isEmpty ? nil : rest
            case "notes": await note.show(rest, in: window.contentView!)
            case "notesoff": await note.hide()
            case "return": key(36, "\r")
            case "escape": key(53, "\u{1B}")
            case "insert": insert(rest)
            case "check": TodoStore.shared.toggle(TodoStore.shared.todayItems.first { $0.title.hasPrefix(rest) }!.id)
            case "pin": if let i = TodoStore.shared.todayItems.first(where: { $0.title.hasPrefix(rest) }) { withAnimation(.snappy) { TodoStore.shared.togglePin(i.id) } }
            case "color":
                let p = rest.split(separator: " ", maxSplits: 1).map(String.init)
                if let i = TodoStore.shared.todayItems.first(where: { $0.title.hasPrefix(p[1]) }) {
                    withAnimation(.snappy) { TodoStore.shared.setColor(i.id, TaskColor(rawValue: p[0])) }
                }
            case "cards": withAnimation(.spring(duration: 0.5)) { scene.cards = DemoCard.all }
            case "card": withAnimation(.spring(duration: 0.5, bounce: 0.2)) { if let i = scene.cards.firstIndex(where: { $0.id == rest }) { scene.cards[i].shown = true } }
            case "fly": withAnimation(.easeIn(duration: 0.5)) { if let i = scene.cards.firstIndex(where: { $0.id == rest }) { scene.cards[i].gone = true } }
            case "chips":
                scene.chips = [.init(id: "Kalender", symbol: "calendar", color: .red), .init(id: "Mail", symbol: "envelope.fill", color: .blue),
                               .init(id: "WhatsApp", symbol: "message.fill", color: .green), .init(id: "Notizen", symbol: "note.text", color: .orange)]
            case "chip": withAnimation(.snappy) { if let i = scene.chips.firstIndex(where: { $0.id == rest }) { scene.chips[i].on = true } }
            case "say":
                let p = rest.components(separatedBy: "|")
                let top = p.count > 3
                withAnimation(.spring(duration: 0.55)) {
                    scene.chips = []; scene.cards = []; scene.top = top
                    scene.title = p[1].replacingOccurrences(of: "/", with: "\n"); scene.text = p[2].replacingOccurrences(of: "//", with: "\n")
                }
            case "desktop":
                withAnimation(.easeInOut(duration: 0.6)) { scene.desktop = rest == "on" }
                NSAnimationContext.beginGrouping()
                NSAnimationContext.current.duration = 0.6
                NSAnimationContext.current.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                glass.animator().frame = rest == "on" ? NSRect(x: 798, y: 132, width: 332, height: 510) : Self.panel
                NSAnimationContext.endGrouping()
            case "syncnotes": Task { if let e = await TodoStore.shared.syncNotes() { print("notes:", e) } }
            case "untilnotes":
                for _ in 0..<600 where !TodoStore.shared.items.contains(where: { $0.title.hasPrefix("Pizza") }) { try? await Task.sleep(for: .milliseconds(100)) }
            case "shell":   // runs to the end before the script goes on
                _ = try? await Shell.run("/bin/zsh", ["-c", rest], timeout: 90)
            case "shot": try? await recorder?.shot(to: rest)
            default: print("?", line)
            }
        }
        await recorder?.stop()
    }
}

/// Shows one Apple Notes window live on the stage, so that nothing else from Notes is ever filmed.
final class NoteMirror: NSObject, SCStreamOutput, @unchecked Sendable {
    private let layer = AVSampleBufferDisplayLayer()
    private var view: NSView?
    private var stream: SCStream?

    @MainActor func show(_ title: String, in root: NSView) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let w = content.windows.first(where: {
                $0.owningApplication?.bundleIdentifier == "com.apple.Notes" && $0.title == title && $0.frame.height > 150
            }) else { print("note window not found"); return }
            print("note window", w.frame)
            let c = SCStreamConfiguration()
            c.width = Int(w.frame.width * 2); c.height = Int(w.frame.height * 2)
            c.showsCursor = false
            c.ignoreShadowsSingleWindow = true
            let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: w), configuration: c, delegate: nil)
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
            try await s.startCapture()
            stream = s
            let width = 520.0, height = width * w.frame.height / w.frame.width
            let v = NSView(frame: NSRect(x: 70, y: 720 - 290 - height, width: width, height: height))
            v.wantsLayer = true
            v.layer?.shadowColor = .black
            v.layer?.shadowOpacity = 0.5
            v.layer?.shadowRadius = 24
            v.layer?.shadowOffset = CGSize(width: 0, height: -8)
            v.layer?.masksToBounds = false
            layer.frame = v.bounds
            layer.cornerRadius = 26
            layer.masksToBounds = true
            v.layer?.addSublayer(layer)
            v.alphaValue = 0
            root.addSubview(v)
            v.animator().alphaValue = 1
            view = v
        } catch { print("note:", error) }
    }

    @MainActor func hide() async {
        view?.animator().alphaValue = 0
        try? await stream?.stopCapture()
        try? await Task.sleep(for: .milliseconds(300))
        view?.removeFromSuperview()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sb.isValid, CMSampleBufferGetImageBuffer(sb) != nil else { return }
        if let a = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) as? [NSMutableDictionary] {
            a.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        layer.sampleBufferRenderer.enqueue(sb)
    }
}

/// Records only this app's windows (plus nothing else on the screen).
final class Recorder: NSObject, SCStreamOutput, @unchecked Sendable {
    private var stream: SCStream!
    private var writer: AVAssetWriter!
    private var input: AVAssetWriterInput!
    private var filter: SCContentFilter!
    private var config = SCStreamConfiguration()
    private var first = true
    private let queue = DispatchQueue(label: "rec")

    @MainActor func start(stage: NSRect, to url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let pid = ProcessInfo.processInfo.processIdentifier
        guard let app = content.applications.first(where: { $0.processID == pid }),
              let screen = NSScreen.main,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let display = content.displays.first(where: { $0.displayID == id }) else { throw NSError(domain: "demo", code: 1) }
        filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        config.sourceRect = CGRect(x: stage.minX - screen.frame.minX, y: screen.frame.maxY - stage.maxY, width: stage.width, height: stage.height)
        config.width = 2560; config.height = 1440
        config.showsCursor = false
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 2560, AVVideoHeightKey: 1440,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 30_000_000]])
        input.expectsMediaDataInRealTime = true
        writer.add(input)
        writer.startWriting()
        stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sb.isValid, let a = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = a[.status] as? Int, raw == SCFrameStatus.complete.rawValue else { return }
        if first { writer.startSession(atSourceTime: sb.presentationTimeStamp); first = false }
        if input.isReadyForMoreMediaData { input.append(sb) }
    }

    func shot(to path: String) async throws {
        let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let rep = NSBitmapImageRep(cgImage: img)
        try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    func stop() async {
        try? await stream.stopCapture()
        input.markAsFinished()
        await writer.finishWriting()
    }
}
#endif
