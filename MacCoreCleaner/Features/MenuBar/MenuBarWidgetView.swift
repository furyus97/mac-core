import AppKit
import SwiftUI

/// Measures and draws the menu-bar widget strip. Everything is laid out in a
/// 22 pt tall band (the classic status-item content height), bottom-left origin.
enum MenuBarWidgetRenderer {
    static let height: CGFloat = 22
    /// Gap between widgets in the Settings preview, close to what the menu bar puts between items.
    static let spacing: CGFloat = 18
    /// Padding on each side of a widget. The menu bar adds its own gap between items, so this stays small.
    static let edge: CGFloat = 2

    private static let labelFont = NSFont.systemFont(ofSize: 7, weight: .regular)
    private static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    private static let speedFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)
    private static let chartGap: CGFloat = 4
    private static let lineChartWidth: CGFloat = 32
    private static let dot: CGFloat = 6
    private static let iconSize: CGFloat = 15

    struct Layout: Equatable {
        var frames: [CGRect] = []
        var width: CGFloat = 0
    }

    static func layout(_ widgets: [MenuBarWidget]) -> Layout {
        var layout = Layout()
        var x = edge
        for widget in widgets {
            let width = ceil(self.width(of: widget.content))
            layout.frames.append(CGRect(x: x, y: 0, width: width, height: height))
            x += width + spacing
        }
        layout.width = widgets.isEmpty ? 0 : x - spacing + edge
        return layout
    }

    static func loadColor(_ load: Double?) -> NSColor? {
        guard let load else { return nil }
        if load >= 0.85 { return .systemRed }
        if load >= 0.60 { return .systemOrange }
        return nil
    }

    // MARK: Measuring

    private static func textWidth(_ text: String, _ font: NSFont) -> CGFloat {
        NSAttributedString(string: text, attributes: [.font: font]).size().width
    }

    private static func miniWidth(label: String, value: String, load: Double?) -> CGFloat {
        // Percent readings reserve room for two digits, so the item keeps its width from 0% to 99%.
        let reserve = load != nil ? textWidth("00%", valueFont) : 0
        return max(textWidth(label, labelFont), textWidth(value, valueFont), reserve)
    }

    private static func barsWidth(_ count: Int) -> CGFloat {
        let n = CGFloat(max(1, count))
        let bar: CGFloat = n == 1 ? 6 : n <= 8 ? 3 : 2
        return n * bar + (n - 1) + 6
    }

    private static func speedWidth(up: MenuBarWidget.SpeedRow?, down: MenuBarWidget.SpeedRow?) -> CGFloat {
        let texts = [up?.value, down?.value].compactMap { $0 } + ["000 KB/s"]
        return dot + 5 + (texts.map { textWidth($0, speedFont) }.max() ?? 0)
    }

    private static func width(of content: MenuBarWidget.Content) -> CGFloat {
        switch content {
        case .icon: return iconSize
        case let .mini(label, value, load): return miniWidth(label: label, value: value, load: load)
        case let .lineChart(label, value, load, _):
            return miniWidth(label: label, value: value, load: load) + chartGap + lineChartWidth
        case let .barChart(label, value, load, bars):
            return miniWidth(label: label, value: value, load: load) + chartGap + barsWidth(bars.count)
        case let .speed(up, down): return speedWidth(up: up, down: down)
        }
    }

    // MARK: Drawing

    /// Draws into the current graphics context. `origin` is the strip's bottom-left corner.
    static func draw(_ widgets: [MenuBarWidget], layout: Layout, origin: CGPoint, colorByLoad: Bool) {
        for (widget, frame) in zip(widgets, layout.frames) {
            let rect = frame.offsetBy(dx: origin.x, dy: origin.y)
            switch widget.content {
            case .icon:
                drawIcon(in: rect)
            case let .mini(label, value, load):
                drawMini(label: label, value: value, color: colorByLoad ? loadColor(load) : nil, in: rect)
            case let .lineChart(label, value, load, history):
                let mini = miniWidth(label: label, value: value, load: load)
                let color = colorByLoad ? loadColor(load) : nil
                drawMini(label: label, value: value, color: color, in: rect)
                drawLine(history, color: color,
                         in: CGRect(x: rect.minX + ceil(mini) + chartGap, y: rect.minY + 3, width: lineChartWidth, height: 16))
            case let .barChart(label, value, load, bars):
                let mini = miniWidth(label: label, value: value, load: load)
                drawMini(label: label, value: value, color: colorByLoad ? loadColor(load) : nil, in: rect)
                drawBars(bars, colorByLoad: colorByLoad,
                         in: CGRect(x: rect.minX + ceil(mini) + chartGap, y: rect.minY + 3, width: barsWidth(bars.count), height: 16))
            case let .speed(up, down):
                drawSpeed(up: up, down: down, in: rect)
            }
        }
    }

    private static func drawText(_ text: String, font: NSFont, color: NSColor, centerY: CGFloat, x: CGFloat) {
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        string.draw(at: CGPoint(x: x, y: centerY - string.size().height / 2))
    }

    private static func drawMini(label: String, value: String, color: NSColor?, in rect: CGRect) {
        drawText(label, font: labelFont, color: .textColor, centerY: rect.minY + 17, x: rect.minX)
        drawText(value, font: valueFont, color: color ?? .textColor, centerY: rect.minY + 7.5, x: rect.minX)
    }

    private static func drawIcon(in rect: CGRect) {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        guard let image = NSImage(systemSymbolName: MenuBarModule.overview.systemImage, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        let size = image.size
        let target = CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
        // Tint the template symbol with the menu bar's own text colour.
        let tinted = NSImage(size: size, flipped: false) { bounds in
            image.draw(in: bounds)
            NSColor.textColor.set()
            bounds.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: target)
    }

    private static func frame(_ rect: CGRect) -> NSBezierPath {
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
        NSColor.textColor.withAlphaComponent(0.55).setStroke()
        path.lineWidth = 1
        path.stroke()
        return path
    }

    private static func drawLine(_ history: [Double], color: NSColor?, in rect: CGRect) {
        _ = frame(rect)
        let values = Array(history.suffix(30))
        guard values.count > 1 else { return }
        let inner = rect.insetBy(dx: 2.5, dy: 2.5)
        let step = inner.width / CGFloat(values.count - 1)
        let points = values.enumerated().map { index, value in
            CGPoint(x: inner.minX + CGFloat(index) * step, y: inner.minY + inner.height * CGFloat(min(1, max(0, value))))
        }
        let tint = color ?? .controlAccentColor
        let area = NSBezierPath()
        area.move(to: CGPoint(x: inner.minX, y: inner.minY))
        points.forEach { area.line(to: $0) }
        area.line(to: CGPoint(x: inner.maxX, y: inner.minY))
        area.close()
        tint.withAlphaComponent(0.28).setFill()
        area.fill()
        let line = NSBezierPath()
        line.move(to: points[0])
        points.dropFirst().forEach { line.line(to: $0) }
        line.lineWidth = 1
        line.lineJoinStyle = .round
        tint.setStroke()
        line.stroke()
    }

    private static func drawBars(_ bars: [Double], colorByLoad: Bool, in rect: CGRect) {
        _ = frame(rect)
        let values = bars.isEmpty ? [0] : bars
        let inner = rect.insetBy(dx: 3, dy: 3)
        let gap: CGFloat = 1
        let width = (inner.width - gap * CGFloat(values.count - 1)) / CGFloat(values.count)
        for (index, value) in values.enumerated() {
            let fraction = CGFloat(min(1, max(0, value)))
            let bar = CGRect(x: inner.minX + CGFloat(index) * (width + gap), y: inner.minY,
                             width: width, height: max(1, inner.height * fraction))
            ((colorByLoad ? loadColor(value) : nil) ?? NSColor.controlAccentColor).setFill()
            bar.fill()
        }
    }

    private static func drawSpeed(up: MenuBarWidget.SpeedRow?, down: MenuBarWidget.SpeedRow?, in rect: CGRect) {
        // Two rows when both directions are shown; a single row sits in the middle.
        let rows: [(MenuBarWidget.SpeedRow, NSColor, CGFloat)]
        switch (up, down) {
        case let (up?, down?):
            rows = [(up, .systemRed, rect.minY + 16.5), (down, .systemBlue, rect.minY + 5.5)]
        case let (up?, nil): rows = [(up, .systemRed, rect.midY)]
        case let (nil, down?): rows = [(down, .systemBlue, rect.midY)]
        default: rows = []
        }
        for (row, color, centerY) in rows {
            (row.isActive ? color : NSColor.textColor.withAlphaComponent(0.35)).setFill()
            NSBezierPath(ovalIn: CGRect(x: rect.minX, y: centerY - dot / 2, width: dot, height: dot)).fill()
            let string = NSAttributedString(string: row.value, attributes: [.font: speedFont, .foregroundColor: NSColor.textColor])
            let size = string.size()
            string.draw(at: CGPoint(x: rect.maxX - size.width, y: centerY - size.height / 2))
        }
    }
}

/// Draws widgets inside a status-item button (one per item) or the Settings preview. Clicks fall through.
final class MenuBarWidgetStripView: NSView {
    private(set) var widgets: [MenuBarWidget] = []
    private(set) var layout = MenuBarWidgetRenderer.Layout()
    var colorByLoad = false { didSet { if colorByLoad != oldValue { needsDisplay = true } } }

    func update(_ widgets: [MenuBarWidget]) {
        guard widgets != self.widgets else { return }
        self.widgets = widgets
        layout = MenuBarWidgetRenderer.layout(widgets)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: layout.width, height: MenuBarWidgetRenderer.height)
    }

    private var stripOrigin: CGPoint {
        CGPoint(x: 0, y: (bounds.height - MenuBarWidgetRenderer.height) / 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        MenuBarWidgetRenderer.draw(widgets, layout: layout, origin: stripOrigin, colorByLoad: colorByLoad)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The same strip, for the Settings preview.
struct MenuBarWidgetPreview: NSViewRepresentable {
    let widgets: [MenuBarWidget]
    let colorByLoad: Bool

    func makeNSView(context: Context) -> MenuBarWidgetStripView {
        let view = MenuBarWidgetStripView()
        view.setContentHuggingPriority(.required, for: .horizontal)
        return view
    }

    func updateNSView(_ view: MenuBarWidgetStripView, context: Context) {
        view.colorByLoad = colorByLoad
        view.update(widgets)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MenuBarWidgetStripView, context: Context) -> CGSize? {
        CGSize(width: MenuBarWidgetRenderer.layout(widgets).width, height: MenuBarWidgetRenderer.height)
    }
}
