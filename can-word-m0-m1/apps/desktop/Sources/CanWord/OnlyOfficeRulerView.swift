import AppKit

@MainActor
final class HorizontalRulerView: NSView {
    var paperWidth: CGFloat = 794 { didSet { needsDisplay = true } }
    var leftMargin: CGFloat = 72 { didSet { needsDisplay = true } }
    var rightMargin: CGFloat = 72 { didSet { needsDisplay = true } }
    var onMarginsDragged: ((CGFloat, CGFloat) -> Void)?
    private var draggingSide: Int = 0 // 1 = left, 2 = right

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        self.clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let startX = max(0, (bounds.width - paperWidth) / 2)
        let activeStart = startX + leftMargin
        let activeEnd = startX + paperWidth - rightMargin
        if abs(pt.x - activeStart) <= 10 {
            draggingSide = 1
        } else if abs(pt.x - activeEnd) <= 10 {
            draggingSide = 2
        } else {
            draggingSide = 0
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard draggingSide != 0 else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let startX = max(0, (bounds.width - paperWidth) / 2)
        if draggingSide == 1 {
            leftMargin = max(24, min(paperWidth * 0.35, pt.x - startX))
        } else if draggingSide == 2 {
            rightMargin = max(24, min(paperWidth * 0.35, (startX + paperWidth) - pt.x))
        }
        onMarginsDragged?(leftMargin, rightMargin)
    }

    override func mouseUp(with event: NSEvent) {
        draggingSide = 0
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let app = effectiveAppearance
        OnlyOfficeTheme.rulerBg(app).setFill()
        bounds.fill()

        let startX = max(0, (bounds.width - paperWidth) / 2)
        let activeStart = startX + leftMargin
        let activeEnd = startX + paperWidth - rightMargin

        // Margin shaded zones
        NSColor.black.withAlphaComponent(OnlyOfficeTheme.isDark(app) ? 0.25 : 0.08).setFill()
        NSRect(x: startX, y: 2, width: leftMargin, height: bounds.height - 4).fill()
        NSRect(x: activeEnd, y: 2, width: rightMargin, height: bounds.height - 4).fill()

        // Active printable zone
        OnlyOfficeTheme.cardBg(app).setFill()
        NSRect(x: activeStart, y: 2, width: max(0, activeEnd - activeStart), height: bounds.height - 4).fill()

        // Centimeter ticks (~37.8 pt per cm at 96dpi)
        let ptPerCm: CGFloat = 37.8
        let tickColor = OnlyOfficeTheme.rulerTick(app)
        tickColor.setStroke()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium),
            .foregroundColor: tickColor
        ]

        let totalCm = Int(paperWidth / ptPerCm)
        let path = NSBezierPath()
        for cm in 0...totalCm {
            let x = startX + CGFloat(cm) * ptPerCm
            path.move(to: NSPoint(x: x, y: bounds.height - 7))
            path.line(to: NSPoint(x: x, y: bounds.height - 1))
            if cm > 0 && cm % 1 == 0 {
                let label = "\(cm)" as NSString
                label.draw(at: NSPoint(x: x + 2, y: 3), withAttributes: attrs)
            }
            if cm < totalCm {
                let halfX = x + ptPerCm / 2
                path.move(to: NSPoint(x: halfX, y: bounds.height - 5))
                path.line(to: NSPoint(x: halfX, y: bounds.height - 1))
            }
        }
        path.lineWidth = 0.75
        path.stroke()

        // Indent / margin triangles
        NSColor.controlAccentColor.setFill()
        let leftTri = NSBezierPath()
        leftTri.move(to: NSPoint(x: activeStart - 4, y: 2))
        leftTri.line(to: NSPoint(x: activeStart + 4, y: 2))
        leftTri.line(to: NSPoint(x: activeStart, y: 8))
        leftTri.close()
        leftTri.fill()

        let rightTri = NSBezierPath()
        rightTri.move(to: NSPoint(x: activeEnd - 4, y: bounds.height - 2))
        rightTri.line(to: NSPoint(x: activeEnd + 4, y: bounds.height - 2))
        rightTri.line(to: NSPoint(x: activeEnd, y: bounds.height - 8))
        rightTri.close()
        rightTri.fill()

        NSColor.separatorColor.setStroke()
        let border = NSBezierPath()
        border.move(to: NSPoint(x: 0, y: bounds.height - 0.5))
        border.line(to: NSPoint(x: bounds.width, y: bounds.height - 0.5))
        border.stroke()
    }
}

@MainActor
final class VerticalRulerView: NSView {
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        self.clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let app = effectiveAppearance
        OnlyOfficeTheme.rulerBg(app).setFill()
        bounds.fill()

        let ptPerCm: CGFloat = 37.8
        let tickColor = OnlyOfficeTheme.rulerTick(app)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium),
            .foregroundColor: tickColor
        ]
        tickColor.setStroke()
        let path = NSBezierPath()
        let totalCm = Int(bounds.height / ptPerCm)
        for cm in 0...totalCm {
            let y = 20 + CGFloat(cm) * ptPerCm
            path.move(to: NSPoint(x: bounds.width - 7, y: y))
            path.line(to: NSPoint(x: bounds.width - 1, y: y))
            if cm > 0 {
                ("\(cm)" as NSString).draw(at: NSPoint(x: 3, y: y + 2), withAttributes: attrs)
            }
        }
        path.lineWidth = 0.75
        path.stroke()

        NSColor.separatorColor.setStroke()
        let border = NSBezierPath()
        border.move(to: NSPoint(x: bounds.width - 0.5, y: 0))
        border.line(to: NSPoint(x: bounds.width - 0.5, y: bounds.height))
        border.stroke()
    }
}
