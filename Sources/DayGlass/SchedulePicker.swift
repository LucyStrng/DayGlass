import SwiftUI

// Building blocks for picking a day and a from–to time, in the app's glass style.

/// The day/time a task is scheduled for, as edited in the picker.
struct Schedule: Equatable {
    var date = Date().startOfDay
    var withTime = false
    var start = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!
    var withEnd = false
    var end = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date())!
    var rule: RepeatRule?
    /// For daily tasks: count towards the shared streak.
    var streak = true

    /// The chosen day at the chosen start / end time.
    var startDate: Date? { withTime ? Self.combine(date, start) : nil }
    var endDate: Date? {
        guard withTime, withEnd else { return nil }
        let e = Self.combine(date, end)
        return e > startDate! ? e : nil
    }

    static func combine(_ day: Date, _ time: Date) -> Date {
        let cal = Calendar.current
        let t = cal.dateComponents([.hour, .minute], from: time)
        return cal.date(bySettingHour: t.hour ?? 9, minute: t.minute ?? 0, second: 0, of: day) ?? day
    }

    /// Short text for the chip in the input field, e.g. "Morgen, 14:00–15:30 · ↻ jeden Mo".
    var label: String {
        let cal = Calendar.current
        var text = cal.isDateInToday(date) ? "Heute"
            : cal.isDateInTomorrow(date) ? "Morgen"
            : date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        if let s = startDate {
            text += ", \(s.formatted(.dateTime.hour().minute()))"
            if let e = endDate { text += "–\(e.formatted(.dateTime.hour().minute()))" }
        }
        if let rule { text += " · ↻ \(rule.hint(start: date))" + (TodoStore.canStreak(rule) && streak ? " 🔥" : "") }
        return text
    }
}

/// Popover content: quick days, month calendar, optional from–to time, optional repeat.
struct SchedulePicker: View {
    @Binding var schedule: Schedule
    var showsRepeat = true
    var confirmTitle = "Fertig"
    var onConfirm: () -> Void
    var onRemove: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            QuickDays(date: $schedule.date)
            MonthCalendar(selection: $schedule.date, minimum: Date().startOfDay)

            Divider().opacity(0.5)
            TimeSection(schedule: $schedule)

            if showsRepeat {
                Divider().opacity(0.5)
                RepeatChips(rule: $schedule.rule)
                if TodoStore.canStreak(schedule.rule) {
                    HStack {
                        Label("Als Streak zählen 🔥", systemImage: "flame")
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        Spacer()
                        Toggle("", isOn: $schedule.streak.animation(.snappy))
                            .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    }
                    .help("Jeder Tag, an dem du die Aufgabe abhakst, zählt zum gemeinsamen Streak")
                    .transition(.opacity)
                }
            }

            HStack {
                if let onRemove {
                    Button("Entfernen", action: onRemove)
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(confirmTitle, action: onConfirm)
                    .buttonStyle(.glassProminent)
                    .tint(Palette.accentSolid)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 300)
    }
}

// MARK: - Pieces

struct Chip: View {
    let title: String
    var systemImage: String?
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage { Image(systemName: systemImage).font(.system(size: 10, weight: .bold)) }
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity)
            .background(Capsule().fill(selected ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Color.primary.opacity(0.07))))
            .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct QuickDays: View {
    @Binding var date: Date

    var body: some View {
        let cal = Calendar.current
        let today = Date().startOfDay
        // Next Saturday (or today, if it is one).
        let saturday = cal.nextDate(after: today.addingTimeInterval(-1), matching: DateComponents(weekday: 7),
                                    matchingPolicy: .nextTime) ?? today
        let options: [(String, Date)] = [
            ("Heute", today),
            ("Morgen", cal.date(byAdding: .day, value: 1, to: today)!),
            ("Samstag", saturday),
            ("+1 Woche", cal.date(byAdding: .day, value: 7, to: today)!),
        ]
        HStack(spacing: 6) {
            ForEach(options, id: \.0) { title, day in
                Chip(title: title, selected: cal.isDate(date, inSameDayAs: day)) {
                    withAnimation(.snappy) { date = day }
                }
            }
        }
    }
}

/// A compact month grid with round day cells; weeks start on Monday.
struct MonthCalendar: View {
    @Binding var selection: Date
    var minimum: Date
    @State private var month: Date

    private static var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.locale = Locale(identifier: "de_DE")
        c.firstWeekday = 2
        return c
    }()

    init(selection: Binding<Date>, minimum: Date) {
        _selection = selection
        self.minimum = minimum
        _month = State(initialValue: Self.cal.dateInterval(of: .month, for: selection.wrappedValue)!.start)
    }

    var body: some View {
        let cal = Self.cal
        VStack(spacing: 6) {
            HStack {
                Text(month.formatted(.dateTime.month(.wide).year().locale(Locale(identifier: "de_DE"))))
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                Spacer()
                nav("chevron.left", -1)
                    .disabled(month <= cal.dateInterval(of: .month, for: minimum)!.start)
                nav("chevron.right", 1)
            }
            .padding(.horizontal, 2)

            let symbols = cal.veryShortStandaloneWeekdaySymbols
            let weekdays = Array(symbols[1...] + symbols[..<1])   // Mo … So
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 3) {
                ForEach(Array(weekdays.enumerated()), id: \.offset) { _, s in
                    Text(s)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .frame(height: 16)
                }
                ForEach(Array(cells.enumerated()), id: \.offset) { _, day in
                    if let day { dayCell(day) } else { Color.clear.frame(height: 32) }
                }
            }
        }
        .onChange(of: selection) { _, new in
            let m = Self.cal.dateInterval(of: .month, for: new)!.start
            if m != month { withAnimation(.snappy) { month = m } }
        }
    }

    private var cells: [Date?] {
        let cal = Self.cal
        let days = cal.range(of: .day, in: .month, for: month)!.count
        let lead = (cal.component(.weekday, from: month) - cal.firstWeekday + 7) % 7
        return Array(repeating: nil, count: lead)
            + (0..<days).map { cal.date(byAdding: .day, value: $0, to: month)! }
    }

    private func dayCell(_ day: Date) -> some View {
        let cal = Self.cal
        let selected = cal.isDate(day, inSameDayAs: selection)
        let isToday = cal.isDateInToday(day)
        let disabled = day < minimum.startOfDay
        let weekend = cal.isDateInWeekend(day)
        return Button {
            withAnimation(.snappy) { selection = day }
        } label: {
            Text("\(cal.component(.day, from: day))")
                .font(.system(size: 12.5, weight: selected || isToday ? .bold : .medium, design: .rounded))
                .frame(width: 32, height: 32)
                .background {
                    if selected {
                        Circle().fill(Palette.accent)
                            .shadow(color: Palette.accentSolid.opacity(0.45), radius: 6, y: 2)
                    } else if isToday {
                        Circle().strokeBorder(Palette.accent, lineWidth: 1.5)
                    }
                }
                .foregroundStyle(
                    selected ? AnyShapeStyle(.white)
                        : disabled ? AnyShapeStyle(.tertiary)
                        : weekend ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func nav(_ symbol: String, _ step: Int) -> some View {
        Button {
            withAnimation(.snappy) { month = Self.cal.date(byAdding: .month, value: step, to: month)! }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.primary.opacity(0.07)))
        }
        .buttonStyle(.plain)
    }
}

private struct TimeSection: View {
    @Binding var schedule: Schedule

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Uhrzeit", systemImage: "clock")
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                Spacer()
                Toggle("", isOn: $schedule.withTime.animation(.snappy))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
            }

            if schedule.withTime {
                HStack(spacing: 8) {
                    TimeBox(label: "Von", time: $schedule.start)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.tertiary)
                    if schedule.withEnd {
                        TimeBox(label: "Bis", time: $schedule.end) {
                            withAnimation(.snappy) { schedule.withEnd = false }
                        }
                    } else {
                        Button {
                            withAnimation(.snappy) {
                                schedule.end = schedule.start.addingTimeInterval(3600)
                                schedule.withEnd = true
                            }
                        } label: {
                            Label("Bis …", systemImage: "plus")
                                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                .frame(maxWidth: .infinity, minHeight: 40)
                                .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                                .foregroundStyle(.secondary)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                if schedule.withEnd {
                    HStack(spacing: 6) {
                        ForEach([(30, "30 Min"), (60, "1 Std"), (90, "1,5 Std"), (120, "2 Std")], id: \.0) { minutes, title in
                            let end = schedule.start.addingTimeInterval(Double(minutes) * 60)
                            Chip(title: title, selected: Self.sameTime(schedule.end, end)) {
                                schedule.end = end
                            }
                        }
                    }
                }
            }
        }
        .onChange(of: schedule.start) { old, new in
            // Moving the start keeps the duration.
            if schedule.withEnd { schedule.end = schedule.end.addingTimeInterval(new.timeIntervalSince(old)) }
        }
    }

    static func sameTime(_ a: Date, _ b: Date) -> Bool {
        let cal = Calendar.current
        return cal.component(.hour, from: a) == cal.component(.hour, from: b)
            && cal.component(.minute, from: a) == cal.component(.minute, from: b)
    }
}

private struct TimeBox: View {
    let label: String
    @Binding var time: Date
    var onClear: (() -> Void)?

    var body: some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 1) {
                Text(label.uppercased())
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                DatePicker("", selection: $time, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.field)
                    .labelsHidden()
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
            }
            if let onClear {
                Button(action: onClear) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Ohne Endzeit")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}

private struct RepeatChips: View {
    @Binding var rule: RepeatRule?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Wiederholen", systemImage: "repeat")
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
            let options: [(String, RepeatRule?)] = [
                ("Nie", nil), ("Täglich", .daily), ("Werktags", .weekdays),
                ("Wöchentlich", .weekly), ("2 Wochen", .biweekly), ("Monatlich", .monthly),
            ]
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(options, id: \.0) { title, value in
                    Chip(title: title, selected: rule == value) { withAnimation(.snappy) { rule = value } }
                }
            }
        }
    }
}
