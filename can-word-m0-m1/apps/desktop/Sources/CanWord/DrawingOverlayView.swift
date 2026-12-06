import AppKit

enum DrawingTool: Equatable {
    case select
    case pen(color: NSColor, width: CGFloat, alpha: CGFloat)
    case eraser
}

struct InkStroke {
    var points: [NSPoint]
    var color: NSColor
    var width: CGFloat
    var alpha: CGFloat
}

@MainActor
final class DrawingOverlayView: NSView {
    var tool: DrawingTool = .select {
        didSet {
            syncVisibility()
            if !isHidden { needsDisplay = true }
        }
    }
    var watermarkText: String? {
        didSet {
            syncVisibility()
            if !isHidden { needsDisplay = true }
        }
    }
    private(set) var strokes = [InkStroke]()
    private var activeStroke: InkStroke?

    func syncVisibility() {
        let hasWatermark = !(watermarkText?.isEmpty ?? true)
        let hasStrokes = !strokes.isEmpty || activeStroke != nil
        let isDrawingMode: Bool = if case .select = tool { false } else { true }
        isHidden = !(hasWatermark || hasStrokes || isDrawingMode)
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if case .select = tool {
            return nil
        }
        return super.hitTest(point)
    }

    func clearAll() {
        strokes.removeAll()
        activeStroke = nil
        syncVisibility()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        switch tool {
        case .select:
            super.mouseDown(with: event)
        case .pen(let color, let width, let alpha):
            activeStroke = InkStroke(points: [pt], color: color, width: width, alpha: alpha)
            needsDisplay = true
        case .eraser:
            eraseNear(pt)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        switch tool {
        case .select:
            super.mouseDragged(with: event)
        case .pen:
            activeStroke?.points.append(pt)
            needsDisplay = true
        case .eraser:
            eraseNear(pt)
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch tool {
        case .select:
            super.mouseUp(with: event)
        case .pen:
            if let finished = activeStroke, !finished.points.isEmpty {
                strokes.append(finished)
            }
            activeStroke = nil
            needsDisplay = true
        case .eraser:
            break
        }
    }

    private func eraseNear(_ point: NSPoint) {
        let radius: CGFloat = 14
        let before = strokes.count
        strokes.removeAll { stroke in
            stroke.points.contains { hypot($0.x - point.x, $0.y - point.y) <= radius }
        }
        if strokes.count != before {
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        // Draw diagonal watermark if configured
        if let watermark = watermarkText, !watermark.isEmpty {
            NSGraphicsContext.saveGraphicsState()
            let font = NSFont.systemFont(ofSize: 64, weight: .bold)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.tertiaryLabelColor.withAlphaComponent(0.18)
            ]
            let size = (watermark as NSString).size(withAttributes: attrs)
            let center = NSPoint(x: bounds.midX, y: min(bounds.midY, 560))
            let transform = NSAffineTransform()
            transform.translateX(by: center.x, yBy: center.y)
            transform.rotate(byDegrees: -32)
            transform.concat()
            (watermark as NSString).draw(at: NSPoint(x: -size.width / 2, y: -size.height / 2), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
        }

        // Draw ink strokes
        for stroke in strokes {
            drawStroke(stroke)
        }
        if let activeStroke {
            drawStroke(activeStroke)
        }
    }

    private func drawStroke(_ stroke: InkStroke) {
        guard let first = stroke.points.first else { return }
        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.lineWidth = stroke.width
        path.move(to: first)
        if stroke.points.count == 1 {
            path.line(to: NSPoint(x: first.x + 0.5, y: first.y + 0.5))
        } else {
            for pt in stroke.points.dropFirst() {
                path.line(to: pt)
            }
        }
        stroke.color.withAlphaComponent(stroke.alpha).setStroke()
        path.stroke()
    }
}
