import AppKit

/// The shapes, the pen's colours and line widths, followed by `tools` (Undo and Save). It takes
/// the filmstrip's place while drawing, and remembers the shape and pen picked last.
final class MarkupBar: NSView {
    private(set) var color: MarkColor
    private(set) var width: MarkWidth
    private(set) var shape: MarkShape
    /// The user picked a shape, a colour or a width.
    var onChange: (() -> Void)?

    private var swatches: [Pick] = []
    private var widths: [Pick] = []
    private var shapes: [Pick] = []
    private static let colorKey = "MarkColor", widthKey = "MarkWidth", shapeKey = "MarkShape"

    init(tools: [NSView]) {
        let defaults = UserDefaults.standard
        color = MarkColor.palette.first { $0.name == defaults.string(forKey: Self.colorKey) } ?? MarkColor.palette[0]
        width = MarkWidth(rawValue: defaults.integer(forKey: Self.widthKey)) ?? .medium
        shape = defaults.string(forKey: Self.shapeKey).flatMap(MarkShape.init(rawValue:)) ?? .ellipse
        super.init(frame: .zero)
        shapes = MarkShape.allCases.map { s in
            Pick(size: NSSize(width: 32, height: 32), tip: s.name, action: { [unowned self] in
                self.shape = s
                self.picked()
            }, draw: { pick, rect in Self.drawShape(s, in: rect, selected: pick.isSelected) })
        }
        swatches = MarkColor.palette.map { c in
            Pick(size: NSSize(width: 26, height: 32), tip: c.name, action: { [unowned self] in
                self.color = c
                self.picked()
            }, draw: { pick, rect in Self.drawSwatch(c, in: rect, selected: pick.isSelected) })
        }
        widths = MarkWidth.allCases.map { w in
            Pick(size: NSSize(width: 36, height: 32), tip: w.name, action: { [unowned self] in
                self.width = w
                self.picked()
            }, draw: { pick, rect in
                Self.drawWidth(w, in: rect, selected: pick.isSelected, scale: pick.window?.backingScaleFactor ?? 2)
            })
        }
        let stack = NSStackView(views: shapes + [Self.gap()] + swatches + [Self.gap()] + widths + [Self.gap()] + tools)
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        update()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func picked() {
        UserDefaults.standard.set(color.name, forKey: Self.colorKey)
        UserDefaults.standard.set(width.rawValue, forKey: Self.widthKey)
        UserDefaults.standard.set(shape.rawValue, forKey: Self.shapeKey)
        update()
        onChange?()
    }

    private func update() {
        for (pick, c) in zip(swatches, MarkColor.palette) { pick.isSelected = c == color }
        for (pick, w) in zip(widths, MarkWidth.allCases) { pick.isSelected = w == width }
        for (pick, s) in zip(shapes, MarkShape.allCases) { pick.isSelected = s == shape }
    }

    private static func gap() -> NSView {
        let v = NSView()
        v.widthAnchor.constraint(equalToConstant: 14).isActive = true
        return v
    }

    /// A dot in the middle of `rect`, which is taller than it so that it is easy to click.
    private static func drawSwatch(_ color: MarkColor, in rect: NSRect, selected: Bool) {
        let side = min(rect.width, rect.height)
        let square = NSRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
        if selected {
            let ring = NSBezierPath(ovalIn: square.insetBy(dx: 2, dy: 2))
            ring.lineWidth = 2
            NSColor.white.setStroke()
            ring.stroke()
        }
        let dot = NSBezierPath(ovalIn: square.insetBy(dx: 5.5, dy: 5.5))
        color.nsColor.setFill()
        dot.fill()
        // An edge keeps the dark colours visible on the dimmed desktop.
        dot.lineWidth = 1
        NSColor(white: 1, alpha: 0.45).setStroke()
        dot.stroke()
    }

    /// A small drawing of the shape, shaded when it is the one in use.
    private static func drawShape(_ shape: MarkShape, in rect: NSRect, selected: Bool) {
        if selected {
            NSColor(white: 1, alpha: 0.22).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 2, dy: 4), xRadius: 5, yRadius: 5).fill()
        }
        let box = NSRect(x: rect.midX - 9, y: rect.midY - 7, width: 18, height: 14)
        // Linear shapes point up and to the right, as they turn to point anywhere.
        let mark = Mark(shape: shape, start: shape.isLinear ? NSPoint(x: box.minX, y: box.minY - 1) : box.origin,
                        end: shape.isLinear ? NSPoint(x: box.maxX, y: box.maxY + 1) : NSPoint(x: box.maxX, y: box.maxY),
                        color: MarkColor("White", 0xFFFFFF), lineWidth: 1.5, unit: 0.2)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        mark.draw(in: ctx)
    }

    /// A line as thick as the pen draws it on screen, on whole pixels.
    private static func drawWidth(_ width: MarkWidth, in rect: NSRect, selected: Bool, scale: CGFloat) {
        if selected {
            NSColor(white: 1, alpha: 0.22).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 4), xRadius: 5, yRadius: 5).fill()
        }
        let thickness = CGFloat(width.rawValue) / scale
        let y = ((rect.midY - thickness / 2) * scale).rounded() / scale
        NSColor.white.setFill()
        NSRect(x: rect.minX + 8, y: y, width: rect.width - 16, height: thickness).fill()
    }
}

/// A colour or a width to pick, drawn by `draw`; the one in use is ringed or shaded.
private final class Pick: NSView {
    var isSelected = false {
        didSet {
            if isSelected != oldValue { needsDisplay = true }
            setAccessibilitySelected(isSelected)
        }
    }
    private let size: NSSize
    private let action: () -> Void
    private let drawing: (Pick, NSRect) -> Void

    init(size: NSSize, tip: String, action: @escaping () -> Void, draw: @escaping (Pick, NSRect) -> Void) {
        self.size = size
        self.action = action
        drawing = draw
        super.init(frame: NSRect(origin: .zero, size: size))
        toolTip = tip
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(tip)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { size }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) { drawing(self, bounds) }
    override func mouseDown(with event: NSEvent) { action() }
    override func accessibilityPerformPress() -> Bool {
        action()
        return true
    }
}
