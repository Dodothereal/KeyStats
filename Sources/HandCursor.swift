import AppKit
import SwiftUI

/// Everything clickable shows the pointing hand. AppKit asks a view for its
/// areas again after a resize, a scroll or a change of visibility.
protocol HandCursor: NSView {
    var handAreas: [CGRect] { get }
}

extension HandCursor {
    func addHandAreas() {
        for area in handAreas {
            let visible = area.intersection(visibleRect)
            if !visible.isEmpty { addCursorRect(visible, cursor: .pointingHand) }
        }
    }
    func refreshHand() { window?.invalidateCursorRects(for: self) }
}

/// A standard button or checkbox with the same cursor.
final class HandButton: NSButton, HandCursor {
    var handAreas: [CGRect] { isEnabled ? [bounds] : [] }
    override var isEnabled: Bool { didSet { if isEnabled != oldValue { refreshHand() } } }
    override func resetCursorRects() { addHandAreas() }
}

extension View {
    func handCursor() -> some View { pointerStyle(.link) }
}
