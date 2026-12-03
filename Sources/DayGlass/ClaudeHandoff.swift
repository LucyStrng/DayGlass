import AppKit
import Foundation

/// Opens a new chat in the Claude desktop app with a ready-made brief for one task, so Claude
/// starts working on it (research with links, a message to copy, or one quick yes/no question).
/// Claude shows the brief in the input box; the user sends it with Enter.
enum ClaudeHandoff {
    /// Path of the Claude project to open, e.g. "/project/<uuid>" (chat project) or
    /// "/code/project/chan_…" (Claude Code project), taken from the project's claude.ai link.
    static var projectPath: String? {
        get { UserDefaults.standard.string(forKey: "claudeProjectPath") }
        set { UserDefaults.standard.set(newValue, forKey: "claudeProjectPath") }
    }

    /// Takes the project from a pasted link like https://claude.ai/code/project/chan_… .
    @discardableResult
    static func setProject(fromLink text: String) -> Bool {
        guard let r = text.range(of: #"(/code)?/project/[A-Za-z0-9_-]+"#, options: .regularExpression) else { return false }
        projectPath = String(text[r])
        return true
    }

    /// Opens Claude with the brief and returns a short status text for the list.
    @discardableResult
    static func open(_ item: TodoItem, today: Date) -> String {
        let text = prompt(for: item, today: today)

        // Always on the clipboard too: a project link may not take the prefilled text.
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)

        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let q = text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""

        let appInstalled = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "claude://")!) != nil
        guard appInstalled else {
            if let url = URL(string: "https://claude.ai/new?q=\(q)") { NSWorkspace.shared.open(url) }
            return "Auftrag in Claude – mit Enter abschicken"
        }

        // A project link opens the project but ignores a prompt. So for a Claude Code project:
        // show the project first, then start a new Code session with the brief prefilled
        // (documented claude://code/new?q=…), which the app opens next to it.
        if let projectPath, projectPath.hasPrefix("/code/") {
            open("claude://claude.ai\(projectPath)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                open("claude://code/new?q=\(q)")
            }
            return "Neue Claude-Sitzung mit Auftrag – mit Enter starten"
        }
        if let projectPath {
            open("claude://claude.ai\(projectPath)?q=\(q)")
            return "Projekt geöffnet – Auftrag ist in der Zwischenablage (⌘V, Enter)"
        }
        open("claude://claude.ai/new?q=\(q)")
        return "Auftrag in Claude – mit Enter abschicken"
    }

    private static func open(_ link: String) {
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }

    static func prompt(for item: TodoItem, today: Date) -> String {
        let de = Locale(identifier: "de_DE")
        var details: [String] = []
        if let note = item.note, !note.isEmpty { details.append("Details: \(note)") }
        if item.isAllDay {
            details.append("Wann: \(item.day.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(de))), ganztägig")
        } else if let time = item.time {
            details.append("Wann: \(time.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute().locale(de)))")
        }
        switch item.source {
        case .calendar: details.append("Das ist ein Termin aus meinem Kalender (z. B. vorbereiten, Anfahrt, Unterlagen).")
        case .mail: details.append("Die Aufgabe stammt aus einer E-Mail an mich.")
        case .whatsapp: details.append("Die Aufgabe stammt aus einer WhatsApp-Nachricht an mich – wenn ich antworten soll, formuliere die Antwort fertig zum Kopieren.")
        case .note, .manual: break
        }

        return """
        Hilf mir, diese Aufgabe von meiner To-do-Liste direkt zu erledigen:

        „\(item.title)“
        \(details.joined(separator: "\n"))
        Heute ist \(today.formatted(.dateTime.weekday(.wide).day().month(.wide).year().locale(de))).

        So gehst du vor:
        - Finde selbst heraus, worum es geht und was der nächste konkrete Schritt ist, und fang sofort damit an.
        - Muss etwas gefunden, gebucht oder gekauft werden: Suche im Web und gib mir 2–3 passende Optionen mit direkten Links, am besten Buchungs- oder Bestelllinks, plus je einem Satz, warum.
        - Muss ich jemandem schreiben (Slack, Mail, WhatsApp …): Formuliere die Nachricht fertig zum Kopieren in einem eigenen Block.
        - Ist es ein größeres Vorhaben oder Ziel (z. B. etwas aufbauen, wachsen lassen, lernen): Gib mir einen konkreten Plan – die 3 wichtigsten Hebel, einen Schedule für die nächsten 4 Wochen (was pro Woche) und was ich heute in 30 Minuten als ersten Schritt tun kann. Konkret und umsetzbar, keine allgemeinen Ratschläge.
        - Fehlt dir eine wichtige Info (z. B. Ort, Datum, Budget, Empfänger), stell mir genau EINE kurze Frage mit deiner besten Vermutung, die ich mit „Ja“ beantworten kann – z. B. „Suche ich in München?“. Sonst keine Rückfragen.
        - Antworte auf Deutsch, kurz und auf den Punkt.
        """
    }
}
