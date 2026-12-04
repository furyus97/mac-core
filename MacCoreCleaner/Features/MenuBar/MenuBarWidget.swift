import Foundation

/// How the selected metrics are drawn in the menu bar.
enum MenuBarWidgetStyle: String, CaseIterable, Identifiable {
    /// Tiny label above the value, one widget per metric.
    case mini
    /// Mini widget plus a recent-history line for CPU and memory.
    case lineChart
    /// Mini widget plus level bars (per core for CPU).
    case barChart
    /// The plain one-line text title.
    case text

    var id: String { rawValue }
    var title: String {
        switch self {
        case .mini: return tr("menubar.widget.mini")
        case .lineChart: return tr("menubar.widget.lineChart")
        case .barChart: return tr("menubar.widget.barChart")
        case .text: return tr("menubar.widget.text")
        }
    }
}

/// A group of readings that shares one popup.
enum MenuBarModule: String, CaseIterable, Identifiable {
    case overview, cpu, gpu, memory, disk, network, sensors, battery

    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return "Mac Core"
        case .cpu: return tr("menubar.module.cpu")
        case .gpu: return tr("menubar.module.gpu")
        case .memory: return tr("menubar.module.memory")
        case .disk: return tr("menubar.module.disk")
        case .network: return tr("menubar.module.network")
        case .sensors: return tr("menubar.module.sensors")
        case .battery: return tr("menubar.module.battery")
        }
    }

    var systemImage: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.bottom.50percent"
        case .cpu: return "cpu"
        case .gpu: return "display"
        case .memory: return "memorychip"
        case .disk: return "internaldrive"
        case .network: return "arrow.up.arrow.down"
        case .sensors: return "thermometer.medium"
        case .battery: return "battery.75"
        }
    }

    /// The main-window screen that shows the same readings in full.
    var destination: NavItem {
        switch self {
        case .overview: return .dashboard
        case .cpu, .gpu: return .cpu
        case .memory: return .memory
        case .disk: return .storage
        case .network: return .network
        case .sensors: return .temperature
        case .battery: return .battery
        }
    }
}

extension MenuBarMetric {
    var module: MenuBarModule {
        switch self {
        case .cpu: return .cpu
        case .gpu: return .gpu
        case .memory: return .memory
        case .diskFree: return .disk
        case .networkDown, .networkUp: return .network
        case .temperature: return .sensors
        case .battery, .batteryPower, .systemPower: return .battery
        }
    }
}

/// One drawable unit of the menu-bar strip.
struct MenuBarWidget: Equatable, Identifiable {
    struct SpeedRow: Equatable {
        let value: String
        let isActive: Bool
    }

    enum Content: Equatable {
        case icon
        /// `load` (0...1) only drives the optional load colouring.
        case mini(label: String, value: String, load: Double?)
        case lineChart(label: String, value: String, load: Double?, history: [Double])
        case barChart(label: String, value: String, load: Double?, bars: [Double])
        /// Upload on the top row, download below.
        case speed(up: SpeedRow?, down: SpeedRow?)
    }

    let id: String
    let module: MenuBarModule
    let content: Content
}

@MainActor
enum MenuBarWidgetBuilder {
    static func widgets(snapshot: MenuBarMonitorSnapshot, settings: SettingsStore) -> [MenuBarWidget] {
        var result: [MenuBarWidget] = []
        if settings.menuBarShowIcon {
            result.append(MenuBarWidget(id: "icon", module: .overview, content: .icon))
        }
        let metrics = settings.menuBarMetrics
        var networkPlaced = false
        for metric in metrics {
            if metric == .networkDown || metric == .networkUp {
                // Both directions share one two-row widget, placed where the first one sits.
                guard !networkPlaced else { continue }
                networkPlaced = true
                result.append(MenuBarWidget(
                    id: "network", module: .network,
                    content: .speed(
                        up: metrics.contains(.networkUp) ? speedRow(snapshot.network.upBytesPerSec, snapshot) : nil,
                        down: metrics.contains(.networkDown) ? speedRow(snapshot.network.downBytesPerSec, snapshot) : nil
                    )
                ))
                continue
            }
            let label = label(for: metric, settings: settings)
            let value = MenuBarTitleFormatter.value(metric, snapshot: snapshot, settings: settings)
            let load = load(for: metric, snapshot: snapshot)
            let content: MenuBarWidget.Content
            switch (settings.menuBarWidgetStyle, metric) {
            case (.lineChart, .cpu):
                content = .lineChart(label: label, value: value, load: load, history: snapshot.cpuHistory)
            case (.lineChart, .gpu):
                content = .lineChart(label: label, value: value, load: load, history: snapshot.gpuHistory)
            case (.barChart, .gpu):
                content = .barChart(label: label, value: value, load: load, bars: [snapshot.gpu.utilization ?? 0])
            case (.lineChart, .memory):
                content = .lineChart(label: label, value: value, load: load, history: snapshot.memHistory)
            case (.barChart, .cpu):
                content = .barChart(label: label, value: value, load: load,
                                    bars: snapshot.coreUsages.isEmpty ? [snapshot.cpu] : snapshot.coreUsages)
            case (.barChart, .memory):
                content = .barChart(label: label, value: value, load: load, bars: [snapshot.memFraction])
            case (.barChart, .diskFree):
                content = .barChart(label: label, value: value, load: load, bars: [snapshot.diskUsedFraction])
            case (.barChart, .battery) where snapshot.battery.isPresent:
                content = .barChart(label: label, value: value, load: nil, bars: [Double(snapshot.battery.percentage) / 100])
            default:
                content = .mini(label: label, value: value, load: load)
            }
            result.append(MenuBarWidget(id: metric.rawValue, module: metric.module, content: content))
        }
        return result
    }

    /// What a widget shows, in words, for its tooltip and VoiceOver.
    static func accessibilityText(for widget: MenuBarWidget, snapshot: MenuBarMonitorSnapshot, settings: SettingsStore) -> String {
        guard widget.module != .overview else { return "Mac Core" }
        return settings.menuBarMetrics.filter { $0.module == widget.module && (widget.id == "network" || $0.rawValue == widget.id) }
            .map { $0.title + " " + MenuBarTitleFormatter.value($0, snapshot: snapshot, settings: settings) }
            .joined(separator: " · ")
    }

    static func label(for metric: MenuBarMetric, settings: SettingsStore) -> String {
        switch metric {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return "RAM"
        case .temperature: return "TEMP"
        case .diskFree: return settings.menuBarDiskPercent ? "SSD" : "FREE"
        case .networkDown: return "DOWN"
        case .networkUp: return "UP"
        case .battery: return "BAT"
        case .batteryPower: return "BAT W"
        case .systemPower: return "SYS W"
        }
    }

    /// Only readings where "higher is heavier" are coloured; battery level and free space are not.
    private static func load(for metric: MenuBarMetric, snapshot: MenuBarMonitorSnapshot) -> Double? {
        guard snapshot.hasSample else { return nil }
        switch metric {
        case .cpu: return snapshot.cpu
        case .gpu: return snapshot.gpu.utilization
        case .memory: return snapshot.memFraction
        case .diskFree: return snapshot.diskUsedFraction
        default: return nil
        }
    }

    private static func speedRow(_ bytesPerSecond: Double, _ snapshot: MenuBarMonitorSnapshot) -> MenuBarWidget.SpeedRow {
        guard snapshot.hasSample else { return .init(value: "—", isActive: false) }
        return .init(value: ByteFormat.networkRate(bytesPerSecond), isActive: bytesPerSecond >= 1)
    }
}
