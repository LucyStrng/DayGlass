import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Small window that shows the bridge's current WhatsApp QR code as a crisp image and closes
/// itself once the phone is linked.
@MainActor
final class PairingWindow: NSObject, NSWindowDelegate {
    static let shared = PairingWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 380, height: 560),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered, defer: false
            )
            w.title = "WhatsApp koppeln"
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.delegate = self
            w.contentView = NSHostingView(rootView: PairingView { [weak self] in self?.close() })
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        WhatsAppBridge.shared.endPairing()
    }
}

struct PairingView: View {
    let close: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let state = WhatsAppBridge.shared.pairingState()
            VStack(spacing: 18) {
                Text("WhatsApp koppeln")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .padding(.top, 18)

                ZStack {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(.white)
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.08)))
                    if state.paired {
                        VStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 64))
                                .foregroundStyle(.green)
                            Text("Gekoppelt")
                                .font(.system(size: 17, weight: .semibold, design: .rounded))
                                .foregroundStyle(.black)
                        }
                    } else if let qr = state.qr, !state.expired, let image = qrImage(qr) {
                        Image(nsImage: image)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .padding(16)
                    } else if state.expired {
                        Text("Code abgelaufen")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.black.opacity(0.6))
                    } else {
                        ProgressView().controlSize(.large)
                    }
                }
                .frame(width: 300, height: 300)

                Group {
                    if state.paired {
                        Text("DayGlass liest ab jetzt deine WhatsApp-Direktnachrichten.")
                    } else {
                        Text("Am Handy: WhatsApp › Einstellungen › Verknüpfte Geräte › Gerät hinzufügen – dann diesen Code scannen.")
                    }
                }
                .font(.system(size: 12.5))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(width: 300)

                HStack {
                    if state.expired && !state.paired {
                        Button("Neuen Code") { WhatsAppBridge.shared.startPairing() }
                    }
                    Spacer()
                    Button(state.paired ? "Fertig" : "Abbrechen", action: close)
                        .keyboardShortcut(state.paired ? .defaultAction : .cancelAction)
                }
                .frame(width: 300)
                .padding(.bottom, 18)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func qrImage(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: output.extent.width, height: output.extent.height))
    }
}
