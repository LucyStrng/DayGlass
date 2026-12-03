import Foundation

/// Reads the Apple Notes note "TODO Integration" (synced via iCloud, so lines typed on the phone show up)
/// and turns every line into a task. Dates and times written in the line are recognised.
enum NoteSync {
    #if DEMO
    static let noteName = "Meine To-dos"
    #else
    static let noteName = "TODO Integration"
    #endif

    struct Line {
        /// Normalised original line, used as the stable key against duplicates.
        let key: String
        let title: String
        let day: Date?
        let time: Date?
    }

    /// Finds the note in all folders but the trash: a deleted note with the same name would win otherwise.
    private static let findNote = """
    on findNote(wanted)
        tell application "Notes"
            repeat with f in folders
                if (name of f) is not in {"Recently Deleted", "Zuletzt gelöscht"} then
                    set found to (notes of f whose name is wanted)
                    if (count of found) > 0 then return item 1 of found
                end if
            end repeat
        end tell
        return missing value
    end findNote

    """

    private static let script = findNote + """
    on run argv
        set n to findNote(item 1 of argv)
        if n is missing value then return (ASCII character 31) & "missing"
        tell application "Notes" to return plaintext of n
    end run
    """

    /// Creates the note (in iCloud if there is such an account) unless it exists, and opens it.
    private static let createScript = findNote + """
    on run argv
        set n to findNote(item 1 of argv)
        tell application "Notes"
            if n is missing value then
                set b to "<h1>" & (item 1 of argv) & "</h1>"
                if exists account "iCloud" then
                    set n to make new note at (default folder of account "iCloud") with properties {body:b}
                else
                    set n to make new note with properties {body:b}
                end if
            end if
            show n
            activate
        end tell
    end run
    """

    static func createNote() async throws {
        _ = try await Shell.run("/usr/bin/osascript", ["-e", createScript, noteName], timeout: 120)
    }

    static func readLines(today: Date) async throws -> [Line] {
        let text = try await Shell.run("/usr/bin/osascript", ["-e", script, noteName], timeout: 60)
        if text.hasPrefix("\u{1F}missing") {
            throw ImportError(message: "„\(noteName)“ fehlt – unter ⋯ › Einrichtung anlegen")
        }
        var rows = text.components(separatedBy: .newlines)
        // The first line of a note is its title.
        if let first = rows.first, first.trimmingCharacters(in: .whitespaces).lowercased() == noteName.lowercased() {
            rows.removeFirst()
        }
        var seen = Set<String>()
        return rows.compactMap { parse($0, today: today) }.filter { seen.insert($0.key).inserted }
    }

    // MARK: - Parsing

    static func parse(_ raw: String, today: Date, calendar cal: Calendar = .current) -> Line? {
        // Strip list bullets / checkboxes / numbering.
        var line = raw.replacingOccurrences(of: #"^\s*([-•*◦▪︎☐☑✓✔]|\d+[.)])\s*"#, with: "", options: .regularExpression)
        line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.count >= 2 else { return nil }
        let key = line.lowercased().replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)

        var title = line
        var day: Date?
        var hour: Int?
        var minute = 0

        func cut(_ pattern: String) -> [String]? {
            guard let r = title.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
            let match = String(title[r])
            title.removeSubrange(r)
            let re = try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            guard let m = re.firstMatch(in: match, range: NSRange(match.startIndex..., in: match)) else { return [] }
            return (0..<m.numberOfRanges).map { i in
                Range(m.range(at: i), in: match).map { String(match[$0]) } ?? ""
            }
        }

        // Date: 30.11. / 30.11 / 30.11.2026 / 30.11.26
        if let g = cut(#"\b(0?[1-9]|[12]\d|3[01])\.(0?[1-9]|1[0-2])(?:\.(\d{4}|\d{2}))?\.?(?![\d:])(?!\s*uhr)"#), g.count >= 3,
           let d = Int(g[1]), let m = Int(g[2]), (1...31).contains(d), (1...12).contains(m) {
            var year = cal.component(.year, from: today)
            if g.count > 3, let y = Int(g[3]) { year = y < 100 ? 2000 + y : y }
            if var date = cal.date(from: DateComponents(year: year, month: m, day: d)) {
                // No year and more than a month in the past: it means next year.
                if g.count <= 3 || g[3].isEmpty,
                   date < cal.date(byAdding: .day, value: -30, to: today)! {
                    date = cal.date(byAdding: .year, value: 1, to: date)!
                }
                day = date
            }
        }

        // Relative days.
        if day == nil {
            for (word, offset) in [("übermorgen", 2), ("uebermorgen", 2), ("morgen", 1), ("heute", 0)] {
                if cut(#"\b"# + word + #"\b"#) != nil {
                    day = cal.date(byAdding: .day, value: offset, to: today)
                    break
                }
            }
        }

        // Weekdays: full names, or abbreviations with a dot ("Mo.") so words like "so" stay untouched.
        if day == nil {
            let names: [(String, Int)] = [
                ("montag", 2), ("dienstag", 3), ("mittwoch", 4), ("donnerstag", 5),
                ("freitag", 6), ("samstag", 7), ("sonnabend", 7), ("sonntag", 1),
                ("mo\\.", 2), ("di\\.", 3), ("mi\\.", 4), ("do\\.", 5), ("fr\\.", 6), ("sa\\.", 7), ("so\\.", 1),
            ]
            for (name, weekday) in names {
                if cut(#"\b(?:am\s+|nächsten\s+|naechsten\s+)?"# + name + (name.hasSuffix(".") ? "" : #"\b"#)) != nil {
                    let current = cal.component(.weekday, from: today)
                    let ahead = (weekday - current + 7) % 7
                    day = cal.date(byAdding: .day, value: ahead, to: today)
                    break
                }
            }
        }

        // Time: 14:00 / 14.30 Uhr / 14 Uhr / um 9
        if let g = cut(#"\b(?:um\s+|ab\s+)?(\d{1,2})[:.](\d{2})\s*(?:uhr)?\b"#), g.count >= 3,
           let h = Int(g[1]), let m = Int(g[2]), h < 24, m < 60 {
            hour = h; minute = m
        } else if let g = cut(#"\b(?:um\s+|ab\s+)?(\d{1,2})\s*uhr\b"#), g.count >= 2, let h = Int(g[1]), h < 24 {
            hour = h
        }

        // Tidy the title: leftover "am"/"um"/"bis", empty brackets, double spaces, trailing punctuation.
        title = title
            .replacingOccurrences(of: #"\(\s*\)|\[\s*\]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\b(am|um|bis|ab|an)\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",;:-–")))
        if title.isEmpty { title = line }

        let start = (day ?? today).startOfDay
        let time = hour.flatMap { cal.date(bySettingHour: $0, minute: minute, second: 0, of: start) }
        return Line(key: key, title: title, day: day.map { $0.startOfDay }, time: time)
    }
}
