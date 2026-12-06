import AppKit

@MainActor
enum OnlyOfficeTheme {
    // Unified daylight CAN palette (white paper, black ink, warm-neutral studio chrome)
    static func isDark(_ appearance: NSAppearance?) -> Bool { false }

    static func ribbonBg(_ app: NSAppearance?) -> NSColor {
        NSColor(srgbRed: 0.955, green: 0.955, blue: 0.942, alpha: 1)
    }

    static func panelBg(_ app: NSAppearance?) -> NSColor {
        NSColor(srgbRed: 0.968, green: 0.968, blue: 0.958, alpha: 1)
    }

    static func deskBg(_ app: NSAppearance?) -> NSColor {
        NSColor(srgbRed: 0.915, green: 0.915, blue: 0.898, alpha: 1)
    }

    static func cardBg(_ app: NSAppearance?) -> NSColor {
        NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    }

    static func cardBorder(_ app: NSAppearance?) -> NSColor {
        NSColor(srgbRed: 0.83, green: 0.835, blue: 0.815, alpha: 1)
    }

    static func rulerBg(_ app: NSAppearance?) -> NSColor {
        NSColor(srgbRed: 0.94, green: 0.94, blue: 0.925, alpha: 1)
    }

    static func rulerTick(_ app: NSAppearance?) -> NSColor {
        NSColor(srgbRed: 0.36, green: 0.37, blue: 0.35, alpha: 1)
    }
}

@MainActor
final class ThemeSurfaceView: NSView {
    enum Role { case ribbon, panel, desk, notice }
    private let role: Role

    init(role: Role) {
        self.role = role
        super.init(frame: .zero)
        self.wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let app = effectiveAppearance
        let color: NSColor = switch role {
        case .ribbon: OnlyOfficeTheme.ribbonBg(app)
        case .panel: OnlyOfficeTheme.panelBg(app)
        case .desk: OnlyOfficeTheme.deskBg(app)
        case .notice: NSColor.controlAccentColor.withAlphaComponent(0.20)
        }
        layer?.backgroundColor = color.cgColor
    }
}

@MainActor
final class StyleCardButton: NSButton {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        super.updateLayer()
        let app = effectiveAppearance
        layer?.backgroundColor = OnlyOfficeTheme.cardBg(app).cgColor
        layer?.borderColor = OnlyOfficeTheme.cardBorder(app).cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = 4
    }
}
