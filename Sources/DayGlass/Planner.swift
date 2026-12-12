import EventKit
import SwiftUI

/// Week and month overview: tasks planned for later days, repeating tasks still to come and
/// appointments from the calendar. Today shows what is on today's list.
enum PanelMode: String, CaseIterable {
    case day, week, month
    var label: String {
        switch self {
        case .day: "Tag"
        case .week: "Woche"
        case .month: "Monat"
        }
    }
}

struct AgendaEntry: Identifiable {
    enum Kind { case task, habit, event }
    var id: String
    var title: String
    var time: Date?
    var endTime: Date?
    var kind: Kind
    var done = false
    var color: Color
    /// The task on the list, if this is one (opens its details).
    var itemID: UUID?
}

extension TodoStore {
    /// Everything planned per day from `start` (inclusive) to `end` (exclusive).
    func agenda(from start: Date, to end: Date) -> [Date: [AgendaEntry]] {
        let cal = Calendar.current
        var days: [Date: [AgendaEntry]] = [:]
        func add(_ e: AgendaEntry, _ day: Date) { days[day.startOfDay, default: []].append(e) }
        let accent = Palette.accentSolid

        // Tasks: today's list as it stands, other days by their planned day.
        let todays = Set(todayItems.map(\.id))
        for item in items {
            let day = todays.contains(item.id) ? today : effectiveDay(item)
            guard day >= start, day < end else { continue }
            if day < today, !item.done { continue }   // still open: it is on today's list
            if day != today, item.source == .calendar { continue }   // past appointments come from the calendar
            let color = item.color.map { Color(red: $0.rgb.0, green: $0.rgb.1, blue: $0.rgb.2) }
            add(AgendaEntry(id: item.id.uuidString, title: item.title, time: item.isAllDay ? nil : item.time,
                            endTime: item.endTime, kind: item.source == .calendar ? .event : .task, done: item.done,
                            color: color ?? (item.source == .calendar ? .orange : accent), itemID: item.id), day)
        }

        // Repeating tasks on the days still to come.
        var day = max(start, cal.date(byAdding: .day, value: 1, to: today)!)
        while day < end {
            for s in allSeries where s.rule.matches(day, start: s.start) {
                guard !items.contains(where: { $0.seriesID == s.id && $0.day == day }) else { continue }
                let time = s.hour.flatMap { cal.date(bySettingHour: $0, minute: s.minute ?? 0, second: 0, of: day) }
                let color = s.color.map { Color(red: $0.rgb.0, green: $0.rgb.1, blue: $0.rgb.2) }
                add(AgendaEntry(id: "\(s.id)-\(day.timeIntervalSince1970)", title: s.title, time: time,
                                kind: .habit, color: color ?? accent.opacity(0.6)), day)
            }
            day = cal.date(byAdding: .day, value: 1, to: day)!
        }

        // Appointments, except today's (those are on the list already, or were hidden there).
        for event in CalendarImporter.events(from: start, to: end, excluding: excludedCalendars) {
            guard let from = event.startDate, let to = event.endDate else { continue }
            var d = max(from.startOfDay, start)
            let last = event.isAllDay ? to.addingTimeInterval(-1) : to
            repeat {
                if d != today {
                    add(AgendaEntry(id: "\(event.eventIdentifier ?? UUID().uuidString)-\(d.timeIntervalSince1970)",
                                    title: event.title ?? "Termin", time: event.isAllDay ? nil : from,
                                    endTime: event.isAllDay ? nil : to, kind: .event,
                                    color: Color(cgColor: event.calendar.cgColor)), d)
                }
                d = cal.date(byAdding: .day, value: 1, to: d)!
            } while d <= last.startOfDay && d < end
        }

        // All-day and untimed first, then by time.
        for key in days.keys {
            days[key]!.sort { a, b in
                switch (a.time, b.time) {
                case (nil, nil): a.title < b.title
                case (nil, _): true
                case (_, nil): false
                case let (x?, y?): x < y
                }
            }
        }
        return days
    }
}

extension CalendarImporter {
    /// Calendar events in a range, filtered like the daily import. Empty without calendar access.
    static func events(from start: Date, to end: Date, excluding excluded: Set<String>) -> [EKEvent] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let store = sharedStore
        return store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .filter { event in
                event.status != .canceled
                    && event.calendar.type != .birthday
                    && !excluded.contains(event.calendar.title)
                    && event.attendees?.first(where: \.isCurrentUser)?.participantStatus != .declined
            }
    }
}

/// Tag · Woche · Monat switch under the header.
struct ModePicker: View {
    @Binding var mode: PanelMode

    var body: some View {
        HStack(spacing: 4) {
            ForEach(PanelMode.allCases, id: \.self) { m in
                Chip(title: m.label, selected: mode == m) { withAnimation(.snappy) { mode = m } }
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.primary.opacity(0.05)))
    }
}

// MARK: - Views

private let de = Locale(identifier: "de_DE")
private var weekCal: Calendar = {
    var c = Calendar.current
    c.firstWeekday = 2
    c.minimumDaysInFirstWeek = 4
    return c
}()

struct WeekView: View {
    let store: TodoStore
    /// Seven days from today; the arrows move a week at a time.
    @State private var weekStart = Date().startOfDay
    @State private var agenda: [Date: [AgendaEntry]] = [:]

    var body: some View {
        VStack(spacing: 10) {
            NavBar(title: title, onBack: { move(-1) }, onForward: { move(1) },
                   onToday: weekStart == store.today ? nil : { withAnimation(.snappy) { weekStart = store.today } })
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(0..<7, id: \.self) { offset in
                        let day = weekCal.date(byAdding: .day, value: offset, to: weekStart)!
                        DaySection(day: day, isToday: day == store.today, entries: agenda[day] ?? [], store: store)
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.never)
        }
        .frame(maxHeight: .infinity)
        .onAppear(perform: reload)
        .onChange(of: weekStart) { reload() }
        .onChange(of: store.items) { reload() }
    }

    private var title: String {
        let end = weekCal.date(byAdding: .day, value: 6, to: weekStart)!
        return "\(weekStart.formatted(.dateTime.day().month(.abbreviated).locale(de))) – \(end.formatted(.dateTime.day().month(.abbreviated).locale(de)))"
    }

    private func move(_ step: Int) {
        withAnimation(.snappy) { weekStart = weekCal.date(byAdding: .day, value: 7 * step, to: weekStart)! }
    }

    private func reload() {
        agenda = store.agenda(from: weekStart, to: weekCal.date(byAdding: .day, value: 7, to: weekStart)!)
    }
}

struct MonthView: View {
    let store: TodoStore
    @State private var month = weekCal.dateInterval(of: .month, for: Date())!.start
    @State private var selected = Date().startOfDay
    @State private var agenda: [Date: [AgendaEntry]] = [:]

    var body: some View {
        VStack(spacing: 10) {
            NavBar(title: month.formatted(.dateTime.month(.wide).year().locale(de)),
                   onBack: { move(-1) }, onForward: { move(1) },
                   onToday: weekCal.isDate(month, equalTo: Date(), toGranularity: .month) ? nil : {
                       withAnimation(.snappy) { month = weekCal.dateInterval(of: .month, for: Date())!.start; selected = store.today }
                   })
            grid
            ScrollView {
                DaySection(day: selected, isToday: selected == store.today, entries: agenda[selected] ?? [], store: store)
                    .padding(.vertical, 2)
            }
            .scrollIndicators(.never)
        }
        .frame(maxHeight: .infinity)
        .onAppear(perform: reload)
        .onChange(of: month) { reload() }
        .onChange(of: store.items) { reload() }
    }

    private var grid: some View {
        let symbols = weekCal.veryShortStandaloneWeekdaySymbols
        let weekdays = Array(symbols[1...] + symbols[..<1])
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 2) {
            ForEach(Array(weekdays.enumerated()), id: \.offset) { _, s in
                Text(s).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
                    .frame(height: 14)
            }
            ForEach(Array(cells.enumerated()), id: \.offset) { _, day in
                if let day { cell(day) } else { Color.clear.frame(height: 38) }
            }
        }
    }

    private func cell(_ day: Date) -> some View {
        let entries = agenda[day] ?? []
        let isSelected = day == selected
        let isToday = day == store.today
        return Button { withAnimation(.snappy) { selected = day } } label: {
            VStack(spacing: 3) {
                Text("\(weekCal.component(.day, from: day))")
                    .font(.system(size: 12.5, weight: isSelected || isToday ? .bold : .medium, design: .rounded))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.white) : day < store.today ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                    .frame(width: 26, height: 26)
                    .background {
                        if isSelected { Circle().fill(Palette.accent) }
                        else if isToday { Circle().strokeBorder(Palette.accent, lineWidth: 1.5) }
                    }
                HStack(spacing: 2) {
                    ForEach(entries.prefix(3)) { e in
                        Circle().fill(e.color).frame(width: 4, height: 4).opacity(e.done ? 0.35 : 1)
                    }
                }
                .frame(height: 4)
            }
            .frame(maxWidth: .infinity, minHeight: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var cells: [Date?] {
        let days = weekCal.range(of: .day, in: .month, for: month)!.count
        let lead = (weekCal.component(.weekday, from: month) - weekCal.firstWeekday + 7) % 7
        return Array(repeating: nil, count: lead) + (0..<days).map { weekCal.date(byAdding: .day, value: $0, to: month)! }
    }

    private func move(_ step: Int) {
        withAnimation(.snappy) {
            month = weekCal.date(byAdding: .month, value: step, to: month)!
            selected = weekCal.isDate(month, equalTo: Date(), toGranularity: .month) ? store.today : month
        }
    }

    private func reload() {
        agenda = store.agenda(from: month, to: weekCal.date(byAdding: .month, value: 1, to: month)!)
    }
}

private struct NavBar: View {
    let title: String
    let onBack: () -> Void
    let onForward: () -> Void
    var onToday: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 13.5, weight: .bold, design: .rounded))
            Spacer()
            if let onToday {
                Button("Heute", action: onToday)
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Palette.accent)
            }
            arrow("chevron.left", onBack)
            arrow("chevron.right", onForward)
        }
        .padding(.horizontal, 4)
    }

    private func arrow(_ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.primary.opacity(0.07)))
        }
        .buttonStyle(.plain)
    }
}

private struct DaySection: View {
    let day: Date
    let isToday: Bool
    let entries: [AgendaEntry]
    let store: TodoStore

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(day.formatted(.dateTime.weekday(.wide).locale(de)))
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .foregroundStyle(isToday ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.primary))
                Text(day.formatted(.dateTime.day().month(.abbreviated).locale(de)))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                if isToday {
                    Text("HEUTE").font(.system(size: 9, weight: .bold, design: .rounded)).tracking(0.6)
                        .padding(.horizontal, 5).padding(.vertical, 1.5)
                        .background(Capsule().fill(Palette.accentSolid.opacity(0.25)))
                }
            }
            .padding(.leading, 4)
            if entries.isEmpty {
                Text("Nichts geplant").font(.system(size: 11.5)).foregroundStyle(.tertiary).padding(.leading, 4)
            } else {
                VStack(spacing: 3) {
                    ForEach(entries) { AgendaRow(entry: $0, store: store) }
                }
            }
        }
    }
}

private struct AgendaRow: View {
    let entry: AgendaEntry
    let store: TodoStore
    @State private var showDetails = false

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(entry.color).frame(width: 3.5, height: 18)
            if let time = timeText {
                Text(time)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .leading)
            }
            Text(entry.title)
                .font(.system(size: 12.5, weight: .medium))
                .strikethrough(entry.done, color: .secondary)
                .foregroundStyle(entry.done ? .secondary : .primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if entry.kind == .habit {
                Image(systemName: "repeat").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.045)))
        .contentShape(Rectangle())
        .onTapGesture { if entry.itemID != nil { showDetails = true } }
        .popover(isPresented: $showDetails, arrowEdge: .trailing) {
            if let id = entry.itemID, let item = store.items.first(where: { $0.id == id }) {
                TaskDetail(item: item, store: store) { showDetails = false }
            }
        }
    }

    private var timeText: String? {
        guard let t = entry.time else { return entry.kind == .event ? "ganzt." : nil }
        return t.formatted(.dateTime.hour().minute().locale(de))
    }
}
