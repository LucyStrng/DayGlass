import AppKit
import EventKit
import SwiftUI

/// Which sources DayGlass may read. On a new Mac everything is off until the user switches it on
/// in the setup window, so nothing is read before they know what happens with it.
enum Setup {
    enum Source: String { case calendar, notes, mail }

    static func isOn(_ s: Source) -> Bool { UserDefaults.standard.bool(forKey: "source.\(s.rawValue)") }
    static func turnOn(_ s: Source) { UserDefaults.standard.set(true, forKey: "source.\(s.rawValue)") }

    static var isDone: Bool { UserDefaults.standard.bool(forKey: "setupDone") }
    static func finish() { UserDefaults.standard.set(true, forKey: "setupDone") }

    /// Runs once at launch. Whoever used DayGlass before the setup window existed keeps everything on.
    static func prepare(hasData: Bool) {
        let d = UserDefaults.standard
        guard d.object(forKey: "setupDone") == nil else { return }
        d.set(hasData, forKey: "setupDone")
        if hasData {
            [Source.calendar, .notes, .mail].forEach(turnOn)
        } else if d.object(forKey: "whatsAppEnabled") == nil {
            WhatsApp.enabled = false
        }
    }

    /// Looks up the number of Mail accounts; this also brings up macOS' permission dialog.
    static func mailAccounts() async throws -> Int {
        let out = try await Shell.run("/usr/bin/osascript", ["-e", "tell application \"Mail\" to count accounts"], timeout: 120)
        return Int(out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    static func claudeSignedIn() async -> Bool {
        guard let claude = Shell.findExecutable("claude"),
              let out = try? await Shell.run(claude, ["auth", "status"], timeout: 20) else { return false }
        return out.range(of: #""loggedIn"\s*:\s*true"#, options: .regularExpression) != nil
    }
}

@MainActor
final class SetupWindow {
    static let shared = SetupWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 730),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "DayGlass einrichten"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.center()
            window = w
            // Closing it early counts too: the window must not come back at every login.
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                Setup.finish()
            }
        }
        window?.contentView = NSHostingView(rootView: SetupView(store: .shared) { [weak self] in self?.window?.close() })
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SetupView: View {
    let store: TodoStore
    let close: () -> Void

    enum Step: Equatable { case open, working, done, problem(String) }
    @State private var calendar = Step.open
    @State private var notes = Step.open
    @State private var mail = Step.open
    @State private var claude = Step.open
    @State private var whatsApp = Step.open
    @State private var phone = Step.open
    @State private var launch = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Willkommen bei DayGlass")
                .font(.system(size: 24, weight: .bold, design: .rounded))
            Text("Deine To-dos kommen von selbst. Schalte ein, was du nutzen willst – alles ist freiwillig.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .padding(.top, 4)
                .padding(.bottom, 16)

            Group {
                VStack(spacing: 8) {
                    row("calendar", "Kalender", "Termine von heute stehen jeden Morgen auf der Liste.", calendar) {
                        button("Erlauben", calendar) { allowCalendar() }
                    }
                    row("note.text", "Notiz fürs iPhone",
                        "Eine Notiz namens „\(NoteSync.noteName)“: Jede Zeile wird zum To-do. Über iCloud ist sie auch auf deinem iPhone.", notes) {
                        button("Notiz anlegen", notes) { createNote() }
                    }
                    row("iphone", "Liste aufs iPhone",
                        "Deine Liste erscheint in der Erinnerungen-App als Liste „DayGlass“ (auch als Widget). Abhaken geht in beide Richtungen.", phone) {
                        button("Erlauben", phone) { allowPhone() }
                    }
                    row("sparkles", "Claude Code",
                        "Findet Aufgaben in Mails und Chats. Schlägt auch passende PDFs (Dateinamen) und Links zu deinen To-dos vor.", claude) {
                        VStack(alignment: .trailing, spacing: 6) {
                            Button("Installieren") { NSWorkspace.shared.open(URL(string: "https://claude.com/claude-code")!) }
                                .buttonStyle(.glass)
                            button("Prüfen", claude) { checkClaude() }
                        }
                    }
                    row("envelope", "Apple Mail",
                        "Neue persönliche Mails gehen zum Lesen an dein Claude-Konto. Newsletter bleiben außen vor, gesendet wird nie etwas.", mail) {
                        button("Erlauben", mail) { allowMail() }
                    }
                    row("message", "WhatsApp (optional)",
                        "Offene Fragen und Verabredungen aus Direktchats, ebenfalls über dein Claude-Konto. Nutzt eine inoffizielle Schnittstelle und braucht Go (brew install go).", whatsApp) {
                        VStack(alignment: .trailing, spacing: 6) {
                            Button(copied ? "Kopiert" : "Befehl kopieren") { copyInstall() }
                                .buttonStyle(.glass)
                                .help("Im Terminal einfügen und ausführen, danach koppeln")
                            button("Koppeln", whatsApp) { pairWhatsApp() }
                        }
                    }
                    HStack {
                        Label("Beim Login starten", systemImage: "power")
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Toggle("", isOn: $launch).labelsHidden().toggleStyle(.switch)
                            .onChange(of: launch) { _, on in if store.launchAtLogin != on { store.launchAtLogin = on } }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
                }
            }
            Spacer(minLength: 0)

            HStack {
                Text("Später änderbar unter ⋯ › Einrichtung")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Fertig") {
                    Setup.finish()
                    Task { await store.runImport() }
                    close()
                }
                .buttonStyle(.glassProminent)
                .tint(Palette.accentSolid)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 14)
        }
        .padding(24)
        .padding(.top, 14)
        .frame(width: 560, height: 730)
        .ignoresSafeArea()
        .onAppear(perform: loadState)
    }

    // MARK: Rows

    private func row(_ symbol: String, _ title: String, _ text: String, _ step: Step,
                     @ViewBuilder action: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Palette.accent)
                .frame(width: 24, height: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13.5, weight: .semibold))
                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if case .problem(let message) = step {
                    Text(message)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if step != .done {
                action().fixedSize()
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.green)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private func button(_ title: String, _ step: Step, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if step == .working { ProgressView().controlSize(.small) } else { Text(title) }
        }
        .buttonStyle(.glass)
        .disabled(step == .working)
    }

    // MARK: Steps

    private func loadState() {
        if Setup.isOn(.calendar) { calendar = .done }
        if Setup.isOn(.notes) { notes = .done }
        if Setup.isOn(.mail) { mail = .done }
        if PhoneSync.enabled, PhoneSync.allowed { phone = .done }
        if WhatsApp.enabled, WhatsAppBridge.shared.status == .connected { whatsApp = .done }
        launch = store.launchAtLogin
        Task { if await Setup.claudeSignedIn() { claude = .done } }
    }

    private func allowCalendar() {
        calendar = .working
        Task {
            if await CalendarImporter.requestAccess() {
                Setup.turnOn(.calendar)
                calendar = .done
                await store.runImport()
            } else {
                calendar = .problem("Kein Zugriff. Erlaube ihn unter Systemeinstellungen › Datenschutz & Sicherheit › Kalender.")
            }
        }
    }

    private func allowPhone() {
        phone = .working
        Task {
            phone = await PhoneSync.enable(store) ? .done
                : .problem("Kein Zugriff. Erlaube ihn unter Systemeinstellungen › Datenschutz & Sicherheit › Erinnerungen.")
        }
    }

    private func createNote() {
        notes = .working
        Task {
            do {
                try await NoteSync.createNote()
                Setup.turnOn(.notes)
                notes = .done
                await store.syncNotes()
            } catch {
                notes = .problem(error.localizedDescription)
            }
        }
    }

    private func checkClaude() {
        claude = .working
        Task {
            if Shell.findExecutable("claude") == nil {
                claude = .problem("Noch nicht installiert.")
            } else {
                claude = await Setup.claudeSignedIn() ? .done
                    : .problem("Installiert, aber nicht angemeldet: im Terminal „claude“ starten und /login eingeben.")
            }
        }
    }

    private func allowMail() {
        mail = .working
        Task {
            do {
                guard try await Setup.mailAccounts() > 0 else {
                    mail = .problem("In Apple Mail ist noch kein Konto eingerichtet. Füge es in Mail hinzu und versuch es noch mal.")
                    return
                }
                Setup.turnOn(.mail)
                mail = .done
                _ = await store.syncMail()
            } catch {
                mail = .problem(error.localizedDescription)
            }
        }
    }

    private func copyInstall() {
        guard let script = Bundle.main.url(forResource: "install-whatsapp", withExtension: "sh") else {
            whatsApp = .problem("Führe scripts/install-whatsapp.sh aus dem DayGlass-Ordner aus.")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("zsh \"\(script.path)\"", forType: .string)
        copied = true
    }

    private func pairWhatsApp() {
        guard FileManager.default.isExecutableFile(atPath: WhatsApp.binaryPath) else {
            whatsApp = .problem("Erst „Befehl kopieren“, im Terminal einfügen und ausführen.")
            return
        }
        WhatsApp.enabled = true
        WhatsAppBridge.shared.startPairing()
    }
}
