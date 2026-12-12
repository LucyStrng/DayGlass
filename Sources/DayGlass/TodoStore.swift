import AppKit
import Foundation
import Observation
import ServiceManagement

@MainActor
@Observable
final class TodoStore {
    static let shared = TodoStore()

    private(set) var items: [TodoItem] = []
    private(set) var lastImport: Date?
    private(set) var isImporting = false
    private(set) var importMessage: String?
    private(set) var importFailed = false
    /// Bumped by the timer so views re-evaluate "today" after midnight.
    private(set) var today = Date().startOfDay

    /// Ids of every calendar event / mail task ever imported, so deleted ones don't come back.
    private var knownExternalIDs: Set<String> = []

    var showDesktopWidget: Bool {
        didSet {
            UserDefaults.standard.set(showDesktopWidget, forKey: "showDesktopWidget")
            onDesktopWidgetChange?(showDesktopWidget)
        }
    }
    @ObservationIgnored var onDesktopWidgetChange: ((Bool) -> Void)?

    /// Calendars whose appointments never go on the list (matched by calendar name).
    private(set) var excludedCalendars: Set<String>

    func setCalendar(_ name: String, excluded: Bool) {
        if excluded {
            excludedCalendars.insert(name)
            let removed = items.filter { $0.source == .calendar && $0.calendarName == name }
            items.removeAll { item in removed.contains { $0.id == item.id } }
            // Forget them, so turning the calendar back on brings them back.
            knownExternalIDs.subtract(removed.compactMap(\.externalID))
            save()
        } else {
            excludedCalendars.remove(name)
            Task { await runImport() }
        }
        UserDefaults.standard.set(Array(excludedCalendars), forKey: "excludedCalendars")
    }

    /// The morning import runs once per day, at or after this hour.
    let importHour = 6

    private let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DayGlass", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("todos.json")
    }()

    private init() {
        showDesktopWidget = UserDefaults.standard.object(forKey: "showDesktopWidget") as? Bool ?? true
        excludedCalendars = Set(
            UserDefaults.standard.stringArray(forKey: "excludedCalendars") ?? []
        )
        #if !DEMO
        Setup.prepare(hasData: FileManager.default.fileExists(atPath: fileURL.path))
        load()
        settleStreaks()
        if rewards.count == nil {
            // Start the shared streak with what the habits have built up so far.
            rewards.count = series.filter(countsForStreak).map(currentStreak).reduce(0, +)
        }
        #endif
        prune()
        if generateRecurring() { save() }
    }

    // MARK: - What the list shows

    /// Items for today: everything planned for today plus unfinished mail/own tasks from earlier days.
    /// Appointments from past days drop off.
    /// Shown in the user's order. New items are slotted in by time (see `normalizeOrder`).
    var todayItems: [TodoItem] {
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        let visible = visibleItems
        // Open tasks in the user's order, finished ones below in the order they were checked off.
        // A task keeps its place in `order`, so unchecking puts it back where it was.
        let ordered = visible.filter { !$0.done }.sorted { (rank[$0.id] ?? .max) < (rank[$1.id] ?? .max) }
        // Pinned (and pink) tasks go on top; each group keeps the user's order.
        let open = ordered.filter(\.isPinned) + ordered.filter { !$0.isPinned }
        let done = visible.filter(\.done).sorted { ($0.doneAt ?? .distantPast) < ($1.doneAt ?? .distantPast) }
        return open + done
    }

    private var visibleItems: [TodoItem] {
        items.filter { item in
            let day = effectiveDay(item)
            if day == today { return true }
            if day < today {
                // Carried-over tasks stay while open; once checked off they stay in "Erledigt"
                // for the rest of the day they were checked off on.
                if item.done { return (item.doneAt ?? .distantPast) >= today }
                return item.source != .calendar
            }
            return false   // dated for a later day: shows up on that day
        }
    }

    /// The day an item belongs on the list: the day of its date/deadline if that is later than
    /// the day it was planned for, so "event on Monday" only appears on Monday.
    func effectiveDay(_ item: TodoItem) -> Date {
        guard let time = item.time else { return item.day }
        return max(item.day, time.startOfDay)
    }

    /// The user's ordering of item ids. Drag & drop rewrites it.
    private(set) var order: [UUID] = []

    /// Time an item is sorted by: appointment start / deadline; all-day events count as start of day.
    private func sortTime(_ item: TodoItem) -> Date? {
        item.isAllDay ? item.day : item.time
    }

    /// Puts items that aren't ordered yet into the list: timed ones before the first later or untimed
    /// entry, untimed ones at the end. Keeps whatever order the user dragged things into.
    private func normalizeOrder() {
        let ids = Set(items.map(\.id))
        order.removeAll { !ids.contains($0) }
        var placed = Set(order)
        let missing = visibleItems.filter { !placed.contains($0.id) }.sorted { a, b in
            switch (sortTime(a), sortTime(b)) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.createdAt < b.createdAt
            }
        }
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let visibleIDs = Set(visibleItems.map(\.id))
        for item in missing {
            var index = order.endIndex
            if let t = sortTime(item) {
                index = order.firstIndex { id in
                    guard visibleIDs.contains(id), let other = byID[id] else { return false }
                    guard let o = sortTime(other) else { return true }
                    return o > t
                } ?? order.endIndex
            }
            order.insert(item.id, at: index)
            placed.insert(item.id)
        }
    }

    enum Step { case top, up, down }

    /// Moves `id` to the position of `target` (used while dragging).
    func move(_ id: UUID, onto target: UUID) {
        let ids = todayItems.map(\.id)
        guard let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: target), from != to else { return }
        move(from: IndexSet(integer: from), to: to > from ? to + 1 : to)
    }

    func move(_ id: UUID, by step: Step) {
        let ids = todayItems.map(\.id)
        guard let from = ids.firstIndex(of: id) else { return }
        switch step {
        case .top: move(from: IndexSet(integer: from), to: 0)
        case .up where from > 0: move(from: IndexSet(integer: from), to: from - 1)
        case .down where from < ids.count - 1: move(from: IndexSet(integer: from), to: from + 2)
        default: break
        }
    }

    func move(from source: IndexSet, to destination: Int) {
        var ids = todayItems.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        let visible = Set(ids)
        order = ids + order.filter { !visible.contains($0) }
        save()
    }

    var openCount: Int { todayItems.filter { !$0.done }.count }
    var doneCount: Int { todayItems.filter { $0.done }.count }

    // MARK: - Editing

    /// Adds an own task, optionally for a given day and time. Later days show up on that day.
    func add(_ title: String, on date: Date? = nil, at time: Date? = nil, until end: Date? = nil,
             attachments: [String] = []) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let day = max((time ?? date ?? today).startOfDay, today)
        var item = TodoItem(title: trimmed, source: .manual, time: time, day: day)
        if let time, let end, end > time { item.endTime = end }
        // Own attachments win: nothing is searched then.
        if !attachments.isEmpty { item.attachments = attachments; item.attachmentsChecked = true }
        items.append(item)
        defer { Task { await findAttachments() } }
        if day > today {
            importFailed = false
            importMessage = "Eingeplant für \(day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))"
        }
        save()
    }

    /// Remembers which reminder in Reminders mirrors the task ("-": deleted there, don't mirror again).
    func linkReminder(_ id: UUID, _ reminderID: String) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].reminderID = reminderID
        save()
    }

    /// Forgets all mirrored reminders, so they are made again in a new list.
    func unlinkReminders() {
        for i in items.indices where items[i].reminderID != nil { items[i].reminderID = nil }
        save()
    }

    /// A reminder added on the iPhone to the "DayGlass" list.
    func addFromPhone(_ title: String, reminderID: String) {
        var item = TodoItem(title: title, source: .manual, day: today)
        item.reminderID = reminderID
        items.append(item)
        showInfo("Vom iPhone: \(title)")
        save()
    }

    func toggle(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].done.toggle()
        items[i].doneAt = items[i].done ? Date() : nil
        if items[i].done { award(i) } else { takeBack(i) }
        save()
    }

    func rename(_ id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].title = trimmed
        if let sid = items[i].seriesID, let k = series.firstIndex(where: { $0.id == sid }) {
            series[k].title = trimmed   // later copies get the new name too
        }
        save()
    }

    func setNote(_ id: UUID, to note: String) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        items[i].note = trimmed.isEmpty ? nil : trimmed
        if let sid = items[i].seriesID, let k = series.firstIndex(where: { $0.id == sid }) {
            series[k].note = items[i].note   // later copies get the new note too
        }
        save()
    }

    func setColor(_ id: UUID, _ color: TaskColor?) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].color = color
        if color == .rose { items[i].pinned = true }   // pink pins the task
        if let sid = items[i].seriesID, let k = series.firstIndex(where: { $0.id == sid }) {
            series[k].color = color
        }
        save()
    }

    // MARK: - Repeating tasks

    private(set) var series: [RecurringTask] = []

    func repeatRule(of item: TodoItem) -> RecurringTask? {
        guard let sid = item.seriesID else { return nil }
        return series.first { $0.id == sid }
    }

    /// New repeating task from the input field.
    func addRecurring(_ title: String, rule: RepeatRule, start: Date, time: Date?, until end: Date? = nil,
                      attachments: [String] = [], streak: Bool = true) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let cal = Calendar.current
        var first = max(start.startOfDay, today)
        // Weekly/monthly rules count from the chosen day; find the first day the rule hits.
        while !rule.matches(first, start: max(start.startOfDay, today)), first < cal.date(byAdding: .day, value: 40, to: today)! {
            first = cal.date(byAdding: .day, value: 1, to: first)!
        }
        series.append(RecurringTask(
            title: trimmed, rule: rule, start: max(start.startOfDay, today),
            hour: time.map { cal.component(.hour, from: $0) },
            minute: time.map { cal.component(.minute, from: $0) },
            endHour: end.flatMap { e in time.flatMap { e > $0 ? cal.component(.hour, from: e) : nil } },
            endMinute: end.flatMap { e in time.flatMap { e > $0 ? cal.component(.minute, from: e) : nil } },
            attachments: attachments.isEmpty ? nil : attachments,
            attachmentsChecked: attachments.isEmpty ? nil : true,
            streakOn: Self.canStreak(rule) ? streak : nil
        ))
        _ = generateRecurring()
        defer { Task { await findAttachments() } }
        showInfo(first == today ? "Wiederholt sich: \(rule.label)"
                 : "\(rule.label) – erstmals \(first.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))")
        save()
    }

    /// Makes an existing task repeat (or stop repeating with `nil`). The task itself stays.
    func setRepeat(_ id: UUID, _ rule: RepeatRule?) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        if let rule {
            if let sid = items[i].seriesID, let k = series.firstIndex(where: { $0.id == sid }) {
                series[k].rule = rule
            } else {
                let cal = Calendar.current
                let start = effectiveDay(items[i])
                var hour: Int?, minute: Int?
                var endHour: Int?, endMinute: Int?
                if let t = items[i].time, cal.component(.hour, from: t) != 0 || cal.component(.minute, from: t) != 0 {
                    hour = cal.component(.hour, from: t)
                    minute = cal.component(.minute, from: t)
                    if let e = items[i].endTime {
                        endHour = cal.component(.hour, from: e)
                        endMinute = cal.component(.minute, from: e)
                    }
                }
                let s = RecurringTask(title: items[i].title, note: items[i].note, color: items[i].color,
                                      rule: rule, start: start, hour: hour, minute: minute,
                                      endHour: endHour, endMinute: endMinute, lastGenerated: start,
                                      attachments: items[i].attachments,
                                      attachmentsChecked: items[i].attachmentsChecked)
                series.append(s)
                items[i].seriesID = s.id
            }
            showInfo("Wiederholt sich: \(rule.label)")
        } else if let sid = items[i].seriesID {
            series.removeAll { $0.id == sid }
            for k in items.indices where items[k].seriesID == sid { items[k].seriesID = nil }
            showInfo("Wiederholung beendet")
        }
        save()
    }

    /// Puts today's copy of every repeating task on the list. An unfinished copy from an earlier day
    /// is replaced, so "brush teeth" never piles up.
    @discardableResult
    func generateRecurring() -> Bool {
        var changed = false
        let cal = Calendar.current
        for k in series.indices {
            let s = series[k]
            guard s.rule.matches(today, start: s.start),
                  (s.lastGenerated ?? .distantPast) < today else { continue }
            items.removeAll { $0.seriesID == s.id && !$0.done && $0.day < today }
            series[k].lastGenerated = today
            changed = true
            // A copy the user moved onto today (or later) stands in for today's: no second one.
            if items.contains(where: { $0.seriesID == s.id && !$0.done && $0.day >= today }) { continue }
            var item = TodoItem(title: s.title, note: s.note, source: .manual,
                                time: s.hour.flatMap { cal.date(bySettingHour: $0, minute: s.minute ?? 0, second: 0, of: today) },
                                day: today)
            item.color = s.color
            item.attachments = s.attachments
            item.attachmentsChecked = s.attachmentsChecked
            item.seriesID = s.id
            if let h = s.endHour, item.time != nil {
                item.endTime = cal.date(bySettingHour: h, minute: s.endMinute ?? 0, second: 0, of: today)
            }
            items.append(item)
            series[k].lastGenerated = today
            changed = true
        }
        return changed
    }

    func togglePin(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].pinned = !items[i].isPinned
        save()
    }

    func delete(_ id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    // MARK: - Deleting for good

    /// Deleted series, so they can be brought back from the ⋯ menu.
    private(set) var deletedSeries: [RecurringTask] = []
    /// Repeating appointments that stay off the list (calendar key → title).
    private(set) var hiddenEvents: [String: String] = [:]

    /// True if deleting only today's copy would let the task come back another day.
    func comesBack(_ item: TodoItem) -> Bool {
        repeatRule(of: item) != nil || (item.repeats == true && item.calendarKey != nil)
    }

    /// Removes a repeating task including all future copies. Copies already checked off stay in "Erledigt".
    /// Appointments are only hidden here, never deleted from the calendar.
    func deleteForever(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        if let s = repeatRule(of: item) {
            series.removeAll { $0.id == s.id }
            deletedSeries.removeAll { $0.id == s.id }
            deletedSeries = Array((deletedSeries + [s]).suffix(20))
            items.removeAll { $0.id == id || ($0.seriesID == s.id && !$0.done) }
        } else if item.repeats == true, let key = item.calendarKey {
            hiddenEvents[key] = item.title
            items.removeAll { $0.id == id || $0.calendarKey == key }
        } else {
            return delete(id)
        }
        showInfo("„\(item.title)“ für immer gelöscht")
        save()
    }

    func restoreSeries(_ id: UUID) {
        guard var s = deletedSeries.first(where: { $0.id == id }) else { return }
        deletedSeries.removeAll { $0.id == id }
        // Today's copy comes back too, unless it was already checked off.
        let hasToday = items.contains { $0.seriesID == id && $0.day == today }
        s.lastGenerated = hasToday ? today : nil
        series.append(s)
        generateRecurring()
        showInfo("„\(s.title)“ wiederhergestellt")
        save()
    }

    func restoreEvent(_ key: String) {
        guard hiddenEvents.removeValue(forKey: key) != nil else { return }
        knownExternalIDs = knownExternalIDs.filter { !$0.hasPrefix(key + ":") }
        save()
        Task { await runImport() }
    }

    /// Changes day, time, repetition and streak of any task afterwards (from its details).
    func setSchedule(_ id: UUID, _ schedule: Schedule) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let cal = Calendar.current
        let day = max(schedule.date.startOfDay, today)
        items[i].day = day
        items[i].time = schedule.startDate.map { Schedule.combine(day, $0) }
        items[i].endTime = schedule.endDate.map { Schedule.combine(day, $0) }
        items[i].isAllDay = false
        if items[i].source == .calendar {
            // Detach from the calendar import, which would otherwise reset the time.
            items[i].source = .manual
            items[i].externalID = nil
            if items[i].note == nil, let name = items[i].calendarName { items[i].note = "Termin aus \(name)" }
        }
        order.removeAll { $0 == id }   // slotted in by time again

        let current = repeatRule(of: items[i])?.rule
        if schedule.rule != current { setRepeat(id, schedule.rule) }
        if let sid = items[i].seriesID, let k = series.firstIndex(where: { $0.id == sid }) {
            let start = schedule.startDate, end = schedule.endDate
            series[k].hour = start.map { cal.component(.hour, from: $0) }
            series[k].minute = start.map { cal.component(.minute, from: $0) }
            series[k].endHour = end.map { cal.component(.hour, from: $0) }
            series[k].endMinute = end.map { cal.component(.minute, from: $0) }
            if Self.canStreak(series[k].rule) { setStreak(sid, on: schedule.streak) }
        }
        showInfo("Gespeichert")
        save()
    }

    /// The task's day, time, repetition and streak as the picker shows them.
    func schedule(of item: TodoItem) -> Schedule {
        var s = Schedule()
        s.date = effectiveDay(item)
        let cal = Calendar.current
        if let t = item.time, !item.isAllDay,
           cal.component(.hour, from: t) != 0 || cal.component(.minute, from: t) != 0 {
            s.withTime = true
            s.start = t
            if let e = item.endTime, e > t { s.withEnd = true; s.end = e } else { s.end = t.addingTimeInterval(3600) }
        }
        if let r = repeatRule(of: item) {
            s.rule = r.rule
            s.streak = countsForStreak(r) || !Self.canStreak(r.rule)
        }
        return s
    }

    func moveToTomorrow(_ id: UUID) {
        reschedule(id, to: Calendar.current.date(byAdding: .day, value: 1, to: today)!)
    }

    /// Moves a task or appointment to another day, keeping its time of day.
    /// Appointments are only moved here in DayGlass, not in the calendar itself.
    func reschedule(_ id: UUID, to date: Date) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let cal = Calendar.current
        let day = max(date.startOfDay, today)
        items[i].day = day
        if let t = items[i].time {
            let hm = cal.dateComponents([.hour, .minute], from: t)
            let hasTime = (hm.hour ?? 0) != 0 || (hm.minute ?? 0) != 0
            items[i].time = hasTime ? cal.date(bySettingHour: hm.hour!, minute: hm.minute!, second: 0, of: day) : nil
            if let end = items[i].endTime, let start = items[i].time {
                items[i].endTime = start.addingTimeInterval(end.timeIntervalSince(t))
            }
        }
        if items[i].source == .calendar {
            // Detach from the calendar import: it would otherwise move it back or drop it.
            // The id stays in knownExternalIDs, so today's import doesn't add it again.
            items[i].source = .manual
            items[i].externalID = nil
            if items[i].note == nil, let cal = items[i].calendarName { items[i].note = "Termin aus \(cal)" }
        }
        items[i].done = false
        items[i].doneAt = nil
        order.removeAll { $0 == id }   // slotted in by time on the new day
        showInfo(day == today ? "Auf heute gelegt"
                 : "Verschoben auf \(day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))")
        save()
    }

    func clearDone() {
        let doneIDs = Set(todayItems.filter(\.done).map(\.id))
        items.removeAll { doneIDs.contains($0.id) }
        save()
    }

    /// Short note in the footer, e.g. after handing a task to Claude.
    func showInfo(_ text: String, failed: Bool = false) {
        importFailed = failed
        importMessage = text
    }

    // MARK: - Reply drafts

    /// Tasks Claude is currently writing a draft for.
    private(set) var drafting: Set<UUID> = []

    func writeDraft(for id: UUID) {
        guard !drafting.contains(id),
              let item = items.first(where: { $0.id == id }),
              let mailID = item.resolvedMailID else { return }
        drafting.insert(id)
        importFailed = false
        importMessage = "Claude schreibt einen Entwurf …"
        Task {
            do {
                try await DraftWriter.writeDraft(mailID: mailID, task: item)
                if let i = items.firstIndex(where: { $0.id == id }) { items[i].draftedAt = Date() }
                importMessage = "Entwurf in Mail geöffnet – nichts gesendet"
                save()
            } catch {
                importFailed = true
                importMessage = "Entwurf: \(error.localizedDescription)"
            }
            drafting.remove(id)
        }
    }

    // MARK: - Morning import

    #if DEMO
    /// Made-up tasks for the demo, put on the list like an import would.
    func demoInsert(_ new: [TodoItem]) {
        items += new
        save()
    }
    #endif

    func tick() {
        #if DEMO
        return
        #endif
        let now = Date().startOfDay
        if now != today { today = now; prune(); settleStreaks() }
        if generateRecurring() { save() }
        importIfNeeded()
        if !isImporting, Date().timeIntervalSince(lastMailCheck ?? .distantPast) >= mailInterval {
            Task { _ = await syncMail() }
        }
        Task { _ = await syncNotes() }
        WhatsAppBridge.shared.ensureRunning()
        Task { _ = await syncWhatsApp() }
        Task { await findAttachments() }
        Reminders.check(self)
        Task { await PhoneSync.sync(self) }
    }

    // MARK: - Attachments

    /// Changes the attachments of a task, and of its series so later copies get them too.
    private func setAttachments(_ id: UUID, _ values: [String]) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].attachments = values
        items[i].attachmentsChecked = true
        if let sid = items[i].seriesID, let k = series.firstIndex(where: { $0.id == sid }) {
            series[k].attachments = values
            series[k].attachmentsChecked = true
        }
    }

    func attach(_ id: UUID, _ values: [String]) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        setAttachments(id, item.allAttachments + values.filter { !item.allAttachments.contains($0) })
        save()
    }

    func detach(_ id: UUID, _ value: String) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        setAttachments(id, item.allAttachments.filter { $0 != value })
        save()
    }

    private var findingAttachments = false
    /// Only tasks created after this feature arrived are searched, not the whole old list.
    private let attachmentsSince: Date = {
        if let d = UserDefaults.standard.object(forKey: "attachmentsSince") as? Date { return d }
        let now = Date()
        UserDefaults.standard.set(now, forKey: "attachmentsSince")
        return now
    }()

    /// Looks for links and PDFs that belong to new tasks: from the mail, the chat, the appointment,
    /// earlier tasks with the same title, and PDFs on this Mac.
    func findAttachments() async {
        #if DEMO
        return
        #endif
        guard !findingAttachments else { return }
        findingAttachments = true
        defer { findingAttachments = false }

        let new = items.filter { item in
            guard item.attachmentsChecked != true, !item.done, item.createdAt >= attachmentsSince else { return false }
            // A series whose copies were already searched stays as it is.
            return true
        }.prefix(8)
        guard !new.isEmpty else { return }

        var certain: [UUID: [String]] = [:]
        var jobs: [AttachmentFinder.Job] = []
        for item in new {
            // Same task as before: same attachments.
            if let before = items.last(where: { $0.id != item.id && !$0.allAttachments.isEmpty && $0.source == item.source
                && $0.title.lowercased() == item.title.lowercased() }) {
                certain[item.id] = before.allAttachments
                continue
            }
            var candidates: [String] = []
            if item.source == .mail, let mailID = item.resolvedMailID {
                certain[item.id] = await AttachmentFinder.mailPDFs(mailID: mailID, taskID: item.id)
                if let mail = try? await DraftWriter.fetchMail(id: mailID) { candidates += Attachment.links(in: mail.body) }
            }
            if item.source == .whatsapp, let jid = item.whatsAppJID {
                let since = item.createdAt.addingTimeInterval(-3 * 86_400)
                let msgs = (try? await Task.detached { try WhatsAppReader.directMessages(since: since) }.value) ?? []
                for m in msgs where m.chat == jid { candidates += Attachment.links(in: m.content) }
            }
            if let text = item.linkSource { candidates += Attachment.links(in: text) }
            if item.source == .manual || item.source == .note {
                candidates += Attachment.links(in: item.title)
            }
            candidates = Array(candidates.prefix(15))
            candidates += await AttachmentFinder.localPDFs(for: item.title)
            let own = item.source == .manual || item.source == .note
            if !candidates.isEmpty || own {
                jobs.append(.init(id: item.id, title: item.title, note: item.plainNote,
                                  candidates: candidates, allowPublicLink: own && !item.hasMarkdownLinks))
            }
        }

        var picked: [UUID: [String]] = [:]
        if !jobs.isEmpty {
            guard let answer = try? await AttachmentFinder.pick(jobs) else {
                // Claude unavailable: keep what is certain, look again next time for the rest.
                for (id, values) in certain where !values.isEmpty { mergeFound(id, values) }
                save()
                return
            }
            picked = answer
        }
        for item in new { mergeFound(item.id, (certain[item.id] ?? []) + (picked[item.id] ?? [])) }
        save()
    }

    /// Adds found attachments unless the user changed them in the meantime.
    private func mergeFound(_ id: UUID, _ values: [String]) {
        guard let item = items.first(where: { $0.id == id }), item.attachmentsChecked != true else { return }
        var seen = Set<String>()
        setAttachments(id, (item.allAttachments + values).filter { seen.insert($0).inserted })
    }

    // MARK: - WhatsApp

    private var syncingWhatsApp = false

    private var waVerdicts: [String: WAVerdict] = {
        guard let data = UserDefaults.standard.data(forKey: "whatsAppVerdicts") else { return [:] }
        return (try? JSONDecoder().decode([String: WAVerdict].self, from: data)) ?? [:]
    }() {
        didSet {
            if let data = try? JSONEncoder().encode(waVerdicts) {
                UserDefaults.standard.set(data, forKey: "whatsAppVerdicts")
            }
        }
    }

    /// Turns unanswered direct chats into a few well-chosen tasks (see `WhatsApp` for the rules).
    @discardableResult
    func syncWhatsApp() async -> String? {
        guard WhatsApp.enabled, !syncingWhatsApp,
              FileManager.default.fileExists(atPath: WhatsApp.dbPath) else { return nil }
        syncingWhatsApp = true
        defer { syncingWhatsApp = false }

        let messages: [WAMessage]
        do {
            let since = WhatsApp.startDate
            messages = try await Task.detached { try WhatsAppReader.directMessages(since: since) }.value
        } catch {
            return error.localizedDescription
        }

        let now = Date()
        var changed = await followUpWhatsApp(messages, now: now)
        var toJudge: [WhatsAppJudge.Thread] = []
        var pendingChats = Set<String>()

        for (jid, msgs) in Dictionary(grouping: messages, by: \.chat) {
            let lastMine = msgs.last(where: \.fromMe)?.time
            let pending = msgs.filter { msg in !msg.fromMe && (lastMine.map { msg.time > $0 } ?? true) }

            if pending.isEmpty {
                // Answered in WhatsApp. Whether that finishes the task is decided by the
                // follow-up check below, which reads what was actually said.
                if waVerdicts[jid] != nil { waVerdicts[jid] = nil }
                continue
            }
            pendingChats.insert(jid)

            // Let a burst of messages settle, and skip chats already judged at this message.
            guard let newest = pending.last,
                  now.timeIntervalSince(newest.time) >= WhatsApp.quietMinutes * 60,
                  waVerdicts[jid]?.lastMessageID != newest.id else { continue }
            var name = WhatsApp.cleanName(newest.chatName)
            if name == jid, let phone = WhatsApp.phone(fromJID: jid) { name = "+\(phone)" }
            let first = pending[0].time
            toJudge.append(.init(jid: jid, name: name,
                                 pending: Array(pending.suffix(12)),
                                 context: Array(msgs.filter { $0.time < first }.suffix(4))))
        }

        // Verdicts of chats that are no longer waiting on a reply are dropped.
        for jid in waVerdicts.keys where !pendingChats.contains(jid) { waVerdicts[jid] = nil }

        if !toJudge.isEmpty {
            do {
                for batch in stride(from: 0, to: toJudge.count, by: 25).map({ Array(toJudge[$0..<min($0 + 25, toJudge.count)]) }) {
                    let answers = try await WhatsAppJudge.judge(batch, today: today)
                    for t in batch { waVerdicts[t.jid] = WhatsAppJudge.verdict(from: answers[t.jid], thread: t) }
                }
            } catch {
                if changed { save() }
                return error.localizedDescription
            }
        }

        // Create tasks: asks right away, "reply expected" after 3 days – one per chat, a few per day.
        let createdToday = items.filter { $0.source == .whatsapp && $0.createdAt >= today }.count
        var budget = WhatsApp.dailyLimit - createdToday
        for (jid, v) in waVerdicts.sorted(by: { $0.value.pendingSince < $1.value.pendingSince }) where budget > 0 {
            if items.contains(where: { $0.whatsAppJID == jid && !$0.done && !$0.isWhatsAppPlan }) { continue }
            let due: Bool
            switch v.action {
            case .task: due = true
            case .wait: due = now >= Calendar.current.date(byAdding: .day, value: WhatsApp.reminderDays, to: v.pendingSince)!
            case .ignore: due = false
            }
            guard due else { continue }
            var note = v.note
            if v.action == .wait {
                let since = "seit \(v.pendingSince.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))) offen"
                note = note.map { "\(since) · \($0)" } ?? since
            }
            let item = TodoItem(title: v.title, note: note, source: .whatsapp, day: today,
                                externalID: "wa:\(jid):\(v.lastMessageID)")
            if merge([item]) > 0 { budget -= 1; changed = true }
        }

        if changed { save() }
        return nil
    }

    /// Newest message of each chat the follow-up check has already read.
    private var waFollowUpChecked: [String: String] = UserDefaults.standard.dictionary(forKey: "whatsAppFollowUp") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(waFollowUpChecked, forKey: "whatsAppFollowUp") }
    }

    /// Reads chats that moved on after a task or where the user wrote something:
    /// ticks off to-dos that got done, puts agreed plans on their day and time, and turns
    /// proposals that are still open into a "bestätigen?" reminder for the next day.
    /// Returns whether the list changed.
    private func followUpWhatsApp(_ messages: [WAMessage], now: Date) async -> Bool {
        let cal = Calendar.current
        var threads: [WhatsAppFollowUp.Thread] = []
        var newest: [String: String] = [:]

        for (jid, msgs) in Dictionary(grouping: messages, by: \.chat) {
            // After the user's own message there is nothing to wait for; otherwise let a burst settle.
            guard let last = msgs.last,
                  now.timeIntervalSince(last.time) >= (last.fromMe ? 2 : WhatsApp.quietMinutes) * 60,
                  waFollowUpChecked[jid] != last.id else { continue }
            let checkedTime = waFollowUpChecked[jid].flatMap { id in msgs.first { $0.id == id }?.time }
            let fresh = msgs.filter { $0.time > (checkedTime ?? .distantPast) }
            var name = WhatsApp.cleanName(last.chatName)
            if name == jid, let phone = WhatsApp.phone(fromJID: jid) { name = "+\(phone)" }
            // Tasks from this chat, plus open tasks of the user's own that name the person
            // ("Jan Briefe abholen" for the chat with Jan).
            let first = name.split(separator: " ").first.map(String.init) ?? ""
            let open = items.filter { item in
                guard !item.done else { return false }
                if item.whatsAppJID == jid { return true }
                guard item.whatsAppJID == nil, first.count >= 3 else { return false }
                return item.title.range(of: "\\b\(NSRegularExpression.escapedPattern(for: first))\\b",
                                        options: [.regularExpression, .caseInsensitive]) != nil
            }
            // Only chats that can change something: an open to-do, or the user wrote.
            guard !open.isEmpty || fresh.contains(where: \.fromMe) else {
                waFollowUpChecked[jid] = last.id
                continue
            }
            threads.append(.init(
                jid: jid, name: name,
                messages: Array(msgs.suffix(16)),
                newAfter: checkedTime ?? .distantPast,
                open: open.enumerated().map { ("t\($0.offset + 1)", $0.element) }
            ))
            newest[jid] = last.id
        }
        guard !threads.isEmpty else { return false }

        // Every other open task, from any source and any day: a chat may finish those too.
        let inThreads = Set(threads.flatMap { $0.open.map(\.item.id) })
        let others = items.filter { !$0.done && !inThreads.contains($0.id) }
            .sorted { effectiveDay($0) < effectiveDay($1) }
            .prefix(120)
            .enumerated().map { (key: "o\($0.offset + 1)", item: $0.element) }

        var changed = false
        for batch in stride(from: 0, to: threads.count, by: 15).map({ Array(threads[$0..<min($0 + 15, threads.count)]) }) {
            guard let answers = try? await WhatsAppFollowUp.judge(batch, others: others, now: now) else { continue }   // retried next time
            for t in batch {
                defer { waFollowUpChecked[t.jid] = newest[t.jid] }
                guard let answer = answers[t.jid] else { continue }

                // Finished to-dos.
                let doneKeys = Set(answer.done ?? [])
                for (key, item) in t.open + others where doneKeys.contains(key) {
                    if let i = items.firstIndex(where: { $0.id == item.id }), !items[i].done {
                        items[i].done = true
                        items[i].doneAt = now
                        changed = true
                    }
                }

                // Plans made in the chat.
                let proposedOn = (t.messages.last?.time ?? now).startOfDay
                for plan in answer.plans ?? [] {
                    guard let day = WhatsAppFollowUp.date(plan.date, nil), day >= today else { continue }
                    let start = plan.start.flatMap { WhatsAppFollowUp.date(plan.date, $0) }
                    let end = plan.end.flatMap { WhatsAppFollowUp.date(plan.date, $0) }
                    let key = "\(plan.date)T\(plan.start ?? "")"
                    let when = start.map { $0.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()) }
                        ?? day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))

                    if plan.status == "confirmed" {
                        var item = TodoItem(title: plan.title, note: "In WhatsApp mit \(t.name) ausgemacht",
                                            source: .whatsapp, time: start, day: day,
                                            externalID: "wa:\(t.jid):ev:\(key)")
                        item.endTime = end
                        if merge([item]) > 0 { changed = true }
                        // A reminder to confirm this plan is no longer needed.
                        for i in items.indices where items[i].externalID == "wa:\(t.jid):rem:\(key)" && !items[i].done {
                            items[i].done = true
                            items[i].doneAt = now
                            changed = true
                        }
                    } else {
                        // Not settled yet: remind the day after it came up (at the latest on the day itself).
                        let next = cal.date(byAdding: .day, value: 1, to: proposedOn)!
                        let remindOn = max(min(next, day), today)
                        let item = TodoItem(title: "\(plan.title) bestätigen? (\(when))",
                                            note: "In WhatsApp mit \(t.name) vorgeschlagen, noch offen",
                                            source: .whatsapp, day: remindOn,
                                            externalID: "wa:\(t.jid):rem:\(key)")
                        if merge([item]) > 0 { changed = true }
                    }
                }
            }
        }
        return changed
    }

    // MARK: - Apple Notes ("TODO Integration")

    private var syncingNotes = false

    /// Mirrors the lines of the note into the list. Returns an error text, or nil on success.
    @discardableResult
    func syncNotes() async -> String? {
        #if !DEMO
        guard Setup.isOn(.notes) else { return nil }
        #endif
        guard !syncingNotes else { return nil }
        syncingNotes = true
        defer { syncingNotes = false }
        do {
            let lines = try await NoteSync.readLines(today: today)
            let keys = Set(lines.map { "note:\($0.key)" })

            // Lines deleted from the note: drop their open tasks and forget them,
            // so typing the line again brings it back.
            let gone = items.filter { $0.source == .note && !$0.done && !keys.contains($0.externalID ?? "") }
            #if !DEMO
            items.removeAll { item in gone.contains { $0.id == item.id } }
            #endif
            knownExternalIDs = knownExternalIDs.filter { !$0.hasPrefix("note:") || keys.contains($0) }

            let incoming = lines.map { line in
                TodoItem(title: line.title, source: .note, time: line.time,
                         day: line.day ?? today, externalID: "note:\(line.key)")
            }
            let added = merge(incoming)
            if added > 0 || !gone.isEmpty { save() }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func importIfNeeded() {
        let now = Date()
        guard Calendar.current.component(.hour, from: now) >= importHour else { return }
        if let lastImport, lastImport >= now.startOfDay { return }
        Task { await runImport() }
    }

    func runImport() async {
        #if DEMO
        return
        #endif
        guard !isImporting else { return }
        isImporting = true
        importFailed = false
        importMessage = "Lese Kalender …"
        var problems: [String] = []
        var added = 0

        if Setup.isOn(.calendar) { do {
            let events = try await CalendarImporter().todaysEvents(excluding: excludedCalendars)
                .filter { hiddenEvents[$0.calendarKey ?? ""] == nil }
            // Drop today's appointments that are no longer in the calendar (deleted, moved, hidden).
            let current = Set(events.compactMap(\.externalID))
            items.removeAll { $0.source == .calendar && $0.day == today && !current.contains($0.externalID ?? "") }
            added += merge(events)
        } catch {
            problems.append(error.localizedDescription)
        } }

        if let problem = await syncNotes() { problems.append("Notizen: \(problem)") }
        if WhatsApp.enabled {
            WhatsAppBridge.shared.ensureRunning()
            if WhatsAppBridge.shared.status == .needsPairing {
                problems.append("WhatsApp neu koppeln (⋯ › WhatsApp)")
            } else if let problem = await syncWhatsApp() {
                problems.append("WhatsApp: \(problem)")
            }
        }

        importMessage = "Lese Mails …"
        switch await syncMail() {
        case .added(let n): added += n
        case .failed(let problem): problems.append(problem)
        }

        lastImport = Date()
        isImporting = false
        if problems.isEmpty {
            importMessage = added == 0 ? nil : "\(added) neu"
        } else {
            importFailed = true
            importMessage = problems.joined(separator: " · ")
        }
        save()
    }

    enum MailResult { case added(Int), failed(String) }

    private var syncingMail = false
    /// When mail was last read (during the day every `mailInterval`).
    private var lastMailCheck: Date? {
        get { UserDefaults.standard.object(forKey: "lastMailCheck") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "lastMailCheck") }
    }
    private let mailInterval: TimeInterval = 20 * 60

    /// Reads new mail and lets Claude turn personal mails into tasks.
    /// Mass mails and machine senders never reach Claude.
    func syncMail() async -> MailResult {
        guard Setup.isOn(.mail), !syncingMail else { return .added(0) }
        syncingMail = true
        defer { syncingMail = false }
        let started = Date()
        // Back to the previous check (with some overlap), at most 3 days; mails already read are skipped.
        let since = max((lastMailCheck ?? started.addingTimeInterval(-18 * 3600)).addingTimeInterval(-15 * 60),
                        started.addingTimeInterval(-72 * 3600))
        do {
            let fresh = try await MailImporter.recentMails(since: since).filter { !wasProcessed($0) }
            // Each mail goes to Claude only once; re-reading would word the same task differently.
            let skipped = fresh.filter { $0.isAutomated && !$0.flagged }
            knownExternalIDs.formUnion(skipped.map { "mailseen:\($0.id)" })
            let mails = fresh.filter { !($0.isAutomated && !$0.flagged) }
            var added = 0
            if !mails.isEmpty {
                do {
                    let tasks = try await TaskExtractor.extract(from: mails, today: today)
                    added += merge(tasks)
                    knownExternalIDs.formUnion(mails.map { "mailseen:\($0.id)" })
                } catch {
                    // Claude unavailable: at least put flagged mails on the list.
                    added += merge(TaskExtractor.flaggedFallback(from: mails, today: today))
                    lastMailCheck = started
                    save()
                    return .failed(error.localizedDescription)
                }
            }
            lastMailCheck = started
            if added > 0 || !skipped.isEmpty { save() }
            return .added(added)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func wasProcessed(_ mail: MailMessage) -> Bool {
        knownExternalIDs.contains("mailseen:\(mail.id)")
            || knownExternalIDs.contains { $0.hasPrefix("mail:\(mail.id):") && !$0.hasSuffix(":flagged") }
    }

    private func merge(_ incoming: [TodoItem]) -> Int {
        var added = 0
        for item in incoming {
            guard let ext = item.externalID else { continue }
            if let i = items.firstIndex(where: { $0.externalID == ext }) {
                // Keep the user's checkmark, refresh time and title of appointments.
                if item.source == .calendar {
                    items[i].time = item.time
                    items[i].endTime = item.endTime
                    items[i].title = item.title
                    items[i].note = item.note
                    items[i].calendarName = item.calendarName
                    items[i].linkSource = item.linkSource
                    items[i].repeats = item.repeats
                }
                continue
            }
            guard !knownExternalIDs.contains(ext) else { continue }
            knownExternalIDs.insert(ext)
            items.append(item)
            added += 1
        }
        return added
    }

    // MARK: - Launch at login

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                importMessage = "Autostart: \(error.localizedDescription)"
                importFailed = true
            }
        }
    }

    // MARK: - Points

    var rewards = RewardState() { didSet { save() } }

    /// Last day before `day` on which the series was due.
    private func previousDue(_ s: RecurringTask, before day: Date) -> Date? {
        let cal = Calendar.current
        for back in 1...62 {
            let d = cal.date(byAdding: .day, value: -back, to: day)!
            if s.rule.matches(d, start: s.start) { return d }
        }
        return nil
    }

    /// The streak as it stands today: it breaks once a due day went by without the task.
    func currentStreak(_ s: RecurringTask) -> Int {
        guard let last = s.lastDoneDay else { return 0 }
        return last == today || last == previousDue(s, before: today) ? (s.streak ?? 0) : 0
    }

    func series(_ id: UUID?) -> RecurringTask? { series.first { $0.id == id } }
    var allSeries: [RecurringTask] { series }

    /// Daily habits count together towards the present (weekly and monthly tasks don't).
    /// Daily tasks can count towards the shared streak; the user switches that per task.
    nonisolated static func canStreak(_ rule: RepeatRule?) -> Bool { rule == .daily || rule == .weekdays }
    func countsForStreak(_ s: RecurringTask) -> Bool { Self.canStreak(s.rule) && s.streakOn != false }

    /// Switches a repeating task's streak on or off; its days are added to or taken from the shared streak.
    func setStreak(_ seriesID: UUID, on: Bool) {
        guard let k = series.firstIndex(where: { $0.id == seriesID }), countsForStreak(series[k]) != on else { return }
        let days = currentStreak(series[k])
        series[k].streakOn = on
        rewards.count = max(0, (rewards.count ?? 0) + (on ? days : -days))
        showInfo(on ? "„\(series[k].title)“ zählt zum Streak" : "„\(series[k].title)“ zählt nicht mehr zum Streak")
    }

    /// Checking off a daily habit extends its streak and adds one to the shared streak;
    /// at `goal` the user has earned a present.
    private func award(_ i: Int) {
        guard let k = series.firstIndex(where: { $0.id == items[i].seriesID }), items[i].streakCount == nil else { return }
        var s = series[k]
        if s.lastDoneDay != today {
            s.streak = (s.lastDoneDay != nil && s.lastDoneDay == previousDue(s, before: today) ? (s.streak ?? 0) : 0) + 1
            s.lastDoneDay = today
            series[k] = s
        }
        items[i].streakCount = s.streak ?? 1
        guard countsForStreak(s) else { return }
        let goal = rewards.goal
        rewards.count = (rewards.count ?? 0) + 1
        if rewards.count! >= goal {
            rewards.count! -= goal
            rewards.pending = (rewards.pending ?? []) + [.init(habit: s.title, streak: goal, date: Date())]
            showInfo("🎁 \(goal) geschafft! Gönn dir: \(rewards.title)")
            Reminders.post(title: "🎁 Streak \(goal) geschafft!", body: "Du bist drangeblieben – gönn dir: \(rewards.title)")
        } else {
            showInfo("🔥 \(rewards.count!) / \(goal)")
        }
    }

    private func takeBack(_ i: Int) {
        guard items[i].streakCount != nil else { return }
        items[i].streakCount = nil
        guard let k = series.firstIndex(where: { $0.id == items[i].seriesID }), series[k].lastDoneDay == today,
              !items.contains(where: { $0.seriesID == series[k].id && $0.done && $0.streakCount != nil }) else { return }
        let left = (series[k].streak ?? 1) - 1
        series[k].streak = left
        series[k].lastDoneDay = left > 0 ? previousDue(series[k], before: today) : nil
        guard countsForStreak(series[k]) else { return }
        if (rewards.count ?? 0) == 0, let gift = rewards.pending?.last, Calendar.current.isDateInToday(gift.date) {
            // This check had just earned the present: it goes again.
            rewards.pending?.removeLast()
            rewards.count = rewards.goal - 1
        } else {
            rewards.count = max(0, (rewards.count ?? 0) - 1)
        }
        showInfo("🔥 \(rewards.count!) / \(rewards.goal)")
    }

    /// A daily habit left out on a due day loses its streak, and the shared streak loses those days.
    func settleStreaks() {
        var lost = 0
        for k in series.indices where countsForStreak(series[k]) && (series[k].streak ?? 0) > 0 {
            if currentStreak(series[k]) == 0 {
                lost += series[k].streak ?? 0
                series[k].streak = 0
            }
        }
        if lost > 0, rewards.count != nil { rewards.count = max(0, (rewards.count ?? 0) - lost) } else { save() }
    }

    func redeem() {
        guard let gift = rewards.pending?.first else { return }
        rewards.pending?.removeFirst()
        rewards.redeemed = (rewards.redeemed ?? []) + [gift]
        showInfo("Viel Spaß mit: \(rewards.title) 🎁")
    }

    /// Repeating tasks of today that are still open.
    var openHabits: [TodoItem] { todayItems.filter { !$0.done && $0.seriesID != nil } }

    // MARK: - Persistence

    private struct StoreFile: Codable {
        var items: [TodoItem]
        var lastImport: Date?
        var knownExternalIDs: [String]
        var order: [UUID]?
        var series: [RecurringTask]?
        var deletedSeries: [RecurringTask]?
        var hiddenEvents: [String: String]?
        var rewards: RewardState?
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let file = try? JSONDecoder().decode(StoreFile.self, from: data) else { return }
        items = file.items
        lastImport = file.lastImport
        knownExternalIDs = Set(file.knownExternalIDs)
        order = file.order ?? []
        series = file.series ?? []
        deletedSeries = file.deletedSeries ?? []
        hiddenEvents = file.hiddenEvents ?? [:]
        if let r = file.rewards { rewards = r }
        // Points of the first version: a counted check-off becomes a counted streak day.
        for i in items.indices where items[i].awardedPoints != nil {
            items[i].streakCount = items[i].streakCount ?? series.first { $0.id == items[i].seriesID }?.streak ?? 1
            items[i].awardedPoints = nil
        }
        // Single attachment of older versions → list.
        for i in items.indices where items[i].attachment != nil {
            items[i].attachments = items[i].allAttachments + [items[i].attachment!]
            items[i].attachment = nil
        }
        for k in series.indices where series[k].attachment != nil {
            series[k].attachments = (series[k].attachments ?? []) + [series[k].attachment!]
            series[k].attachment = nil
        }
    }

    private func save() {
        #if DEMO
        normalizeOrder()   // the demo never writes to disk
        return
        #endif
        normalizeOrder()
        let file = StoreFile(items: items, lastImport: lastImport, knownExternalIDs: Array(knownExternalIDs), order: order, series: series,
                             deletedSeries: deletedSeries, hiddenEvents: hiddenEvents, rewards: rewards)
        if let data = try? JSONEncoder().encode(file) {
            try? data.write(to: fileURL, options: .atomic)
        }
        PhoneSync.soon(self)
    }

    /// Drops finished items older than a week and appointments from past days.
    private func prune() {
        let weekAgo = Calendar.current.date(byAdding: .day, value: -7, to: today)!
        items.removeAll { item in
            (item.source == .calendar && excludedCalendars.contains(item.calendarName ?? ""))
                || (item.source == .calendar && item.day < today) || (item.done && (item.doneAt ?? item.day) < weekAgo)
        }
        save()
    }
}
