import SwiftUI
import AppKit

struct ScreenView: NSViewRepresentable {
    var image: CGImage?
    var onPointer: (Int, Int, UInt8) -> Void
    var onKey: (UInt32, Bool) -> Void

    func makeNSView(context: Context) -> ScreenNSView {
        let view = ScreenNSView()
        view.onPointer = onPointer
        view.onKey = onKey
        return view
    }

    func updateNSView(_ nsView: ScreenNSView, context: Context) {
        nsView.image = image
    }
}

final class ScreenNSView: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }
    var onPointer: ((Int, Int, UInt8) -> Void)?
    var onKey: ((UInt32, Bool) -> Void)?

    private var trackingArea: NSTrackingArea?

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
        context.interpolationQuality = .low
        context.draw(image, in: rect)
    }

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
        pointer(event, buttons: 1)
    }
    override func mouseDragged(with event: NSEvent) { pointer(event, buttons: 1) }
    override func mouseUp(with event: NSEvent) { pointer(event, buttons: 0) }
    override func mouseMoved(with event: NSEvent) { pointer(event, buttons: 0) }
    override func rightMouseDown(with event: NSEvent) { pointer(event, buttons: 2) }
    override func rightMouseUp(with event: NSEvent) { pointer(event, buttons: 0) }
    override func otherMouseDown(with event: NSEvent) { pointer(event, buttons: 4) }
    override func otherMouseUp(with event: NSEvent) { pointer(event, buttons: 0) }

    private func pointer(_ event: NSEvent, buttons: UInt8) {
        guard let (x, y) = imagePoint(from: event) else { return }
        onPointer?(x, y, buttons)
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        if !handle(event, down: true) { super.keyDown(with: event) }
    }
    override func keyUp(with event: NSEvent) {
        if !handle(event, down: false) { super.keyUp(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Forward Command-shortcuts to the guest instead of the menu bar.
        if event.modifierFlags.contains(.command), handle(event, down: true) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        guard let keysym = KeyMap.keysym(for: event) else {
            super.flagsChanged(with: event); return
        }
        let down = isModifierDown(event)
        onKey?(keysym, down)
    }

    private func handle(_ event: NSEvent, down: Bool) -> Bool {
        guard let keysym = KeyMap.keysym(for: event) else { return false }
        onKey?(keysym, down)
        return true
    }

    private func isModifierDown(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 0x38, 0x3c: return event.modifierFlags.contains(.shift)
        case 0x3b, 0x3e: return event.modifierFlags.contains(.control)
        case 0x3a, 0x3d: return event.modifierFlags.contains(.option)
        case 0x36, 0x37: return event.modifierFlags.contains(.command)
        case 0x39: return event.modifierFlags.contains(.capsLock)
        default: return false
        }
    }
}
