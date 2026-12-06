import AppKit

/// Native macOS vibrancy progress HUD shown during Word (.docx) import / export so
/// users see crisp real-time progress and never experience a frozen window.
@MainActor
final class ConversionProgressPanel {
    private let panel: NSPanel
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let percentLabel = NSTextField(labelWithString: "0%")
    private let progressBar = NSProgressIndicator()

    init(title: String, fileName: String) {
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 118),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isFloatingPanel = true
        p.level = .floating
        p.isMovableByWindowBackground = true
        p.standardWindowButton(.closeButton)?.isHidden = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true
        p.center()
        self.panel = p

        let bg = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 380, height: 118))
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.autoresizingMask = [.width, .height]

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "doc.richtext.fill", accessibilityDescription: nil)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 22, weight: .medium)
        icon.contentTintColor = .controlAccentColor
        icon.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = "\(title)：\(fileName)"
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        detailLabel.stringValue = "正在初始化 Rust 文档引擎…"
        detailLabel.font = .systemFont(ofSize: 11.5)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        percentLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        percentLabel.textColor = .secondaryLabelColor
        percentLabel.alignment = .right
        percentLabel.translatesAutoresizingMaskIntoConstraints = false

        progressBar.style = .bar
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 100
        progressBar.doubleValue = 5
        progressBar.controlSize = .regular
        progressBar.translatesAutoresizingMaskIntoConstraints = false

        bg.addSubview(icon)
        bg.addSubview(titleLabel)
        bg.addSubview(detailLabel)
        bg.addSubview(percentLabel)
        bg.addSubview(progressBar)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 20),
            icon.topAnchor.constraint(equalTo: bg.topAnchor, constant: 22),
            icon.widthAnchor.constraint(equalToConstant: 28),
            icon.heightAnchor.constraint(equalToConstant: 28),

            titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -20),
            titleLabel.topAnchor.constraint(equalTo: bg.topAnchor, constant: 20),

            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: percentLabel.leadingAnchor, constant: -8),
            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),

            percentLabel.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -20),
            percentLabel.centerYAnchor.constraint(equalTo: detailLabel.centerYAnchor),
            percentLabel.widthAnchor.constraint(equalToConstant: 38),

            progressBar.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 20),
            progressBar.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -20),
            progressBar.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -20)
        ])

        p.contentView = bg
    }

    func show() {
        panel.makeKeyAndOrderFront(nil)
        panel.displayIfNeeded()
    }

    func update(progress: Double, stage: String) {
        let clamped = max(0, min(1, progress))
        progressBar.doubleValue = clamped * 100.0
        detailLabel.stringValue = stage
        percentLabel.stringValue = "\(Int((clamped * 100).rounded()))%"
        panel.displayIfNeeded()
    }

    func close() {
        panel.orderOut(nil)
        panel.close()
    }
}
