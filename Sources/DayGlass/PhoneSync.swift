import EventKit
import Foundation

/// Shows today's list on the iPhone: it is mirrored into a "DayGlass" list in Reminders, which iCloud
/// syncs to the phone (app and widgets). Checking off works both ways, and reminders added to that
/// list on the phone become tasks here.
@MainActor
enum PhoneSync {
    static let listName = "DayGlass"
    private static let ek = EKEventStore()
    private static var running = false
    private static var pending: Task<Void, Never>?
    private static var observer: NSObjectProtocol?

    static let iCloudHint = "Fürs iPhone: Erinnerungen in iCloud einschalten (Systemeinstellungen › Apple-Konto › iCloud)"

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "phoneSync") }
        set { UserDefaults.standard.set(newValue, forKey: "phoneSync") }
    }

    /// Done state of each mirrored reminder at the last sync, to tell which side changed.
    private static var synced: [String: Bool] {
        get { UserDefaults.standard.dictionary(forKey: "phoneSynced") as? [String: Bool] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "phoneSynced") }
    }

    static var allowed: Bool { EKEventStore.authorizationStatus(for: .reminder) == .fullAccess }

    /// Asks for access to Reminders and starts mirroring. Returns false without access.
    static func enable(_ store: TodoStore) async -> Bool {
        let granted = (try? await ek.requestFullAccessToReminders()) ?? false
        enabled = granted
        if granted { await sync(store) }
        return granted
    }

    /// Syncs a moment later; several changes in a row lead to one sync.
    static func soon(_ store: TodoStore) {
        guard enabled else { return }
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await sync(store)
        }
    }

    static func sync(_ store: TodoStore) async {
        #if DEMO
        return
        #endif
        guard enabled, allowed, !running else { return }
        running = true
        defer { running = false }
        if observer == nil {
            // Changes made on the phone arrive through iCloud and show up as a store change.
            observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: ek, queue: .main) { _ in
                Task { @MainActor in soon(store) }
            }
        }
        guard let list = list(store) else { return }
        let reminders = await fetch(list)
        var byID: [String: EKReminder] = [:]
        for r in reminders { byID[r.calendarItemIdentifier] = r }
        var synced = self.synced   // read after list(), which may start over
        var changed = false

        let shown = store.todayItems
        for item in shown {
            guard let rid = item.reminderID else { continue }
            guard let r = byID[rid] else {
                // Deleted on the phone: stop mirroring this task (it stays here).
                if synced[rid] != nil { store.linkReminder(item.id, "-") }
                synced[rid] = nil
                continue
            }
            if r.isCompleted != item.done {
                if synced[rid] == item.done {
                    store.toggle(item.id)        // checked or unchecked on the phone
                } else {
                    r.isCompleted = item.done    // changed here
                    try? ek.save(r, commit: false); changed = true
                }
            }
            if apply(item, to: r) { try? ek.save(r, commit: false); changed = true }
            synced[rid] = r.isCompleted
        }

        // New on the phone: reminders in the list that DayGlass didn't put there.
        let linked = Set(store.items.compactMap(\.reminderID))
        for r in reminders where !linked.contains(r.calendarItemIdentifier) && synced[r.calendarItemIdentifier] == nil {
            guard !r.isCompleted, let title = r.title, !title.isEmpty else { continue }
            store.addFromPhone(title, reminderID: r.calendarItemIdentifier)
            synced[r.calendarItemIdentifier] = false
        }

        // No longer on today's list (moved, deleted, a past day): off the phone too.
        let shownIDs = Set(store.todayItems.compactMap(\.reminderID))
        for r in reminders where synced[r.calendarItemIdentifier] != nil && !shownIDs.contains(r.calendarItemIdentifier) {
            try? ek.remove(r, commit: false); changed = true
            synced[r.calendarItemIdentifier] = nil
        }

        // New here: put them on the phone.
        for item in store.todayItems where item.reminderID == nil {
            let r = EKReminder(eventStore: ek)
            r.calendar = list
            r.isCompleted = item.done
            _ = apply(item, to: r)
            guard (try? ek.save(r, commit: false)) != nil else { continue }
            changed = true
            store.linkReminder(item.id, r.calendarItemIdentifier)
            synced[r.calendarItemIdentifier] = item.done
        }

        if changed { try? ek.commit() }
        self.synced = synced
    }

    /// Copies title, time and note onto the reminder; true if anything changed.
    private static func apply(_ item: TodoItem, to r: EKReminder) -> Bool {
        var changed = false
        if r.title != item.title { r.title = item.title; changed = true }
        let cal = Calendar.current
        var due: DateComponents
        if let t = item.time, !item.isAllDay,
           cal.component(.hour, from: t) != 0 || cal.component(.minute, from: t) != 0 {
            due = cal.dateComponents([.year, .month, .day, .hour, .minute], from: t)
        } else {
            due = cal.dateComponents([.year, .month, .day], from: Date())
        }
        due.calendar = cal
        if r.dueDateComponents?.date != due.date || (r.dueDateComponents?.hour == nil) != (due.hour == nil) {
            r.dueDateComponents = due
            changed = true
        }
        let notes = item.plainNote
        if r.notes != notes { r.notes = notes; changed = true }
        return changed
    }

    /// iCloud's reminders account, if Reminders is switched on under iCloud on this Mac.
    private static var iCloud: EKSource? {
        ek.sources.first { $0.sourceType == .calDAV && $0.title.localizedCaseInsensitiveContains("icloud")
            && !$0.calendars(for: .reminder).isEmpty }
            ?? ek.sources.first { $0.sourceType == .calDAV && !$0.calendars(for: .reminder).isEmpty }
    }

    /// True when the list only lives on this Mac, so the iPhone can't see it.
    static var onlyOnMac: Bool {
        guard enabled, allowed else { return false }
        return iCloud == nil
    }

    /// The "DayGlass" list, created in iCloud on first use (on this Mac only if iCloud is off).
    /// A list made on this Mac moves to iCloud once Reminders is switched on there.
    private static func list(_ store: TodoStore) -> EKCalendar? {
        let cloud = iCloud
        var found = UserDefaults.standard.string(forKey: "phoneListID").flatMap { ek.calendar(withIdentifier: $0) }
        if found == nil {
            let named = ek.calendars(for: .reminder).filter { $0.title == listName }
            found = named.first { $0.source.sourceType == .calDAV } ?? named.first
        }
        if let cal = found, cal.source.sourceType == .local, cloud != nil {
            // Only the mirror lives in it: drop it and fill a new list in iCloud.
            try? ek.removeCalendar(cal, commit: true)
            store.unlinkReminders()
            synced = [:]
            found = nil
        }
        if let cal = found {
            UserDefaults.standard.set(cal.calendarIdentifier, forKey: "phoneListID")
            return cal
        }
        let cal = EKCalendar(for: .reminder, eventStore: ek)
        cal.title = listName
        cal.source = cloud ?? ek.defaultCalendarForNewReminders()?.source ?? ek.sources.first { $0.sourceType == .local }
        guard cal.source != nil, (try? ek.saveCalendar(cal, commit: true)) != nil else { return nil }
        UserDefaults.standard.set(cal.calendarIdentifier, forKey: "phoneListID")
        return cal
    }

    private static func fetch(_ list: EKCalendar) async -> [EKReminder] {
        await withCheckedContinuation { c in
            ek.fetchReminders(matching: ek.predicateForReminders(in: [list])) { c.resume(returning: $0 ?? []) }
        }
    }
}
