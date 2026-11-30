import AppKit

/// AppKit supplies the label's text metrics, drawing, truncation and accessibility.
/// Scrolling moves a glyph-sized texture without allocating pixels for unused column width.
@MainActor
class NativeTrackTextField: NSTextField {
    private struct Rendering: Equatable {
        let text: String
        let font: NSFont?
        let color: NSColor?
        let appearance: NSAppearance.Name
        let alignment: NSTextAlignment
        let direction: NSUserInterfaceLayoutDirection
        let size: CGSize
        let scale: CGFloat
    }

    private let glyphs = CALayer()
    private var rendering: Rendering?
    private var measured: (text: String, font: NSFont?, width: CGFloat)?

    var naturalTextWidth: CGFloat {
        if let measured, measured.text == stringValue, measured.font == font { return measured.width }
        // The cell includes the text insets that NSTextField's alignment size omits.
        let width = ceil(cell!.cellSize.width)
        measured = (stringValue, font, width)
        return width
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        usesSingleLineMode = true
        maximumNumberOfLines = 1
        lineBreakMode = .byTruncatingTail
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        glyphs.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "contentsScale": NSNull()]
        layer?.addSublayer(glyphs)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        rendering = nil
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { releaseTextPixels() }
        else { needsDisplay = true }
    }

    override func setFrameSize(_ size: NSSize) {
        let changed = size != frame.size
        super.setFrameSize(size)
        if changed { needsDisplay = true }
    }

    func releaseTextPixels() {
        rendering = nil
        glyphs.contents = nil
    }

    override func updateLayer() {
        guard !stringValue.isEmpty, bounds.width > 0, bounds.height > 0 else { releaseTextPixels(); return }
        let scale = window?.backingScaleFactor ?? layer?.contentsScale ?? 1
        let size = CGSize(width: ceil(min(bounds.width, naturalTextWidth) * scale) / scale,
                          height: ceil(bounds.height * scale) / scale)
        let x: CGFloat
        switch alignment {
        case .right: x = bounds.width - size.width
        case .center: x = (bounds.width - size.width) / 2
        case .natural where userInterfaceLayoutDirection == .rightToLeft: x = bounds.width - size.width
        default: x = 0
        }
        let frame = CGRect(x: (x * scale).rounded() / scale, y: 0, width: size.width, height: size.height)
        if glyphs.frame != frame { glyphs.frame = frame }
        let next = Rendering(text: stringValue, font: font, color: textColor,
                             appearance: effectiveAppearance.name, alignment: alignment,
                             direction: userInterfaceLayoutDirection, size: size, scale: scale)
        guard next != rendering else { return }
        guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: Self.colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            releaseTextPixels()
            return
        }
        // NSTextField draws in flipped point coordinates; CGContext starts in pixels.
        context.translateBy(x: 0, y: size.height * scale)
        context.scaleBy(x: scale, y: -scale)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            cell?.drawInterior(withFrame: CGRect(origin: .zero, size: size), in: self)
        }
        glyphs.contentsScale = scale
        glyphs.contents = context.makeImage()
        rendering = next
    }

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
}
