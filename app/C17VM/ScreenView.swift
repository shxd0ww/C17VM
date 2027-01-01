import SwiftUI
import AppKit

/// Shows the guest framebuffer at the phone's aspect ratio (no stretching) and
/// turns mouse and keyboard events into adb input at guest pixel coordinates.
struct ScreenView: NSViewRepresentable {
    var image: CGImage?
    var onTap: (Int, Int) -> Void
    var onSwipe: ((Int, Int), (Int, Int)) -> Void
    var onKeyEvent: (Int) -> Void
    var onText: (String) -> Void

    func makeNSView(context: Context) -> ScreenNSView {
        let view = ScreenNSView()
        view.onTap = onTap
        view.onSwipe = onSwipe
        view.onKeyEvent = onKeyEvent
        view.onText = onText
        return view
    }

    func updateNSView(_ nsView: ScreenNSView, context: Context) {
        nsView.onTap = onTap
        nsView.onSwipe = onSwipe
        nsView.onKeyEvent = onKeyEvent
        nsView.onText = onText
        nsView.image = image
    }
}

final class ScreenNSView: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }
    var onTap: ((Int, Int) -> Void)?
    var onSwipe: (((Int, Int), (Int, Int)) -> Void)?
    var onKeyEvent: ((Int) -> Void)?
    var onText: ((String) -> Void)?

    private var trackingArea: NSTrackingArea?
    private var dragOrigin: (Int, Int)?

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.activeInKeyWindow, .mouseMoved, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        dirtyRect.fill()
        guard let image, let context = NSGraphicsContext.current?.cgContext else { return }
        let rect = aspectFitRect(for: image)
        context.interpolationQuality = .high
        context.draw(image, in: rect)
    }

    /// The screen keeps the panel's shape; the window is letterboxed instead of
    /// stretched.
    private func aspectFitRect(for image: CGImage) -> NSRect {
        let imageSize = NSSize(width: image.width, height: image.height)
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return bounds
        }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let size = NSSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return NSRect(x: (bounds.width - size.width) / 2,
                      y: (bounds.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    private func imagePoint(from event: NSEvent) -> (Int, Int)? {
        guard let image else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        let rect = aspectFitRect(for: image)
        guard rect.contains(point), rect.width > 0, rect.height > 0 else { return nil }
        let nx = (point.x - rect.minX) / rect.width
        let ny = (point.y - rect.minY) / rect.height
        let x = Int(nx * CGFloat(image.width))
        let y = Int((1 - ny) * CGFloat(image.height))
        return (max(0, min(image.width - 1, x)), max(0, min(image.height - 1, y)))
    }

    // MARK: - Pointer

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        dragOrigin = imagePoint(from: event)
    }

    override func mouseDragged(with event: NSEvent) { }

    override func mouseUp(with event: NSEvent) {
        guard let start = dragOrigin, let end = imagePoint(from: event) else {
            dragOrigin = nil
            return
        }
        dragOrigin = nil
        let distance = hypot(Double(end.0 - start.0), Double(end.1 - start.1))
        if distance < 8 {
            onTap?(end.0, end.1)
        } else {
            onSwipe?(start, end)
        }
    }

    override func rightMouseUp(with event: NSEvent) {
        onKeyEvent?(4)   // Android BACK
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        if let code = KeyMap.androidKeyCode(for: event) {
            onKeyEvent?(code)
            return
        }
        if let text = event.characters, !text.isEmpty,
           text.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 127 }) {
            onText?(text)
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Command shortcuts that reach the guest; everything else stays in the
        // menu bar so Copy/Paste in the app keeps working.
        if event.modifierFlags.contains(.command), let code = KeyMap.androidKeyCode(for: event) {
            onKeyEvent?(code)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

enum KeyMap {
    /// Hardware key codes that have no printable character.
    static func androidKeyCode(for event: NSEvent) -> Int? {
        switch event.keyCode {
        case 36, 76: return 66        // Return, keypad Enter
        case 48: return 61            // Tab
        case 49: return 62            // Space
        case 51: return 67            // Delete
        case 53: return 4             // Escape → Back
        case 115: return 3            // Home
        case 116: return 92           // Page Up
        case 117: return 112          // Forward Delete
        case 119: return 123          // End
        case 121: return 93           // Page Down
        case 126: return 19           // Up
        case 125: return 20           // Down
        case 123: return 21           // Left
        case 124: return 22           // Right
        default: return nil
        }
    }
}
