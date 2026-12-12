import SwiftUI
import UserNotifications

/// Streak goal for repeating tasks: every `goal` days in a row earn a present.
struct RewardState: Codable {
    var goalStreak: Int?
    var goalTitle: String?
    /// Shared streak of all daily habits since the last present (one per habit and day).
    var count: Int?
    /// Presents earned and not yet redeemed, and the ones already enjoyed.
    var pending: [Gift]?
    var redeemed: [Gift]?

    struct Gift: Codable { var habit: String; var streak: Int; var date: Date }

    var goal: Int { max(2, goalStreak ?? 100) }
    var title: String { (goalTitle?.isEmpty == false ? goalTitle : nil) ?? "ein Geschenk" }
}

/// Evening nudges for repeating tasks that are still open, and one when a timed one is due.
@MainActor
enum Reminders {
    /// Notifications need an app bundle; a bare binary (tests) would crash on them.
    private static let canNotify = Bundle.main.bundleIdentifier != nil

    static var enabled: Bool {
        get { canNotify && UserDefaults.standard.object(forKey: "remindersOn") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "remindersOn"); if newValue { requestPermission() } }
    }
    /// Hour of the evening reminder; a second, last one follows 2½ hours later.
    static var eveningHour: Int {
        get { UserDefaults.standard.object(forKey: "reminderHour") as? Int ?? 19 }
        set { UserDefaults.standard.set(newValue, forKey: "reminderHour") }
    }

    /// Whether macOS lets DayGlass show notifications (checked on each timer tick).
    private static var allowed = false

    static func requestPermission() {
        guard canNotify else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            Task { @MainActor in allowed = ok }
        }
    }

    private static func refreshAllowed() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let ok = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            Task { @MainActor in allowed = ok }
        }
    }

    static func post(title: String, body: String) {
        #if DEMO
        return
        #endif
        guard canNotify else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Remembers what was already sent today, so each reminder comes once.
    private static func once(_ key: String, today: Date) -> Bool {
        let d = UserDefaults.standard
        let stamp = today.timeIntervalSinceReferenceDate
        var sent = d.dictionary(forKey: "remindersSent") as? [String: Double] ?? [:]
        sent = sent.filter { $0.value == stamp }
        guard sent[key] == nil else { return false }
        sent[key] = stamp
        d.set(sent, forKey: "remindersSent")
        return true
    }

    /// Called from the store's timer (every two minutes).
    static func check(_ store: TodoStore) {
        #if DEMO
        return
        #endif
        guard enabled else { return }
        refreshAllowed()
        guard allowed else { return }   // otherwise a reminder would count as sent without showing
        let open = store.openHabits
        guard !open.isEmpty else { return }
        let now = Date()
        let cal = Calendar.current

        // A repeating task with a time: remind when it is due.
        for item in open {
            if let t = item.time, now >= t, now.timeIntervalSince(t) < 3600, once("due-\(item.id)", today: store.today) {
                post(title: "Jetzt: \(item.title)", body: pointsLine(for: [item], store))
            }
        }

        let minutes = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        let first = eveningHour * 60
        let names = open.map(\.title).joined(separator: ", ")
        if minutes >= first + 150, once("last", today: store.today) {
            post(title: "Letzte Runde für heute", body: "Noch offen: \(names). \(pointsLine(for: open, store))")
        } else if minutes >= first, minutes < first + 150, once("evening", today: store.today) {
            post(title: open.count == 1 ? "Heute noch: \(open[0].title)" : "Heute noch \(open.count) Gewohnheiten",
                 body: (open.count == 1 ? "" : "\(names). ") + pointsLine(for: open, store))
        }
    }

    private static func pointsLine(for items: [TodoItem], _ store: TodoStore) -> String {
        let r = store.rewards
        return "Dein Streak: 🔥 \(r.count ?? 0) / \(r.goal) – lass ihn nicht abreißen, bei \(r.goal) gibt es \(r.title)."
    }
}

/// Flame with the best streak in the footer (a present once one is earned); opens the streak card.
struct PointsButton: View {
    let store: TodoStore
    @State private var show = false

    var body: some View {
        let best = store.rewards.count ?? 0
        let gifts = store.rewards.pending?.count ?? 0
        Button { show = true } label: {
            HStack(spacing: 3) {
                Image(systemName: gifts > 0 ? "gift.fill" : "flame.fill")
                Text("\(gifts > 0 ? gifts : best)").monospacedDigit()
            }
            .foregroundStyle(Palette.accent)
        }
        .help(gifts > 0 ? "Geschenk einlösen" : "Serien")
        .popover(isPresented: $show, arrowEdge: .top) { RewardCard(store: store) }
    }
}

private struct RewardCard: View {
    @Bindable var store: TodoStore
    @State private var reminders = Reminders.enabled
    @State private var hour = Reminders.eveningHour

    var body: some View {
        let goal = store.rewards.goal
        let count = store.rewards.count ?? 0
        let progress = min(1, Double(count) / Double(goal))
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("🔥 \(count)")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("/").foregroundStyle(.secondary)
                TextField("", value: Binding(get: { store.rewards.goal }, set: { store.rewards.goalStreak = max(2, $0) }),
                          format: .number)
                    .textFieldStyle(.plain).frame(width: 44).monospacedDigit()
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
            }
            VStack(alignment: .leading, spacing: 6) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.08))
                        Capsule().fill(Palette.accent).frame(width: max(8, geo.size.width * progress))
                    }
                }
                .frame(height: 10)
                .animation(.spring(duration: 0.5), value: progress)
                HStack(spacing: 4) {
                    Image(systemName: "gift").foregroundStyle(Palette.accent)
                    TextField("Was gönnst du dir?", text: Binding(get: { store.rewards.goalTitle ?? "" },
                                                                 set: { store.rewards.goalTitle = $0 }))
                        .textFieldStyle(.plain)
                        .font(.system(size: 13, weight: .semibold))
                }
            }

            ForEach(store.rewards.pending ?? [], id: \.date) { _ in
                Button { withAnimation { store.redeem() } } label: {
                    Label("Einlösen: \(store.rewards.title)", systemImage: "gift.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(Palette.accentSolid)
            }

            let habits = store.allSeries.filter(store.countsForStreak)
            if habits.isEmpty {
                Text("Leg eine tägliche Aufgabe an (z. B. „Klavier üben“) – jedes Abhaken zählt zum Streak.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(habits) { s in
                        let streak = store.currentStreak(s)
                        HStack {
                            Text(s.title).font(.system(size: 12.5)).lineLimit(1)
                            Spacer()
                            Text(streak > 0 ? "🔥 \(streak)" : "–")
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .foregroundStyle(streak > 0 ? .primary : .secondary)
                        }
                    }
                }
                Text("Jede tägliche Aufgabe, die du abhakst, zählt +1. Lässt du eine an einem Tag aus, verliert der Streak die Tage dieser Aufgabe.")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack {
                Toggle("Abends erinnern", isOn: $reminders)
                    .toggleStyle(.switch).controlSize(.small)
                    .onChange(of: reminders) { _, on in Reminders.enabled = on }
                Spacer()
                Picker("", selection: $hour) {
                    ForEach(17...22, id: \.self) { Text("\($0):00").tag($0) }
                }
                .labelsHidden().fixedSize()
                .disabled(!reminders)
                .onChange(of: hour) { _, h in Reminders.eveningHour = h }
            }
            .font(.system(size: 12.5))
        }
        .padding(16)
        .frame(width: 300)
        .animation(.spring(duration: 0.4), value: store.rewards.pending?.count)
    }
}
