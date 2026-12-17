import AppKit

/// 全ディスプレイに半透明の幕をかけ、ドラッグで範囲を選ばせる。
/// 結果はスクリーンと、そのスクリーン内の矩形（左下原点・ポイント）。Esc／右クリックで取り消し。
@MainActor
final class RegionPicker {
    private var windows: [NSWindow] = []
    private var previous: NSRunningApplication?
    private let completion: ((NSScreen, CGRect)?) -> Void

    init(completion: @escaping ((NSScreen, CGRect)?) -> Void) {
        self.completion = completion
    }

    func show() {
        previous = NSWorkspace.shared.frontmostApplication
        for screen in NSScreen.screens {
            let window = KeyableWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.onDone = { [weak self] rect in
                self?.finish(rect.map { (screen, $0) })
            }
            window.contentView = view
            window.setFrame(screen.frame, display: true)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(view)
            windows.append(window)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func finish(_ result: (NSScreen, CGRect)?) {
        guard !windows.isEmpty else { return }
        windows.forEach { $0.orderOut(nil) }
        windows = []
        previous?.activate(options: [])
        completion(result)
    }
}

final class KeyableWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class SelectionView: NSView {
    var onDone: ((CGRect?) -> Void)?
    private var origin: NSPoint?
    private var selection: NSRect = .zero

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()
        guard selection.width > 0, selection.height > 0 else { return }

        NSColor.clear.setFill()
        selection.fill(using: .copy)
        NSColor.white.setStroke()
        let path = NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5))
        path.lineWidth = 1
        path.stroke()

        // ピクセル寸法
        let scale = window?.backingScaleFactor ?? 2
        let text = "\(Int(selection.width * scale)) × \(Int(selection.height * scale))" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = text.size(withAttributes: attrs)
        var p = NSPoint(x: selection.maxX - size.width - 8, y: selection.minY - size.height - 10)
        if p.y < 4 { p.y = selection.minY + 6 }
        let bg = NSRect(x: p.x - 6, y: p.y - 3, width: size.width + 12, height: size.height + 6)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: bg, xRadius: 4, yRadius: 4).fill()
        text.draw(at: p, withAttributes: attrs)
    }

    override func mouseDown(with event: NSEvent) {
        origin = convert(event.locationInWindow, from: nil)
        selection = .zero
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin else { return }
        let p = convert(event.locationInWindow, from: nil)
        selection = NSRect(x: min(origin.x, p.x), y: min(origin.y, p.y),
                           width: abs(p.x - origin.x), height: abs(p.y - origin.y))
            .intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        origin = nil
        let rect = selection.integral
        if rect.width >= 16, rect.height >= 16 {
            onDone?(rect)
        } else {
            selection = .zero
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) { onDone?(nil) }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onDone?(nil) } else { super.keyDown(with: event) }
    }
}

/// 録画中の範囲を示す枠。クリックは素通しで、録画には写らない（自アプリを除外して録るため）。
@MainActor
final class RegionFrame {
    private let window: NSWindow

    init(frame: CGRect) {
        let pad: CGFloat = 3
        window = NSWindow(contentRect: frame.insetBy(dx: -pad, dy: -pad), styleMask: .borderless,
                          backing: .buffered, defer: false)
        window.level = .statusBar
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.contentView = FrameView()
    }

    func show() { window.orderFrontRegardless() }
    func close() { window.orderOut(nil) }

    private final class FrameView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor.systemRed.setStroke()
            let path = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
            path.lineWidth = 2
            path.setLineDash([6, 4], count: 2, phase: 0)
            path.stroke()
        }
    }
}
