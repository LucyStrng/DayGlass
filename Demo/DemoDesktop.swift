#if DEMO
import AppKit
import SwiftUI

/// A made-up Mac desktop (wallpaper, menu bar, Dock): shows the widget where it lives in real life.
struct DemoDesktop: View {
    let scene = DemoScene.shared
    private let apps = ["/System/Library/CoreServices/Finder.app", "/System/Applications/Calendar.app", "/System/Applications/Mail.app",
                        "/System/Applications/Notes.app", "/System/Applications/Music.app", "/System/Applications/Photos.app",
                        "/System/Applications/System Settings.app"]
    /// The wallpaper this Mac ships with (not part of this repository).
    private let wallpaper = NSImage(contentsOfFile: "/System/Library/CoreServices/DefaultDesktop.heic")
    static let screen = CGRect(x: 130, y: 34, width: 1020, height: 610)   // top-left coordinates

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            // Lid
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .fill(.black)
                .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).stroke(Color(white: 0.42), lineWidth: 2))
                .frame(width: 1044, height: 640)
                .offset(x: 118, y: 20)
                .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
            desktop
                .frame(width: Self.screen.width, height: Self.screen.height)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .offset(x: Self.screen.minX, y: Self.screen.minY)
            // Notch
            UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10)
                .fill(.black).frame(width: 150, height: 24).offset(x: 565, y: 33)
            // Base
            UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 22, bottomTrailingRadius: 22, topTrailingRadius: 4)
                .fill(LinearGradient(colors: [Color(white: 0.80), Color(white: 0.58), Color(white: 0.32)], startPoint: .top, endPoint: .bottom))
                .frame(width: 1190, height: 26)
                .overlay(alignment: .top) {
                    UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10)
                        .fill(Color(white: 0.45)).frame(width: 170, height: 10)
                }
                .offset(x: 45, y: 658)
        }
        .opacity(scene.desktop ? 1 : 0)
        .scaleEffect(scene.desktop ? 1 : 1.08)
        .environment(\.colorScheme, .dark)
    }

    private var desktop: some View {
        ZStack {
            if let wallpaper {
                Image(nsImage: wallpaper).resizable().scaledToFill()
                    .frame(width: Self.screen.width, height: Self.screen.height)
            } else {
                LinearGradient(colors: [.indigo, .purple, .orange], startPoint: .top, endPoint: .bottom)
            }
            VStack(spacing: 0) {
                HStack(spacing: 16) {
                    Image(systemName: "apple.logo")
                    Text("Finder").bold()
                    Text("Ablage"); Text("Bearbeiten"); Text("Darstellung")
                    Spacer()
                    HStack(spacing: 4) {
                        Image(systemName: "checklist")
                        Text("\(TodoStore.shared.openCount)")
                    }
                    Image(systemName: "wifi")
                    Image(systemName: "battery.75percent")
                    Text("9:41")
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 18).frame(height: 26)
                Spacer()
                HStack(spacing: 10) {
                    ForEach(apps, id: \.self) { Image(nsImage: NSWorkspace.shared.icon(forFile: $0)).resizable().frame(width: 42, height: 42) }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white.opacity(0.22)))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(.white.opacity(0.25)))
                .padding(.bottom, 8)
            }
        }
    }
}

/// What arrives during the day: a mail, a chat message, a line in a note, each flying into the list.
struct DemoCard: Identifiable {
    let id: String, app: String, symbol: String, color: Color, from: String, text: String
    var shown = false, gone = false
    static let all = [
        DemoCard(id: "mail", app: "Mail", symbol: "envelope.fill", color: .blue, from: "Stadtbibliothek",
                 text: "Bitte geben Sie das Buch bis Freitag zurück."),
        DemoCard(id: "whatsapp", app: "WhatsApp", symbol: "message.fill", color: .green, from: "Jonas",
                 text: "Filmabend am Samstag? Passt dir 20 Uhr?"),
        DemoCard(id: "note", app: "Notizen", symbol: "note.text", color: .orange, from: "Notiz „Meine To-dos“",
                 text: "Geschenk für Mama besorgen"),
    ]
}

struct DemoCards: View {
    let cards: [DemoCard]
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(cards.enumerated()), id: \.element.id) { index, c in
                HStack(spacing: 14) {
                    Image(systemName: c.symbol)
                        .font(.system(size: 21, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(c.color.gradient))
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(c.from).font(.system(size: 15, weight: .bold))
                            Spacer()
                            Text(c.app).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.55))
                        }
                        Text(c.text).font(.system(size: 15)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                    }
                }
                .foregroundStyle(.white)
                .padding(14)
                .frame(width: 490)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.white.opacity(0.13)))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(.white.opacity(0.18)))
                .scaleEffect(c.gone ? 0.55 : c.shown ? 1 : 0.9)
                .opacity(c.gone ? 0 : c.shown ? 1 : 0)
                .offset(x: c.gone ? 620 : c.shown ? 0 : -40, y: c.gone ? -120 - 20 * Double(index) : 0)
            }
        }
        .padding(.top, 10)
    }
}
#endif
