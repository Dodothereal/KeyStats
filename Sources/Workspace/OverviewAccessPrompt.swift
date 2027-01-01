import AppKit
import SwiftUI

/// Query the signed menu app, which owns Accessibility. The dashboard's
/// own trust flag would describe the wrong executable.
@MainActor
final class OverviewAccessPrompt: NSObject, NSWindowDelegate {
    private var presented = false
    private(set) var sheet: NSPanel?
    var send: (UInt8) -> Void = { Channel.shared.sendByte($0) }

    func update(trusted: Bool, in window: NSWindow, opening: Bool) {
        if trusted { presented = true; dismiss(); return }
        guard opening, !presented, window.isVisible, window.attachedSheet == nil else { return }
        presented = true
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 440, height: 314),
                            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        // Otherwise macOS refuses to close the dashboard with its menu process.
        panel.preventsApplicationTerminationWhenModal = false
        let content = NSHostingView(rootView: AccessWelcome(allow: { [weak self] in
            self?.send(PadCommand.showControls.rawValue)
            self?.send(PadCommand.requestAccess.rawValue)
            self?.send(PadCommand.hideControls.rawValue)
        }, later: { [weak self] in self?.dismiss() }))
        content.sizingOptions = []
        panel.contentView = content
        sheet = panel
        window.beginSheet(panel)
        send(PadCommand.checkAccess.rawValue)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if sheet != nil { send(PadCommand.checkAccess.rawValue) }
    }

    func dismiss() {
        guard let panel = sheet else { return }
        sheet = nil
        panel.sheetParent?.endSheet(panel)
        panel.orderOut(nil)
    }
}

private struct AccessWelcome: View {
    var allow: () -> Void
    var later: () -> Void
    @State private var waiting = false
    /// macOS 27 renamed the list.
    private static let pane = if #available(macOS 27, *) { "Device Control and Data Access" } else { "Accessibility" }
    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(LinearGradient(colors: [.white.opacity(0.17), .white.opacity(0.045)],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.18)))
                    .frame(width: 84, height: 56)
                Image(systemName: "hand.point.up.left").font(.system(size: 26, weight: .light))
                HStack { Capsule().frame(width: 2.5, height: 25); Spacer(); Capsule().frame(width: 2.5, height: 25) }
                    .frame(width: 72)
            }.padding(.bottom, 18)
            Text(waiting ? "Enable Key Stats in Settings" : "Allow Accessibility")
                .font(Font(PlyArt.nsFont(size: 22, axis: 610))).tracking(-0.55)
            Text(waiting ? "Turn on Key Stats under Privacy & Security → \(Self.pane). This window closes by itself a few seconds later." :
                    "Let Key Stats arrange windows, control the Dock and send shortcuts. Statistics, edge slides and the steady cursor work without this permission.")
                .multilineTextAlignment(.center).lineSpacing(3)
                .foregroundStyle(.white.opacity(0.72)).frame(width: 354, height: 80)
            Button { waiting = true; allow() } label: {
                Text(waiting ? "Open System Settings" : "Allow Accessibility")
                    .font(Font(PlyArt.nsFont(size: 14, axis: 565)))
                    .foregroundStyle(.black).frame(width: 252, height: 36)
                    .background(.white, in: RoundedRectangle(cornerRadius: 9))
            }.buttonStyle(.plain).handCursor().keyboardShortcut(.defaultAction)
            Button("Not now", action: later).buttonStyle(.plain).handCursor().keyboardShortcut(.cancelAction)
                .foregroundStyle(.white.opacity(0.72)).padding(.top, 13)
        }
        .font(Font(PlyArt.nsFont(size: 13.5, axis: 440)))
        .foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: PlyArt.grayNS(24)))
    }
}
