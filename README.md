# DayGlass

A small to-do list for macOS that fills itself. It pulls tasks from your calendar, mail, WhatsApp
and one Apple note, and sits as a Liquid Glass widget on your desktop and in the menu bar.

![DayGlass demo](docs/demo.gif)

[Watch in full quality](docs/dayglass-demo.mp4). The demo uses made-up tasks.

## Where tasks come from

| Source | What happens |
|---|---|
| **Calendar** | Today's appointments, every morning |
| **Apple Mail** | Claude reads new mail and picks what really needs you. Newsletters and notifications are skipped |
| **WhatsApp** | Unanswered questions become tasks, plans land on their day, answering ticks them off |
| **One Apple note** | Type a line on your iPhone ("dentist 16:30 Uhr") and it shows up as a task, with date and time |

## What else it does

- Dates, from–to times and repeats (daily, weekdays, weekly …), changeable later for every task
- Day, week and month view: what is planned, habits still to come and your appointments.
  Each day is tinted from green (free) to red (packed) by its open tasks and appointments
- 🔥 Streaks for daily habits: switch a daily task to *Als Streak zählen*, every check-off adds one,
  and at 100 in a row you've earned the present you named. A reminder comes in the evening
- 📱 On your iPhone: the list is mirrored into a "DayGlass" list in Reminders (app and widget).
  Checking off works both ways, and reminders you add there become tasks
- Details with notes, links and PDFs. Matching attachments are found automatically
- ✨ hands a task to Claude, ✉️ drafts the reply in Mail. **Nothing is ever sent for you**
- Colours, pins, drag to reorder; open tasks roll over to the next day
- ✕ deletes once, *holding* ✕ deletes a repeating task for good (undo in the ⋯ menu)

## Install

You need **macOS 26 on Apple silicon** and the Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/LucyStrng/DayGlass.git
cd DayGlass
./build.sh
```

That builds the app, puts it in `/Applications` and starts it. A setup window walks you through
the rest: calendar, the iPhone note (it creates it for you), the Reminders list for your iPhone,
mail, Claude Code and WhatsApp. Every
step is optional, and no calendar, note, mail or chat is read before you switch it on. The interface is in German.

Just curious? `./demo.sh` runs it with made-up tasks, without permissions.

### Optional

| For | Do this |
|---|---|
| iPhone | Sign in to iCloud on both devices; the list shows up in Reminders as "DayGlass" |
| Notes | The note is called `TODO Integration`; sign in to iCloud to use it from your iPhone |
| Mail | Your account has to be set up in Apple Mail, webmail alone is not enough |
| Mail and WhatsApp tasks, drafts, attachments | Install [Claude Code](https://claude.com/claude-code) and sign in. Without it, only flagged mails are added |
| WhatsApp | `brew install go`, run `./scripts/install-whatsapp.sh`, then ⋯ › WhatsApp › *Mit dem Handy koppeln* |

## Privacy

There is no server. Tasks live in `~/Library/Application Support/DayGlass` on your Mac. To find tasks,
the text of relevant mails and WhatsApp direct chats goes to Claude through *your own* account, along
with task titles and PDF file names. Leave out Claude Code and none of that happens; switch WhatsApp
off under ⋯ › WhatsApp.

The WhatsApp bridge is the unofficial [whatsapp-mcp](https://github.com/verygoodplugins/whatsapp-mcp).
It is not affiliated with WhatsApp, so use it at your own risk.

## Code

SwiftUI and AppKit, no dependencies, one `swiftc` call. Importers are in `Importers.swift`,
`NoteSync.swift` and `WhatsAppSync.swift`, the list is in `TodoPanelView.swift`, streaks in
`Rewards.swift` and the iPhone mirror in `PhoneSync.swift`.

MIT License
