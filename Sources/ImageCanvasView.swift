import AppKit
import QuartzCore

/// Shows one image with zoom, pan and quarter-turn rotation, and the shapes drawn on it.
/// Zoom is in image pixels per device pixel, so 1.0 is "actual size".
final class ImageCanvasView: NSView {
    /// Picasa's easing, smoothstep 3t² − 2t³. With x control points at 1/3 and 2/3 the
    /// cubic Bézier is exactly that polynomial.
    static let easing = CAMediaTimingFunction(controlPoints: 1.0 / 3, 0, 2.0 / 3, 1)

    // Timings measured from Picasa Photo Viewer at 25 fps: the photo grows out of the middle of
    // its place decelerating like an ease-out cubic over about half a second, and on close it
    // shrinks back into the middle in three to four frames. Switching photos is a plain cut.
    static let openDuration: TimeInterval = 0.5
    static let openEasing = CAMediaTimingFunction(controlPoints: 0.33, 1, 0.68, 1)
    static let closeDuration: TimeInterval = 0.15
    static let closeEasing = CAMediaTimingFunction(controlPoints: 0.32, 0, 0.67, 0)

    var onKeyDown: ((NSEvent) -> Bool)?
    var onClick: ((_ insideImage: Bool) -> Void)?
    var onSwipe: ((_ direction: Int) -> Void)?
    var onViewChange: (() -> Void)?
    /// The marks have been changed: one was drawn, moved, resized or deleted.
    var onMarksChange: (([Mark]) -> Void)?

    /// Space kept free for the surrounding chrome when fitting the image.
    var reservedInsets = NSEdgeInsets() { didSet { relayout(animated: true) } }

    /// The shapes on the photo.
    var marks: [Mark] = [] {
        didSet {
            if let i = selection, i >= marks.count { selection = nil }
            updateMarkLayers()
        }
    }
    /// Dragging draws a shape, or moves or resizes one, instead of panning, unless Space is held.
    var isMarking = false {
        didSet {
            cancelMark()
            selection = nil
            window?.invalidateCursorRects(for: self)
        }
    }
    var markShape = MarkShape.ellipse
    var markColor = MarkColor.palette[0]
    /// In screen pixels.
    var markWidth: CGFloat = 3

    private let imageLayer = CALayer()
    /// Holds the marks over the photo, in its upright pixels scaled to the screen, and clips them to it.
    private let marksLayer = CALayer()
    private var markLayers: [CAShapeLayer] = []
    private let draftLayer = CAShapeLayer()
    /// The squares on the selected mark that resize it.
    private let handlesLayer = CAShapeLayer()
    /// Side of a handle, in points.
    private static let handleSize: CGFloat = 8

    /// A handle of a mark: either end of a linear one, or a corner or side of a box, given by
    /// which way it lies from the middle.
    private enum Handle: Equatable {
        case start, end
        case box(x: Int, y: Int)
    }

    /// What the drag under way does: draws a new mark from a point on the photo, moves mark `i`
    /// from where it was grabbed, or resizes it by a handle.
    private enum Edit {
        case draw(from: CGPoint)
        case move(Int, from: CGPoint)
        case resize(Int, Handle)
    }

    private var edit: Edit?
    /// The mark being drawn, or the one being moved or resized as it is now.
    private var draft: Mark?
    /// Where the drag is in the view.
    private var dragPoint: CGPoint?
    /// The mark that can be moved, resized or deleted; it shows its handles.
    private var selection: Int? {
        didSet { if selection != oldValue { redrawMarks() } }
    }
    private var hoverArea: NSTrackingArea?
    /// Upright size of the full photo, in pixels.
    private(set) var pixelSize: CGSize = .zero
    /// EXIF orientation of the pixels on the layer; the layer transform turns them upright.
    private var contentsOrientation = 1
    private var turns = 0
    private(set) var zoom: CGFloat = 1
    private(set) var isFit = true
    private var pan: CGPoint = .zero
    /// The next photo to arrive grows in (the viewer is opening).
    private var opening = false
    /// How small the photo is when it starts growing and when it finishes shrinking.
    private static let collapsedScale: CGFloat = 0.03

    private var didDrag = false
    /// Space is held: with the pen on, dragging pans the photo as it does without the pen.
    private var spaceHeld = false {
        didSet {
            // A drag under way keeps its cursor until it ends.
            if spaceHeld != oldValue, edit == nil, !grabbing { window?.invalidateCursorRects(for: self) }
        }
    }
    /// The drag under way pans the photo though the pen is on.
    private var grabbing = false
    private var swipeAccum: CGFloat = 0
    private var swipeFired = false

    /// A zoom and pan the user chose for a photo.
    struct ViewState: Equatable {
        var zoom: CGFloat
        var pan: CGPoint
    }

    /// The zoom and pan, or nil while the photo is fitted.
    var viewState: ViewState? { isFit ? nil : ViewState(zoom: zoom, pan: pan) }

    var hasContents: Bool { imageLayer.contents != nil }
    var rotation: Int { ((turns % 4) + 4) % 4 }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        imageLayer.contentsGravity = .resize
        imageLayer.minificationFilter = .trilinear
        imageLayer.magnificationFilter = .linear
        layer?.addSublayer(imageLayer)
        marksLayer.masksToBounds = true
        draftLayer.fillColor = nil
        draftLayer.lineCap = .round
        draftLayer.lineJoin = .round
        marksLayer.addSublayer(draftLayer)
        handlesLayer.fillColor = .white
        handlesLayer.strokeColor = CGColor(gray: 0, alpha: 0.7)
        handlesLayer.lineWidth = 1
        handlesLayer.isHidden = true
        marksLayer.addSublayer(handlesLayer)
        layer?.addSublayer(marksLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }

    // MARK: Content

    /// Shows `image` fitted, or at `view`, the zoom and pan it had before.
    func setImage(_ image: DecodedImage?, pixelSize size: CGSize, rotation: Int, view: ViewState? = nil) {
        cancelMark()
        selection = nil
        pixelSize = size.width > 0 ? size : image?.uprightSize ?? .zero
        contentsOrientation = image?.orientation ?? 1
        turns = rotation
        isFit = true
        pan = .zero
        if let view, pixelSize.width > 0 {
            // As in setZoom; a zoom no bigger than the fit, as on a bigger screen, fits the photo.
            zoom = min(view.zoom, 32)
            pan = view.pan
            isFit = zoom <= fitZoom + 0.0001
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = image?.contents
        CATransaction.commit()
        relayout(animated: false)
        if image != nil { growIn() }
    }

    func replaceContents(_ image: DecodedImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if pixelSize.width == 0 || image.orientation != contentsOrientation {
            if pixelSize.width == 0 { pixelSize = image.uprightSize }
            contentsOrientation = image.orientation
            relayout(animated: false)
        }
        imageLayer.contents = image.contents
        CATransaction.commit()
        growIn()
    }

    // MARK: Open and close

    /// The first photo to arrive grows out of the middle of its fitted place.
    func playOpen() {
        opening = true
        if hasContents { growIn() }
    }

    private func growIn() {
        guard opening, pixelSize.width > 0 else { return }
        opening = false
        // With only fromValue set the animation runs to the model value, so a relayout while
        // it plays still lands in the right place. Position stays put: it grows from the middle.
        let grow = CABasicAnimation(keyPath: "bounds")
        grow.fromValue = NSValue(rect: collapsedBounds)
        grow.duration = Self.openDuration
        grow.timingFunction = Self.openEasing
        imageLayer.add(grow, forKey: "open")
    }

    /// Shrinks the photo back into the middle of its place.
    func playClose() {
        opening = false
        imageLayer.removeAnimation(forKey: "open")
        CATransaction.begin()
        CATransaction.setAnimationDuration(Self.closeDuration)
        CATransaction.setAnimationTimingFunction(Self.closeEasing)
        imageLayer.bounds = collapsedBounds
        marksLayer.setAffineTransform(marksLayer.affineTransform().scaledBy(x: Self.collapsedScale, y: Self.collapsedScale))
        CATransaction.commit()
    }

    private var collapsedBounds: CGRect {
        let b = imageLayer.bounds
        return CGRect(x: 0, y: 0, width: b.width * Self.collapsedScale, height: b.height * Self.collapsedScale)
    }

    /// Turns or mirrors pixels stored in EXIF orientation `orientation` upright, in the layer's
    /// y-up coordinates.
    nonisolated static func transform(forOrientation orientation: Int) -> CGAffineTransform {
        switch orientation {
        case 2: return CGAffineTransform(scaleX: -1, y: 1)
        case 3: return CGAffineTransform(rotationAngle: .pi)
        case 4: return CGAffineTransform(scaleX: 1, y: -1)
        case 5: return CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: 0, ty: 0)  // transpose
        case 6: return CGAffineTransform(rotationAngle: -.pi / 2)
        case 7: return CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)  // transverse
        case 8: return CGAffineTransform(rotationAngle: .pi / 2)
        default: return .identity
        }
    }

    func rotate(by quarterTurns: Int) {
        turns += quarterTurns
        relayout(animated: true)
    }

    // MARK: Zoom

    private var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    private var availRect: NSRect {
        let i = reservedInsets
        return NSRect(x: bounds.minX + i.left, y: bounds.minY + i.bottom,
                      width: max(bounds.width - i.left - i.right, 1),
                      height: max(bounds.height - i.top - i.bottom, 1))
    }

    /// Where the fitted photo goes, in device pixels.
    var fitBox: CGSize {
        let a = availRect
        return CGSize(width: a.width * backingScale, height: a.height * backingScale)
    }

    private var rotatedPixelSize: CGSize {
        rotation % 2 == 0 ? pixelSize : CGSize(width: pixelSize.height, height: pixelSize.width)
    }

    /// Largest zoom that fits the image on screen, never enlarging past actual size.
    var fitZoom: CGFloat {
        let s = rotatedPixelSize
        guard s.width > 0, s.height > 0 else { return 1 }
        let a = availRect
        return min(a.width * backingScale / s.width, a.height * backingScale / s.height, 1)
    }

    private var displaySize: CGSize {
        let s = rotatedPixelSize
        return CGSize(width: s.width * zoom / backingScale, height: s.height * zoom / backingScale)
    }

    var canPan: Bool {
        let d = displaySize, a = availRect
        return d.width > a.width + 0.5 || d.height > a.height + 0.5
    }

    func setZoom(_ z: CGFloat, around point: CGPoint? = nil, animated: Bool = false) {
        guard pixelSize.width > 0 else { return }
        let newZoom = min(max(z, fitZoom), 32)
        let a = availRect
        let anchor = point ?? CGPoint(x: a.midX, y: a.midY)
        let center = CGPoint(x: a.midX + pan.x, y: a.midY + pan.y)
        let f = newZoom / zoom
        let newCenter = CGPoint(x: anchor.x - (anchor.x - center.x) * f, y: anchor.y - (anchor.y - center.y) * f)
        zoom = newZoom
        pan = CGPoint(x: newCenter.x - a.midX, y: newCenter.y - a.midY)
        isFit = newZoom <= fitZoom + 0.0001
        relayout(animated: animated)
    }

    func zoomIn() { setZoom(zoom * 1.25, animated: true) }
    func zoomOut() { setZoom(zoom / 1.25, animated: true) }
    func zoomToActualSize(around point: CGPoint? = nil) { setZoom(1, around: point, animated: true) }

    func zoomToFit() {
        isFit = true
        relayout(animated: true)
    }

    func toggleFitAndActual(at point: CGPoint?) {
        if isFit && fitZoom < 1 { zoomToActualSize(around: point) } else { zoomToFit() }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        relayout(animated: false)
    }

    private func clampPan() {
        let d = displaySize, a = availRect
        let maxX = max(0, (d.width - a.width) / 2)
        let maxY = max(0, (d.height - a.height) / 2)
        pan.x = min(max(pan.x, -maxX), maxX)
        pan.y = min(max(pan.y, -maxY), maxY)
    }

    /// Panning moves the photo under a cursor rect that stays put, so it leaves the cursor
    /// rects alone until it ends.
    private func relayout(animated: Bool, panning: Bool = false) {
        if isFit {
            zoom = fitZoom
            pan = .zero
        }
        clampPan()
        let ppp = zoom / backingScale
        let a = availRect
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.18)
            CATransaction.setAnimationTimingFunction(Self.easing)
        } else {
            CATransaction.setDisableActions(true)
        }
        // The layer holds the pixels as stored; the transform turns them upright, then by the user's turns.
        let stored = contentsOrientation >= 5 ? CGSize(width: pixelSize.height, height: pixelSize.width) : pixelSize
        imageLayer.bounds = CGRect(x: 0, y: 0, width: stored.width * ppp, height: stored.height * ppp)
        imageLayer.position = CGPoint(x: a.midX + pan.x, y: a.midY + pan.y)
        imageLayer.setAffineTransform(Self.transform(forOrientation: contentsOrientation)
            .concatenating(CGAffineTransform(rotationAngle: -CGFloat(turns) * .pi / 2)))
        imageLayer.magnificationFilter = zoom >= 3 ? .nearest : .linear
        // The marks are in upright pixels whatever way the pixels on the layer are stored, so
        // they only take the user's turns.
        marksLayer.bounds = CGRect(x: 0, y: 0, width: pixelSize.width * ppp, height: pixelSize.height * ppp)
        marksLayer.position = imageLayer.position
        marksLayer.setAffineTransform(CGAffineTransform(rotationAngle: -CGFloat(turns) * .pi / 2))
        layoutMarks()
        CATransaction.commit()
        if !panning { window?.invalidateCursorRects(for: self) }
        onViewChange?()
    }

    /// The bars and their buttons lie over the canvas, in the space kept free for them, so the
    /// crosshair and the hand stay out of it and the arrow shows over the buttons.
    override func resetCursorRects() {
        let photo = imageLayer.frame.intersection(availRect)
        if isMarking && !spaceHeld {
            if hasContents { addCursorRect(photo, cursor: .crosshair) }
        } else if canPan {
            addCursorRect(photo, cursor: .openHand)
        }
    }

    // MARK: Marks

    private func updateMarkLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        markLayers.forEach { $0.removeFromSuperlayer() }
        markLayers = marks.map { _ in
            let shape = CAShapeLayer()
            shape.lineCap = .round
            shape.lineJoin = .round
            marksLayer.insertSublayer(shape, below: draftLayer)
            return shape
        }
        layoutMarks()
        CATransaction.commit()
    }

    private func redrawMarks() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutMarks()
        CATransaction.commit()
    }

    /// The mark being moved or resized.
    private var editedIndex: Int? {
        switch edit {
        case .move(let i, _), .resize(let i, _): return i
        default: return nil
        }
    }

    /// Points on the screen per pixel of the photo.
    private var ppp: CGFloat { zoom / backingScale }

    /// Sizes the marks for the zoom, in the transaction of the photo's layout so they move with it.
    private func layoutMarks() {
        let ppp = ppp, edited = editedIndex
        for (i, (shape, mark)) in zip(markLayers, marks).enumerated() {
            place(i == edited ? draft ?? mark : mark, in: shape, ppp)
        }
        if edited == nil, let draft { place(draft, in: draftLayer, ppp) }
        draftLayer.isHidden = draft == nil || edited != nil
        if let i = selection, i < marks.count {
            let mark = i == edited ? draft ?? marks[i] : marks[i]
            let path = CGMutablePath()
            let side = Self.handleSize
            for (_, p) in handles(of: mark) {
                path.addRect(CGRect(x: p.x * ppp - side / 2, y: p.y * ppp - side / 2, width: side, height: side))
            }
            handlesLayer.frame = marksLayer.bounds
            handlesLayer.path = path
            handlesLayer.isHidden = false
        } else {
            handlesLayer.isHidden = true
        }
    }

    private func place(_ mark: Mark, in shape: CAShapeLayer, _ ppp: CGFloat) {
        shape.frame = marksLayer.bounds
        shape.path = mark.path(scale: ppp)
        shape.lineWidth = mark.lineWidth * ppp
        shape.strokeColor = mark.color.cgColor
        shape.fillColor = mark.fillsHead ? mark.color.cgColor : nil
    }

    /// Where `point` in the view falls on the photo, in its upright pixels.
    private func photoPoint(_ point: CGPoint) -> CGPoint {
        let p = marksLayer.convert(point, from: layer)
        let ppp = ppp
        return CGPoint(x: p.x / ppp, y: p.y / ppp)
    }

    /// The handles of `mark` and where they are on the photo.
    private func handles(of mark: Mark) -> [(Handle, CGPoint)] {
        if mark.shape.isLinear { return [(.start, mark.start), (.end, mark.end)] }
        let r = mark.rect
        var out: [(Handle, CGPoint)] = []
        for y in -1...1 {
            for x in -1...1 where x != 0 || y != 0 {
                out.append((.box(x: x, y: y), CGPoint(x: r.midX + CGFloat(x) * r.width / 2, y: r.midY + CGFloat(y) * r.height / 2)))
            }
        }
        return out
    }

    /// The handle of the selected mark at `p` on the photo.
    private func handle(at p: CGPoint) -> Handle? {
        guard let i = selection, i < marks.count else { return nil }
        let reach = (Self.handleSize / 2 + 2) / ppp
        return handles(of: marks[i]).first { abs($0.1.x - p.x) <= reach && abs($0.1.y - p.y) <= reach }?.0
    }

    /// The mark at `p` on the photo: its line, or anywhere on a block arrow. The selected one
    /// comes first, then the one drawn last.
    private func mark(at p: CGPoint) -> Int? {
        let reach = 5 / ppp
        var order = Array(marks.indices.reversed())
        if let i = selection, let at = order.firstIndex(of: i) { order.insert(order.remove(at: at), at: 0) }
        return order.first { i in
            let mark = marks[i], path = mark.path()
            if mark.shape == .arrow, path.contains(p) { return true }
            return path.copy(strokingWithWidth: mark.lineWidth + 2 * reach, lineCap: .round, lineJoin: .round,
                             miterLimit: 10).contains(p)
        }
    }

    /// `p` turned about `center` to the nearest 45°.
    private static func snapped(_ p: CGPoint, around center: CGPoint) -> CGPoint {
        let dx = p.x - center.x, dy = p.y - center.y
        let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
        let length = hypot(dx, dy)
        return CGPoint(x: center.x + cos(angle) * length, y: center.y + sin(angle) * length)
    }

    /// Grabs a handle of the selected mark, or a mark to move, or starts drawing a new one.
    private func beginEdit(at point: CGPoint) {
        guard hasContents, pixelSize.width > 0 else { return }
        let p = photoPoint(point)
        if let i = selection, let h = handle(at: p) {
            edit = .resize(i, h)
        } else if let i = mark(at: p) {
            selection = i
            edit = .move(i, from: p)
        } else {
            selection = nil
            edit = .draw(from: p)
        }
    }

    /// Drawing a box shape, the drag spans its box: Shift makes it a circle or a square, and
    /// Option centres it on where the drag started. A linear shape runs along the drag, and
    /// Shift turns it to the nearest 45°, also when one of its ends is dragged.
    private func dragEdit(to point: CGPoint, _ modifiers: NSEvent.ModifierFlags) {
        guard let edit else { return }
        dragPoint = point
        let p = photoPoint(point)
        let shift = modifiers.contains(.shift)
        switch edit {
        case .draw(let start):
            var mark = Mark(shape: markShape, start: start, end: p, color: markColor,
                            lineWidth: markWidth / zoom, unit: 1 / zoom)
            if markShape.isLinear {
                if shift { mark.end = Self.snapped(p, around: start) }
            } else {
                var dx = p.x - start.x, dy = p.y - start.y
                if shift {
                    let side = max(abs(dx), abs(dy))
                    dx = dx < 0 ? -side : side
                    dy = dy < 0 ? -side : side
                }
                mark.rect = modifiers.contains(.option)
                    ? CGRect(x: start.x - abs(dx), y: start.y - abs(dy), width: 2 * abs(dx), height: 2 * abs(dy))
                    : CGRect(x: min(start.x, start.x + dx), y: min(start.y, start.y + dy), width: abs(dx), height: abs(dy))
            }
            draft = mark
        case .move(let i, let from):
            var mark = marks[i]
            let dx = p.x - from.x, dy = p.y - from.y
            mark.start = CGPoint(x: mark.start.x + dx, y: mark.start.y + dy)
            mark.end = CGPoint(x: mark.end.x + dx, y: mark.end.y + dy)
            draft = mark
            NSCursor.closedHand.set()
        case .resize(let i, let handle):
            var mark = marks[i]
            switch handle {
            case .start: mark.start = shift ? Self.snapped(p, around: mark.end) : p
            case .end: mark.end = shift ? Self.snapped(p, around: mark.start) : p
            case .box(let x, let y):
                // The opposite side stays put; dragging past it flips the box.
                let r = mark.rect
                var a = CGPoint(x: r.minX, y: r.minY), b = CGPoint(x: r.maxX, y: r.maxY)
                if x < 0 { a.x = p.x } else if x > 0 { b.x = p.x }
                if y < 0 { a.y = p.y } else if y > 0 { b.y = p.y }
                mark.start = a
                mark.end = b
            }
            draft = mark
        }
        redrawMarks()
    }

    /// Keeps a new mark that is big enough to be meant and touches the photo, and selects it;
    /// or keeps the change to the mark moved or resized.
    private func endEdit() {
        defer { cancelMark() }
        guard let edit, let mark = draft else { return }
        switch edit {
        case .draw:
            let bounds = mark.path().boundingBoxOfPath
            guard max(bounds.width, bounds.height) * zoom >= 4,
                  bounds.insetBy(dx: -1, dy: -1).intersects(CGRect(origin: .zero, size: pixelSize)) else { return }
            onMarksChange?(marks + [mark])
            if marks.last == mark { selection = marks.count - 1 }
        case .move(let i, _), .resize(let i, _):
            guard i < marks.count, mark != marks[i] else { return }
            var changed = marks
            changed[i] = mark
            onMarksChange?(changed)
        }
    }

    /// Drops the mark being drawn, or the move or resize under way. Returns whether one was.
    @discardableResult
    func cancelMark() -> Bool {
        let wasEditing = edit != nil
        edit = nil
        dragPoint = nil
        draft = nil
        redrawMarks()
        return wasEditing
    }

    /// Lets go of the selected mark. Returns whether one was.
    @discardableResult
    func deselect() -> Bool {
        defer { selection = nil }
        return selection != nil
    }

    /// Shows the open hand over a mark and a pointing hand over a handle.
    private func updateHoverCursor(at point: CGPoint) {
        guard isMarking, !spaceHeld, !grabbing, edit == nil, hasContents,
              imageLayer.frame.intersection(availRect).contains(point) else { return }
        let p = photoPoint(point)
        if handle(at: p) != nil {
            NSCursor.pointingHand.set()
        } else if mark(at: p) != nil {
            NSCursor.openHand.set()
        } else {
            NSCursor.crosshair.set()
        }
    }

    // MARK: Events

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        updateHoverCursor(at: convert(event.locationInWindow, from: nil))
        super.mouseMoved(with: event)
    }

    override func keyDown(with event: NSEvent) {
        // Delete takes the selected mark off the photo.
        if isMarking, edit == nil, let i = selection, [51, 117].contains(event.keyCode),
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            var changed = marks
            changed.remove(at: i)
            selection = nil
            onMarksChange?(changed)
            return
        }
        // With the pen on, Space is held to pan instead of turning to the next photo.
        if isMarking, event.keyCode == 49 {
            spaceHeld = true
            return
        }
        if onKeyDown?(event) != true { super.keyDown(with: event) }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceHeld = false }
        super.keyUp(with: event)
    }

    /// Counts Space as let go of, for when its release goes to another window.
    func letGoOfSpace() { spaceHeld = false }

    override func flagsChanged(with event: NSEvent) {
        if let dragPoint { dragEdit(to: dragPoint, event.modifierFlags) }
        super.flagsChanged(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        didDrag = false
        grabbing = isMarking && spaceHeld
        if isMarking && !grabbing { beginEdit(at: convert(event.locationInWindow, from: nil)) }
    }

    override func mouseDragged(with event: NSEvent) {
        if isMarking && !grabbing {
            dragEdit(to: convert(event.locationInWindow, from: nil), event.modifierFlags)
            return
        }
        guard canPan else { return }
        if !didDrag { NSCursor.closedHand.set() }
        didDrag = true
        pan.x += event.deltaX
        pan.y -= event.deltaY
        relayout(animated: false, panning: true)
    }

    override func mouseUp(with event: NSEvent) {
        if isMarking {
            // While drawing, clicks neither zoom nor close the viewer.
            if grabbing { grabbing = false } else { endEdit() }
            // Space may have been pressed or let go of during the drag.
            window?.invalidateCursorRects(for: self)
            return
        }
        if didDrag {
            window?.invalidateCursorRects(for: self)
            return
        }
        let p = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2 {
            toggleFitAndActual(at: p)
        } else if event.clickCount == 1 {
            onClick?(imageLayer.frame.contains(p))
        }
    }

    /// The view's menu opens only over the photo itself.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard hasContents, imageLayer.frame.contains(convert(event.locationInWindow, from: nil)) else { return nil }
        return super.menu(for: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        // Trackpads and the Magic Mouse send gesture phases. A precise event without any is
        // a wheel notch from a remote-desktop client such as Jump Desktop (60 points each).
        let isWheel = !event.hasPreciseScrollingDeltas || (event.phase.isEmpty && event.momentumPhase.isEmpty)
        if isWheel {
            // Mouse wheel zooms around the pointer, one fixed step per notch, like Picasa.
            let dy = event.scrollingDeltaY
            if dy != 0 { setZoom(zoom * (dy > 0 ? 1.2 : 1 / 1.2), around: p) }
            return
        }
        if event.modifierFlags.contains(.command) {
            setZoom(zoom * exp(event.scrollingDeltaY * 0.01), around: p)
        } else if canPan {
            pan.x += event.scrollingDeltaX
            pan.y -= event.scrollingDeltaY
            relayout(animated: false, panning: event.phase != .ended && event.momentumPhase != .ended)
        } else if event.momentumPhase.isEmpty {
            // Two-finger horizontal swipe flips through photos when nothing is zoomed.
            if event.phase == .began { swipeAccum = 0; swipeFired = false }
            swipeAccum += event.scrollingDeltaX
            if !swipeFired && abs(swipeAccum) > 60 {
                swipeFired = true
                onSwipe?(swipeAccum < 0 ? 1 : -1)
            }
        }
    }

    override func magnify(with event: NSEvent) {
        setZoom(zoom * (1 + event.magnification), around: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        toggleFitAndActual(at: convert(event.locationInWindow, from: nil))
    }
}
