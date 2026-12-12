import SwiftUI

enum PanelStyle { case menu, desktop }

enum Palette {
    static let accent = LinearGradient(
        colors: [Color(red: 0.42, green: 0.80, blue: 0.98), Color(red: 0.55, green: 0.45, blue: 0.98)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
    static let accentSolid = Color(red: 0.50, green: 0.62, blue: 0.99)
}

struct TodoPanelView: View {
    @Bindable var store: TodoStore
    var style: PanelStyle
    @AppStorage("panelMode") private var mode = PanelMode.day

    var body: some View {
        VStack(spacing: 14) {
            header
            ModePicker(mode: $mode)
            switch mode {
            case .day: list
            case .week: WeekView(store: store)
            case .month: MonthView(store: store)
            }
            AddTaskField(store: store)
            footer
        }
        .padding(18)
        .animation(.spring(duration: 0.35, bounce: 0.2), value: store.items)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(store.today.formatted(.dateTime.weekday(.wide)))
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                Text(store.today.formatted(.dateTime.day().month(.wide)))
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            ProgressRing(done: store.doneCount, total: store.doneCount + store.openCount)
        }
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
        .gesture(WindowDragGesture(), isEnabled: style == .desktop)   // the desktop widget is moved by its header
    }

    // MARK: List

    @State private var dragging: UUID?

    private var list: some View {
        ScrollView {
            let shown = store.todayItems
            let firstDone = shown.first(where: \.done)?.id
            if shown.isEmpty {
                emptyState
            } else {
                // Not a LazyVStack: with rows of different heights it could get stuck placing
                // them over and over (100 % CPU, app frozen). The list is short enough.
                VStack(spacing: 4) {
                    ForEach(shown) { item in
                        if item.id == firstDone {
                            Text("ERLEDIGT")
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .tracking(0.8)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, 6)
                                .padding(.top, 10)
                        }
                        TodoRow(item: item, store: store)
                            .opacity(dragging == item.id ? 0.35 : 1)
                            .onDrag {
                                dragging = item.id
                                return NSItemProvider(object: item.id.uuidString as NSString)
                            }
                            .onDrop(of: [.text] + Attachment.dropTypes, delegate: ReorderDropDelegate(
                                target: item.id, dragging: $dragging, store: store))
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .scrollIndicators(.never)
        .frame(maxHeight: .infinity)
        // Dropping outside a row still ends the drag cleanly.
        .onDrop(of: [.text], isTargeted: nil) { _ in dragging = nil; return true }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Palette.accent)
            Text("Nichts geplant")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
            Text("Schreib unten etwas rein oder hol dir\nTermine und Mails mit ↻.")
                .font(.system(size: 12))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            statusText
            Spacer(minLength: 6)

            PointsButton(store: store)

            Button { Task { await store.runImport() } } label: {
                // Built-in symbol effect: spins only while importing and isn't restarted by
                // other list updates (the old repeatForever rotation twitched on every refresh).
                Image(systemName: "arrow.clockwise")
                    .symbolEffect(.rotate, options: .repeat(.continuous), isActive: store.isImporting)
            }
            .help("Kalender und Mails jetzt einlesen")
            .disabled(store.isImporting)

            Button { store.showDesktopWidget.toggle() } label: {
                Image(systemName: store.showDesktopWidget ? "pin.fill" : "pin")
            }
            .help(store.showDesktopWidget ? "Vom Schreibtisch entfernen" : "Auf dem Schreibtisch anzeigen")

            Menu {
                Button("Einrichtung …") { SetupWindow.shared.show() }
                Toggle("Auf dem iPhone zeigen (Erinnerungen)", isOn: Binding(
                    get: { PhoneSync.enabled && PhoneSync.allowed },
                    set: { on in
                        if on {
                            Task {
                                let ok = await PhoneSync.enable(store)
                                store.showInfo(!ok ? "Kein Zugriff auf Erinnerungen (Systemeinstellungen › Datenschutz)"
                                               : PhoneSync.onlyOnMac ? PhoneSync.iCloudHint
                                               : "Liste „DayGlass“ in Erinnerungen angelegt", failed: !ok || PhoneSync.onlyOnMac)
                            }
                        } else {
                            PhoneSync.enabled = false
                        }
                    }
                ))
                Toggle("Beim Login starten", isOn: Binding(
                    get: { store.launchAtLogin }, set: { store.launchAtLogin = $0 }
                ))
                Menu("Kalender") {
                    let names = CalendarImporter.calendarNames()
                    if names.isEmpty { Text("Kein Kalenderzugriff") }
                    ForEach(names, id: \.self) { name in
                        Toggle(name, isOn: Binding(
                            get: { !store.excludedCalendars.contains(name) },
                            set: { store.setCalendar(name, excluded: !$0) }
                        ))
                    }
                }
                Menu("WhatsApp") {
                    Text(whatsAppStatus)
                    Toggle("Nachrichten einlesen", isOn: Binding(
                        get: { WhatsApp.enabled },
                        set: { WhatsApp.enabled = $0; WhatsAppBridge.shared.ensureRunning() }
                    ))
                    Button("Mit dem Handy koppeln (QR-Code) …") { WhatsAppBridge.shared.startPairing() }
                }
                Menu("Claude-Projekt") {
                    Text(ClaudeHandoff.projectPath == nil ? "Kein Projekt – ✨ öffnet neuen Chat" : "✨ öffnet dein Projekt")
                    Button("Projekt-Link aus Zwischenablage übernehmen") {
                        let text = NSPasteboard.general.string(forType: .string) ?? ""
                        if ClaudeHandoff.setProject(fromLink: text) {
                            store.showInfo("Claude-Projekt gespeichert")
                        } else {
                            store.showInfo("Kein Projekt-Link in der Zwischenablage", failed: true)
                        }
                    }
                    if ClaudeHandoff.projectPath != nil {
                        Button("Projekt entfernen") { ClaudeHandoff.projectPath = nil; store.showInfo("Claude-Projekt entfernt") }
                    }
                }
                if !store.deletedSeries.isEmpty || !store.hiddenEvents.isEmpty {
                    Menu("Gelöschte Wiederholungen zurückholen") {
                        ForEach(store.deletedSeries.reversed()) { s in
                            Button("\(s.title) (\(s.rule.label))") { store.restoreSeries(s.id) }
                        }
                        ForEach(store.hiddenEvents.sorted { $0.value < $1.value }, id: \.key) { key, title in
                            Button("\(title) (Kalender)") { store.restoreEvent(key) }
                        }
                    }
                }
                Button("Erledigte entfernen") { store.clearDone() }
                Divider()
                Button("DayGlass beenden") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .buttonStyle(.plain)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }

    private var whatsAppStatus: String {
        guard WhatsApp.enabled else { return "Aus" }
        switch WhatsAppBridge.shared.status {
        case .connected: return "Verbunden – nur Direktnachrichten ab \(WhatsApp.startDate.formatted(.dateTime.day().month(.abbreviated)))"
        case .starting: return "Verbindet …"
        case .needsPairing: return "Abgemeldet – bitte neu koppeln"
        case .missing: return "Bridge nicht gefunden"
        case .off: return "Aus"
        }
    }

    @ViewBuilder private var statusText: some View {
        if let message = store.importMessage {
            Text(message)
                .foregroundStyle(store.importFailed ? Color.orange : Color.secondary)
                .lineLimit(2)
                .help(message)
        } else if let last = store.lastImport {
            Text("Aktualisiert \(last.formatted(.dateTime.hour().minute()))")
        } else {
            Text("Import jeden Morgen ab \(store.importHour):00")
        }
    }
}

// MARK: - Row

private struct TodoRow: View {
    let item: TodoItem
    let store: TodoStore
    @State private var hovering = false
    @State private var showReschedule = false
    @State private var showDetails = false
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 11) {
            CheckButton(done: item.done) { store.toggle(item.id) }

            VStack(alignment: .leading, spacing: 2) {
                if editing {
                    TextField("", text: $draft)
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .onSubmit(commit)
                        .onExitCommand { editing = false }
                } else {
                    Text(item.title)
                        .strikethrough(item.done, color: .secondary)
                        .foregroundStyle(item.done ? .secondary : .primary)
                        .lineLimit(2)
                        // Takes the height it needs, so a long title wraps instead of widening the row
                        // (which pushed the hover buttons out of the window).
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("\(Image(systemName: item.source.symbol))  \(subtitleLine)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .font(.system(size: 13.5, weight: .medium))
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .layoutPriority(-1)

            if !item.done && (hovering || item.isPinned) && !editing {
                Button { withAnimation(.snappy) { store.togglePin(item.id) } } label: {
                    Image(systemName: item.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 11, weight: .semibold))
                        .rotationEffect(.degrees(45))
                        .foregroundStyle(item.isPinned ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.secondary))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help(item.isPinned ? "Lösen" : "Oben anpinnen")
                .transition(.opacity)
            }

            if !item.done {
                Button { store.showInfo(ClaudeHandoff.open(item, today: store.today)) } label: {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                        .opacity(hovering ? 1 : 0.55)
                }
                .buttonStyle(.plain)
                .help("Mit Claude erledigen")
            }

            if item.source == .mail, item.resolvedMailID != nil {
                // Envelope: Claude writes the reply and opens it in Mail with the text in it.
                Button { store.writeDraft(for: item.id) } label: {
                    Image(systemName: "envelope.open")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Palette.accent)
                }
                .buttonStyle(.plain)
                .disabled(store.drafting.contains(item.id))
                .help("Antwort-Entwurf von Claude schreiben lassen")
            } else if let url = item.openURL {
                Button { NSWorkspace.shared.open(url) } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Palette.accent)
                }
                .buttonStyle(.plain)
                .help(url.absoluteString)
            }

            if let first = item.allAttachments.first {
                Button { Attachment.open(first) } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                }
                .buttonStyle(.plain)
                .help("\(Attachment.label(first)) öffnen")
            }

            if store.drafting.contains(item.id) {
                ProgressView().controlSize(.small)
            } else if let time = timeLabel {
                Text(time)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isOverdue ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
            }

            if hovering && !editing && !item.done {
                Button { showReschedule = true } label: {
                    Image(systemName: "arrow.turn.up.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("Auf einen anderen Tag verschieben")
                .transition(.opacity)
            }

            if hovering && !editing {
                DeleteButton(comesBack: store.comesBack(item),
                             onDelete: { store.delete(item.id) },
                             onDeleteForever: { withAnimation(.snappy) { store.deleteForever(item.id) } })
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        // Anchored to the row, so it stays open when the hover buttons disappear.
        .popover(isPresented: $showReschedule, arrowEdge: .trailing) {
            ReschedulePicker(item: item, store: store) { showReschedule = false }
        }
        .background(rowBackground)
        // Second popover lives on a background view: two popovers on one view don't both work.
        .background {
            Color.clear.popover(isPresented: $showDetails, arrowEdge: .trailing) {
                TaskDetail(item: item, store: store) { showDetails = false }
            }
        }
        .opacity(item.done ? 0.6 : 1)
        .contentShape(Rectangle())
        #if !DEMO
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        #else
        .onHover { h in if DemoStage.shared.scripted == nil { hovering = h } }
        .onChange(of: DemoScene.shared.hovered) { _, title in
            withAnimation(.easeOut(duration: 0.12)) { hovering = title.map(item.title.hasPrefix) ?? false }
        }
        #endif
        .onTapGesture(count: 2) { startEditing() }
        .onTapGesture {
            guard !editing else { return }
            // Clicking the row shows its details; attached files, mail, WhatsApp and links open from there.
            showDetails = true
        }
        .contextMenu {
            Button("Details") { showDetails = true }
            ForEach(item.allAttachments, id: \.self) { value in
                Button("\(Attachment.label(value)) öffnen") { Attachment.open(value) }
            }
            Button("Datei anhängen …") { Attachment.chooseFiles { store.attach(item.id, $0) } }
            if !item.done {
                Button("Mit Claude erledigen ✨") { store.showInfo(ClaudeHandoff.open(item, today: store.today)) }
                Divider()
            }
            if item.source == .mail, item.resolvedMailID != nil {
                Button(item.draftedAt == nil ? "Antwort-Entwurf schreiben" : "Neuen Antwort-Entwurf schreiben") {
                    store.writeDraft(for: item.id)
                }
            }
            if let url = item.openURL {
                Button(item.source == .mail ? "Original-Mail öffnen" : "Link öffnen") { NSWorkspace.shared.open(url) }
            }
            Button("Bearbeiten") { startEditing() }
            Divider()
            Menu("Wiederholen") {
                let current = store.repeatRule(of: item)?.rule
                ForEach(RepeatRule.allCases, id: \.self) { rule in
                    Button { store.setRepeat(item.id, rule) } label: {
                        if current == rule { Label(rule.label, systemImage: "checkmark") } else { Text(rule.label) }
                    }
                }
                if current != nil {
                    Divider()
                    Button("Nicht mehr wiederholen") { store.setRepeat(item.id, nil) }
                }
            }
            Menu("Farbe") {
                ForEach(TaskColor.allCases, id: \.self) { c in
                    Button { store.setColor(item.id, c) } label: {
                        Label { Text(c.name) } icon: { Image(nsImage: colorDot(c)) }
                    }
                }
                if item.color != nil {
                    Divider()
                    Button("Keine Farbe") { store.setColor(item.id, nil) }
                }
            }
            Divider()
            Button(item.isPinned ? "Lösen" : "Oben anpinnen") { store.togglePin(item.id) }
            Button("Ganz nach oben") { store.move(item.id, by: .top) }
            Button("Nach oben") { store.move(item.id, by: .up) }
            Button("Nach unten") { store.move(item.id, by: .down) }
            Divider()
            if !item.done {
                Menu("Verschieben auf") {
                    ForEach(1...6, id: \.self) { offset in
                        let day = Calendar.current.date(byAdding: .day, value: offset, to: store.today)!
                        Button(offset == 1 ? "Morgen" : offset == 2 ? "Übermorgen"
                               : day.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))) {
                            store.reschedule(item.id, to: day)
                        }
                    }
                    Button("Nächste Woche") {
                        store.reschedule(item.id, to: Calendar.current.date(byAdding: .day, value: 7, to: store.today)!)
                    }
                    Divider()
                    Button("Datum wählen …") { showReschedule = true }
                }
            }
            Divider()
            if store.comesBack(item) {
                Button("Nur dieses Mal löschen") { store.delete(item.id) }
                Button("Für immer löschen", role: .destructive) { store.deleteForever(item.id) }
            } else {
                Button("Löschen", role: .destructive) { store.delete(item.id) }
            }
        }
    }

    /// Neutral glass row, or a soft tint plus a colour bar on the left when the user picked a colour.
    private var rowBackground: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ZStack(alignment: .leading) {
            if let c = item.color {
                let color = Color(red: c.rgb.0, green: c.rgb.1, blue: c.rgb.2)
                shape.fill(color.opacity(hovering ? 0.32 : 0.22))
                Capsule()
                    .fill(color)
                    .frame(width: 4)
                    .padding(.vertical, 8)
                    .padding(.leading, 3)
            } else {
                shape.fill(Color.primary.opacity(hovering ? 0.09 : 0.045))
            }
        }
        .clipShape(shape)
    }

    private func startEditing() {
        draft = item.title
        editing = true
        DispatchQueue.main.async { focused = true }
    }

    private func commit() {
        store.rename(item.id, to: draft)
        editing = false
    }

    /// Start time / deadline on the right: "09:30", "Mo 14:00", "14. Dez." or "ganztägig".
    private var timeLabel: String? {
        if item.isAllDay { return "ganztägig" }
        guard let t = item.time else { return nil }
        let cal = Calendar.current
        let hasTime = cal.component(.hour, from: t) != 0 || cal.component(.minute, from: t) != 0
        if cal.isDate(t, inSameDayAs: store.today) {
            return hasTime ? t.formatted(.dateTime.hour().minute()) : "heute"
        }
        return hasTime
            ? t.formatted(.dateTime.weekday(.abbreviated).hour().minute())
            : t.formatted(.dateTime.day().month(.abbreviated))
    }

    private var isOverdue: Bool {
        guard !item.done, item.source != .calendar else { return false }
        if let due = item.time {
            let cal = Calendar.current
            let hasTime = cal.component(.hour, from: due) != 0 || cal.component(.minute, from: due) != 0
            return hasTime ? due < Date() : due < store.today
        }
        return store.effectiveDay(item) < store.today
    }

    private var subtitleLine: String {
        if store.drafting.contains(item.id) { return "Claude schreibt Entwurf …" }
        var base = subtitle ?? (item.allAttachments.first.map(Attachment.label) ?? item.source.label)
        if let s = store.repeatRule(of: item) {
            let streak = store.countsForStreak(s) ? store.currentStreak(s) : 0
            let hint = s.rule.hint(start: s.start) + (streak >= 2 ? " · 🔥 \(streak)" : "")
            base = subtitle.map { "↻ \(hint) · \($0)" } ?? "↻ \(hint)"
        }
        return item.draftedAt != nil && !item.done ? "Entwurf in Mail · \(base)" : base
    }

    private var subtitle: String? {
        var parts: [String] = []
        if item.time != nil, let end = item.endTime {
            parts.append("bis \(end.formatted(.dateTime.hour().minute()))")
        }
        if store.effectiveDay(item) < store.today && !item.done {
            parts.append("von \(store.effectiveDay(item).formatted(.dateTime.weekday(.wide)))")
        }
        if let full = item.plainNote, let note = full.split(separator: "\n").first.map(String.init), !note.isEmpty {
            // A link in the note is shown as its domain; the button next to the time opens it.
            if let url = item.webLink, let host = url.host() {
                let rest = note.replacingOccurrences(of: url.absoluteString, with: "").trimmingCharacters(in: .whitespaces)
                parts.append(rest.isEmpty ? host.replacingOccurrences(of: "www.", with: "") : rest)
            } else {
                parts.append(note)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: - Delete

/// ✕ in a row. A click removes this copy; on repeating tasks, holding it fills a red ring and
/// then deletes the task for good. Letting go early just counts as a click.
private struct DeleteButton: View {
    let comesBack: Bool
    let onDelete: () -> Void
    let onDeleteForever: () -> Void
    @State private var pressing = false
    @State private var fired = false
    @State private var timer: Task<Void, Never>?

    private static let holdTime = 0.9

    var body: some View {
        Button {
            // Not after a completed hold.
            if !fired { onDelete() }
        } label: {
            Image(systemName: pressing && comesBack ? "trash" : "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(pressing && comesBack ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .frame(width: 20, height: 20)
                .overlay {
                    if comesBack {
                        Circle()
                            .trim(from: 0, to: pressing ? 1 : 0)
                            .stroke(.red, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(pressing ? .linear(duration: Self.holdTime) : nil, value: pressing)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(PressReporting { pressed in
            pressing = pressed
            timer?.cancel()
            guard pressed else { return }
            fired = false
            guard comesBack else { return }
            timer = Task { @MainActor in
                try? await Task.sleep(for: .seconds(Self.holdTime))
                guard !Task.isCancelled else { return }
                fired = true
                onDeleteForever()
            }
        })
        .onDisappear { timer?.cancel() }
        .help(comesBack ? "Klick: nur dieses Mal löschen\nGedrückt halten: für immer löschen" : "Löschen")
    }

    private struct PressReporting: ButtonStyle {
        let onChange: (Bool) -> Void
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.onChange(of: configuration.isPressed) { _, pressed in onChange(pressed) }
        }
    }
}

// MARK: - Details

/// Shown when a task is clicked: title, when and where it comes from, the full note with
/// clickable links, and the actions (open mail / WhatsApp / link, Claude, reply draft).
struct TaskDetail: View {
    let item: TodoItem
    let store: TodoStore
    let close: () -> Void
    @State private var editingNote = false
    @State private var noteDraft = ""
    @State private var editingTitle = false
    @State private var titleDraft = ""
    @FocusState private var titleFocused: Bool
    @State private var showSchedule = false
    @State private var schedule = Schedule()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let c = item.color {
                    Circle().fill(Color(red: c.rgb.0, green: c.rgb.1, blue: c.rgb.2)).frame(width: 9, height: 9)
                }
                if editingTitle {
                    TextField("Titel", text: $titleDraft, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15, weight: .semibold))
                        .focused($titleFocused)
                        .onSubmit(commitTitle)
                        .onExitCommand { editingTitle = false }
                        .onChange(of: titleFocused) { _, focused in if !focused { commitTitle() } }
                } else {
                    Text(item.title)
                        .font(.system(size: 15, weight: .semibold))
                        .strikethrough(item.done, color: .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            titleDraft = item.title
                            editingTitle = true
                            DispatchQueue.main.async { titleFocused = true }
                        }
                        .help("Klicken, um den Titel zu ändern")
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                ForEach(meta, id: \.0) { text, symbol in
                    Label(text, systemImage: symbol)
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
            .onTapGesture(perform: editSchedule)
            .help("Klicken, um Tag, Uhrzeit und Wiederholung zu ändern")

            Divider()

            if editingNote {
                TextEditor(text: $noteDraft)
                    .font(.system(size: 12.5))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(height: 180)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
                HStack {
                    Spacer()
                    Button("Abbrechen") { editingNote = false }
                        .buttonStyle(.glass)
                    Button("Sichern") {
                        store.setNote(item.id, to: noteDraft)
                        editingNote = false
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Palette.accentSolid)
                }
            } else if let note = item.note, !note.isEmpty {
                Text(Self.attributed(note))
                    .font(.system(size: 12.5))
                    .lineSpacing(2.5)
                    .tint(Palette.accentSolid)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("Keine Notiz")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.tertiary)
            }

            if !item.allAttachments.isEmpty {
                VStack(spacing: 5) {
                    ForEach(item.allAttachments, id: \.self) { value in
                        AttachmentRow(value: value,
                                      onOpen: { Attachment.open(value); close() },
                                      onRemove: { store.detach(item.id, value) })
                    }
                }
            }

            if !editingNote {
                HStack(spacing: 8) {
                    if let url = item.openURL {
                        Button { NSWorkspace.shared.open(url); close() } label: {
                            Label(openLabel, systemImage: "arrow.up.right")
                        }
                        .buttonStyle(.glassProminent)
                        .tint(Palette.accentSolid)
                    }
                    if !item.done {
                        Button { store.showInfo(ClaudeHandoff.open(item, today: store.today)); close() } label: {
                            Label("Claude", systemImage: "sparkles")
                        }
                        .buttonStyle(.glass)
                    }
                    if item.source == .mail, item.resolvedMailID != nil {
                        Button { store.writeDraft(for: item.id); close() } label: {
                            Label("Entwurf", systemImage: "envelope.open")
                        }
                        .buttonStyle(.glass)
                    }
                    Spacer()
                    Button(action: editSchedule) {
                        Image(systemName: "calendar.badge.clock")
                            .symbolRenderingMode(.monochrome)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Tag, Uhrzeit und Wiederholung ändern")
                    .popover(isPresented: $showSchedule, arrowEdge: .bottom) {
                        SchedulePicker(schedule: $schedule, confirmTitle: "Sichern") {
                            store.setSchedule(item.id, schedule)
                            showSchedule = false
                        }
                    }
                    AttachButton(onAdd: { store.attach(item.id, $0) })
                    Button {
                        noteDraft = item.note ?? ""
                        editingNote = true
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Notiz bearbeiten")
                }
                if store.comesBack(item) {
                    Divider()
                    HStack(spacing: 8) {
                        Button { close(); store.delete(item.id) } label: {
                            Label("Nur dieses Mal", systemImage: "xmark")
                        }
                        .buttonStyle(.glass)
                        Spacer()
                        Button(role: .destructive) { close(); store.deleteForever(item.id) } label: {
                            Label("Für immer löschen", systemImage: "trash")
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 340)
        .onDrop(of: Attachment.dropTypes, isTargeted: nil) { providers in
            Attachment.load(providers) { store.attach(item.id, [$0]) }
            return true
        }
        .onDisappear(perform: commitTitle)   // closing the popover keeps the new title
    }

    private func editSchedule() {
        schedule = store.schedule(of: item)
        showSchedule = true
    }

    /// Saves the edited title; an empty one leaves the old title in place.
    private func commitTitle() {
        guard editingTitle else { return }
        editingTitle = false
        let title = titleDraft.replacingOccurrences(of: "\n", with: " ")
        if title != item.title { store.rename(item.id, to: title) }
    }

    private var openLabel: String {
        switch item.source {
        case .mail: "Mail öffnen"
        case .whatsapp: "In WhatsApp öffnen"
        default: "Link öffnen"
        }
    }

    /// (text, SF Symbol) lines: when, where from, repetition, done.
    private var meta: [(String, String)] {
        var lines: [(String, String)] = []
        let de = Locale(identifier: "de_DE")
        let day = store.effectiveDay(item)
        let dayText = Calendar.current.isDate(day, inSameDayAs: store.today)
            ? "Heute" : day.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(de))
        if item.isAllDay {
            lines.append(("\(dayText), ganztägig", "clock"))
        } else if let t = item.time {
            var when = "\(dayText), \(t.formatted(.dateTime.hour().minute().locale(de)))"
            if let end = item.endTime { when += "–\(end.formatted(.dateTime.hour().minute().locale(de)))" }
            lines.append((when, "clock"))
        } else {
            lines.append((dayText, "calendar"))
        }
        var origin = item.source.label
        if let cal = item.calendarName { origin += " · \(cal)" }
        lines.append((origin, item.source.symbol))
        if let s = store.repeatRule(of: item) {
            lines.append((s.rule.hint(start: s.start).capitalizedFirst, "repeat"))
        }
        if item.done, let at = item.doneAt {
            lines.append(("Erledigt um \(at.formatted(.dateTime.hour().minute().locale(de)))", "checkmark.circle"))
        }
        return lines
    }

    /// Markdown links ("[text](url)") become clickable; line breaks stay.
    static func attributed(_ note: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: note, options: options)) ?? AttributedString(note)
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Coloured circle for the colour menu (menus would otherwise draw symbols in one colour).
private func colorDot(_ c: TaskColor) -> NSImage {
    let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
        NSColor(red: c.rgb.0, green: c.rgb.1, blue: c.rgb.2, alpha: 1).setFill()
        NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
        return true
    }
    image.isTemplate = false
    return image
}

// MARK: - Reschedule

private struct ReschedulePicker: View {
    let item: TodoItem
    let store: TodoStore
    let close: () -> Void
    @State private var date: Date

    init(item: TodoItem, store: TodoStore, close: @escaping () -> Void) {
        self.item = item
        self.store = store
        self.close = close
        _date = State(initialValue: Calendar.current.date(byAdding: .day, value: 1, to: store.today)!)
    }

    var body: some View {
        let cal = Calendar.current
        VStack(alignment: .leading, spacing: 14) {
            Text("Verschieben auf")
                .font(.system(size: 15, weight: .bold, design: .rounded))
            HStack(spacing: 6) {
                ForEach([(1, "Morgen"), (2, "Übermorgen"), (7, "+1 Woche")], id: \.0) { days, title in
                    let day = cal.date(byAdding: .day, value: days, to: store.today)!
                    Chip(title: title, selected: cal.isDate(date, inSameDayAs: day)) {
                        store.reschedule(item.id, to: day)
                        close()
                    }
                }
            }
            MonthCalendar(selection: $date, minimum: store.today)
            HStack {
                if item.source == .calendar {
                    Text("Nur in DayGlass, nicht im Kalender")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Verschieben") { store.reschedule(item.id, to: date); close() }
                    .buttonStyle(.glassProminent)
                    .tint(Palette.accentSolid)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 300)
    }
}

// MARK: - Drag & drop

/// Reorders live while a dragged row hovers over another one.
private struct ReorderDropDelegate: DropDelegate {
    let target: UUID
    @Binding var dragging: UUID?
    let store: TodoStore

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target, !info.hasItemsConforming(to: Attachment.dropTypes) else { return }
        withAnimation(.spring(duration: 0.25)) { store.move(dragging, onto: target) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: info.hasItemsConforming(to: Attachment.dropTypes) ? .copy : .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        // A file or link from Finder / the browser is attached to the task it lands on.
        if info.hasItemsConforming(to: Attachment.dropTypes) {
            dragging = nil
            Attachment.load(info.itemProviders(for: Attachment.dropTypes)) { store.attach(target, [$0]) }
            return true
        }
        dragging = nil
        return true
    }
}

// MARK: - Pieces

private struct CheckButton: View {
    let done: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .strokeBorder(done ? Color.clear : Color.secondary.opacity(0.55), lineWidth: 1.5)
                Circle()
                    .fill(Palette.accent)
                    .scaleEffect(done ? 1 : 0.2)
                    .opacity(done ? 1 : 0)
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundStyle(.white)
                    .scaleEffect(done ? 1 : 0.4)
                    .opacity(done ? 1 : 0)
            }
            .frame(width: 20, height: 20)
            .animation(.spring(duration: 0.3, bounce: 0.45), value: done)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

private struct ProgressRing: View {
    let done: Int
    let total: Int

    private var progress: Double { total == 0 ? 0 : Double(done) / Double(total) }

    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.18), lineWidth: 5)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Palette.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.spring(duration: 0.6), value: progress)
            VStack(spacing: -2) {
                Text("\(done)")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                Text("von \(total)")
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .monospacedDigit()
        }
        .frame(width: 50, height: 50)
    }
}

struct AddTaskField: View {
    let store: TodoStore
    @State private var text = ""
    @FocusState private var focused: Bool

    // Optional day, from–to time and repeat for the new task.
    @State private var scheduled = false
    @State private var schedule = Schedule()
    @State private var showPicker = false
    @State private var attachments: [String] = []

    var body: some View {
        VStack(spacing: 6) {
            ForEach(attachments, id: \.self) { value in
                AttachmentRow(value: value, onOpen: { Attachment.open(value) },
                              onRemove: { attachments.removeAll { $0 == value } })
            }
            field
        }
        .onDrop(of: Attachment.dropTypes, isTargeted: nil) { providers in
            Attachment.load(providers) { addAttachments([$0]) }
            return true
        }
    }

    private func addAttachments(_ values: [String]) {
        attachments += values.filter { !attachments.contains($0) }
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Palette.accent)
            TextField("Neue Aufgabe …", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5, weight: .medium))
                .focused($focused)
                .onSubmit(submit)

            if scheduled {
                Button { showPicker = true } label: {
                    Text(schedule.label)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Palette.accentSolid.opacity(0.25)))
                }
                .buttonStyle(.plain)
            }

            AttachButton(onAdd: addAttachments, tinted: !attachments.isEmpty)

            Button { showPicker.toggle() } label: {
                Image(systemName: scheduled ? "calendar.badge.checkmark" : "calendar.badge.clock")
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(scheduled ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Color.primary.opacity(0.55)))
            }
            .buttonStyle(.plain)
            .help("Datum, Uhrzeit und Wiederholung festlegen")
            .popover(isPresented: $showPicker, arrowEdge: .bottom) {
                SchedulePicker(
                    schedule: $schedule,
                    onConfirm: { scheduled = true; showPicker = false; focused = true },
                    onRemove: scheduled ? { scheduled = false; schedule = Schedule(); showPicker = false } : nil
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func submit() {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if scheduled, let rule = schedule.rule {
            store.addRecurring(text, rule: rule, start: schedule.date, time: schedule.startDate, until: schedule.endDate, attachments: attachments, streak: schedule.streak)
        } else if scheduled {
            store.add(text, on: schedule.date, at: schedule.startDate, until: schedule.endDate, attachments: attachments)
        } else {
            store.add(text, attachments: attachments)
        }
        text = ""
        attachments = []
        scheduled = false
        schedule = Schedule()
        focused = true
    }
}
