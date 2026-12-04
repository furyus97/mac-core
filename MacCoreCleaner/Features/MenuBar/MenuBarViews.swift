import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The popover shown when a menu-bar widget is clicked. Each module (CPU, RAM,
/// Disk, Network, Sensors, Battery) has its own detail popup; the icon opens an overview.
struct MenuBarPanel: View {
    @ObservedObject var vm: MenuBarMonitorViewModel
    @ObservedObject var settings: SettingsStore
    @ObservedObject var localization: LocalizationManager
    @ObservedObject var popup: MenuBarPopupState
    var automaticallyRefresh: Bool
    var onClose: (() -> Void)?

    init(
        vm: MenuBarMonitorViewModel,
        settings: SettingsStore,
        localization: LocalizationManager,
        popup: MenuBarPopupState? = nil,
        automaticallyRefresh: Bool = true,
        onClose: (() -> Void)? = nil
    ) {
        self.vm = vm
        self.settings = settings
        self.localization = localization
        self.popup = popup ?? MenuBarPopupState()
        self.automaticallyRefresh = automaticallyRefresh
        self.onClose = onClose
    }

    private var snapshot: MenuBarMonitorSnapshot { vm.snapshot }
    private var showsDetails: Bool { settings.menuBarExpandedDetails }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 288)
        .background(AppColor.card)
        .preferredColorScheme(settings.appearance.colorScheme)
        .environment(\.locale, localization.locale)
        .environment(\.layoutDirection, localization.layoutDirection)
        .task { if automaticallyRefresh { vm.startIfNeeded() } }
    }

    // MARK: Chrome

    private var header: some View {
        HStack(spacing: 0) {
            headerButton("macwindow", help: tr("detail.openFull")) { open(popup.module.destination) }
            Spacer(minLength: 4)
            Text(popup.module.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AppColor.primaryText)
                .lineLimit(1)
            Spacer(minLength: 4)
            headerButton("gearshape", help: tr("nav.settings")) { open(.settings) }
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
    }

    private func headerButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AppColor.secondaryText)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private var footer: some View {
        HStack {
            Button(tr("menubar.open")) { open(.dashboard, keepSelection: true) }
            Spacer()
            Button(tr("menubar.quit")) { NSApp.terminate(nil) }
        }
        .buttonStyle(.plain)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(AppColor.secondaryText)
        .padding(.horizontal, 14)
        .frame(height: 30)
    }

    @ViewBuilder
    private var content: some View {
        switch popup.module {
        case .overview: overview
        case .cpu: cpu
        case .gpu: gpu
        case .memory: memory
        case .disk: disk
        case .network: network
        case .sensors: sensors
        case .battery: battery
        }
    }

    // MARK: Overview

    private var overview: some View {
        VStack(spacing: 0) {
            ForEach(settings.menuBarMetrics) { metric in
                Button {
                    popup.module = metric.module
                    vm.setActiveModule(metric.module)
                } label: {
                    overviewRow(metric)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 6)
    }

    private func overviewRow(_ metric: MenuBarMetric) -> some View {
        let fraction = overviewFraction(metric)
        return VStack(spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: metric.systemImage)
                    .font(.system(size: 12))
                    .foregroundStyle(AppColor.secondaryText)
                    .frame(width: 16)
                Text(metric.title).font(.system(size: 12))
                Spacer(minLength: 8)
                Text(MenuBarTitleFormatter.value(metric, snapshot: snapshot, settings: settings))
                    .font(.mcMono(12, weight: .medium))
                Image(systemName: "chevron.forward")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(AppColor.secondaryText.opacity(0.7))
            }
            if let fraction { UsageBar(fraction: fraction, height: 4) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }

    private func overviewFraction(_ metric: MenuBarMetric) -> Double? {
        guard snapshot.hasSample else { return nil }
        switch metric {
        case .cpu: return snapshot.cpu
        case .gpu: return snapshot.gpu.utilization
        case .memory: return snapshot.memFraction
        case .diskFree: return snapshot.diskUsedFraction
        default: return nil
        }
    }

    // MARK: CPU

    private var cpu: some View {
        let detail = snapshot.cpuDetail
        let topology = CPUTopology.current
        let cores = snapshot.coreUsages
        let load = snapshot.loadAverage
        let coreCount = max(1, detail.coreCount)
        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                PopupRing(segments: [((cpuTemperature ?? 0) / 100, PopupColor.user)],
                          label: temperature(cpuTemperature), caption: tr("dash.card.temperature"), size: 54)
                PopupRing(segments: [(detail.systemUsage, PopupColor.system), (detail.userUsage, PopupColor.user)],
                          label: snapshot.hasSample ? ByteFormat.percent(snapshot.cpu) : "—", caption: tr("detail.usage"), size: 76)
                PopupRing(segments: [((load.first ?? 0) / Double(coreCount), PopupColor.user)],
                          label: load.first.map(decimal) ?? "—", caption: tr("menubar.ring.load"), size: 54)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 12).padding(.bottom, 8)

            PopupSection(tr("menubar.section.history"))
            VStack(spacing: 4) {
                PopupHistoryChart(series: [.init(values: snapshot.cpuHistory, color: PopupColor.user)])
                PopupBars(values: cores.isEmpty ? [snapshot.cpu] : cores) { index in
                    guard topology.isSplit else { return nil }
                    return topology.efficiency.contains(index) ? PopupColor.efficiency : PopupColor.performance
                }
                .frame(height: 44)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)

            if showsDetails {
                PopupSection(tr("menubar.section.details"))
                PopupRows {
                    PopupRow(dot: PopupColor.system, title: tr("cpu.system"), value: ByteFormat.percent(detail.systemUsage))
                    PopupRow(dot: PopupColor.user, title: tr("cpu.user"), value: ByteFormat.percent(detail.userUsage))
                    PopupRow(dot: PopupColor.idle, title: tr("cpu.idle"), value: ByteFormat.percent(detail.idle))
                    if let efficiency = topology.average(cores, of: topology.efficiency) {
                        PopupRow(dot: PopupColor.efficiency, title: tr("menubar.cpu.efficiency"), value: ByteFormat.percent(efficiency))
                    }
                    if let performance = topology.average(cores, of: topology.performance) {
                        PopupRow(dot: PopupColor.performance, title: tr("menubar.cpu.performance"), value: ByteFormat.percent(performance))
                    }
                    PopupRow(title: tr("cpu.cores"), value: detail.coreCount > 0 ? "\(detail.coreCount)" : "—")
                    PopupRow(title: tr("menubar.row.uptime"),
                             value: snapshot.uptime.map { MenuBarSystemInfo.durationText(seconds: $0, units: [.days, .hours, .minutes]) } ?? "—")
                }
                PopupSection(tr("menubar.row.load"))
                PopupRows {
                    PopupRow(title: tr("menubar.cpu.load1"), value: load.count > 0 ? decimal(load[0]) : "—")
                    PopupRow(title: tr("menubar.cpu.load5"), value: load.count > 1 ? decimal(load[1]) : "—")
                    PopupRow(title: tr("menubar.cpu.load15"), value: load.count > 2 ? decimal(load[2]) : "—")
                }
                PopupSection(tr("menubar.section.processes"))
                PopupProcessTable(columns: [tr("menubar.proc.usage")],
                                  rows: snapshot.topCPU.map { .init(pid: $0.pid, name: $0.name, values: [ByteFormat.processPercent($0.cpuPercent)]) })
            }
        }
    }

    /// The average core temperature; falls back to the sensor group if the SMC gives nothing.
    private var cpuTemperature: Double? { snapshot.cpuTemperature ?? snapshot.temperatureSnapshot.cpu }

    private func decimal(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2)).locale(activeLanguage().locale))
    }

    // MARK: GPU

    private var gpu: some View {
        let gpu = snapshot.gpu
        func percent(_ value: Double?) -> String { value.map { ByteFormat.percent($0) } ?? "—" }
        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                PopupRing(segments: [(gpu.renderer ?? 0, PopupColor.user)], label: percent(gpu.renderer),
                          caption: tr("menubar.gpu.rendererShort"), size: 54)
                PopupRing(segments: [(gpu.utilization ?? 0, PopupColor.user)], label: percent(gpu.utilization),
                          caption: tr("detail.usage"), size: 76)
                PopupRing(segments: [(gpu.tiler ?? 0, PopupColor.user)], label: percent(gpu.tiler),
                          caption: tr("menubar.gpu.tilerShort"), size: 54)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 12).padding(.bottom, 8)

            PopupSection(tr("menubar.section.history"))
            PopupHistoryChart(series: [.init(values: snapshot.gpuHistory, color: PopupColor.user)])
                .padding(.horizontal, 12).padding(.vertical, 8)

            if showsDetails {
                PopupSection(tr("menubar.section.details"))
                PopupRows {
                    PopupRow(title: tr("menubar.gpu.utilization"), value: percent(gpu.utilization))
                    PopupRow(title: tr("menubar.gpu.renderer"), value: percent(gpu.renderer))
                    PopupRow(title: tr("menubar.gpu.tiler"), value: percent(gpu.tiler))
                    PopupRow(title: tr("menubar.gpu.memory"), value: gpu.memoryInUse.map { ByteFormat.string(fromBytes: $0) } ?? "—")
                    PopupRow(title: tr("menubar.gpu.allocated"), value: gpu.memoryAllocated.map { ByteFormat.string(fromBytes: $0) } ?? "—")
                    if let gpuTemperature = snapshot.gpuTemperature {
                        PopupRow(title: tr("dash.card.temperature"), value: temperature(gpuTemperature))
                    }
                    PopupRow(title: tr("menubar.gpu.model"), value: gpu.model ?? "—")
                }
                PopupSection(tr("menubar.section.processes"))
                PopupProcessTable(columns: [tr("menubar.proc.usage")],
                                  rows: snapshot.topGPU.map { .init(pid: $0.pid, name: $0.name, values: [ByteFormat.percent($0.primary, decimals: 1)]) })
            }
        }
    }

    // MARK: Memory

    private var memory: some View {
        let memory = snapshot.memory
        let known = memory.totalBytes > 0
        let total = Double(max(1, memory.totalBytes))
        let parts: [(Double, Color)] = [
            (Double(memory.appBytes) / total, PopupColor.app),
            (Double(memory.wiredBytes) / total, PopupColor.wired),
            (Double(memory.compressedBytes) / total, PopupColor.compressed)
        ]
        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 22) {
                PopupPressureGauge(level: snapshot.memoryPressureLevel, pressure: memory.pressure)
                PopupRing(segments: parts, label: snapshot.hasSample ? ByteFormat.percent(snapshot.memFraction) : "—", size: 76)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)

            PopupSection(tr("menubar.section.history"))
            PopupHistoryChart(series: [.init(values: snapshot.memHistory, color: PopupColor.app)])
                .padding(.horizontal, 12).padding(.vertical, 8)

            if showsDetails {
                PopupSection(tr("menubar.section.details"))
                PopupRows {
                    PopupRow(title: tr("detail.used"),
                             value: known ? ByteFormat.string(fromBytes: memory.usedBytes) + " / " + ByteFormat.string(fromBytes: memory.totalBytes) : "—")
                    PopupStackedBar(segments: parts).padding(.vertical, 4)
                    PopupRow(dot: PopupColor.app, title: tr("detail.app"), value: bytes(memory.appBytes, known: known))
                    PopupRow(dot: PopupColor.wired, title: tr("detail.wired"), value: bytes(memory.wiredBytes, known: known))
                    PopupRow(dot: PopupColor.compressed, title: tr("detail.compressed"), value: bytes(memory.compressedBytes, known: known))
                    PopupRow(dot: PopupColor.idle, title: tr("detail.free"), value: bytes(memory.freeBytes, known: known))
                    PopupRow(title: tr("detail.cache"), value: bytes(memory.cachedBytes, known: known))
                    PopupRow(title: tr("detail.swap"), value: bytes(memory.swapUsedBytes, known: known))
                    PopupRow(title: tr("mem.stat.pressure.subtitle"),
                             value: snapshot.memoryPressureLevel.map { ByteFormat.percent($0) } ?? memory.pressure.title)
                }
                PopupSection(tr("menubar.section.processes"))
                PopupProcessTable(columns: [tr("menubar.proc.usage")],
                                  rows: snapshot.topMemory.map { .init(pid: $0.pid, name: $0.name, values: [$0.formattedMemory]) })
            }
        }
    }

    // MARK: Disk

    private var disk: some View {
        // Until the first detailed sample arrives, show the startup volume the widget already knows.
        let volumes = snapshot.volumes.isEmpty && snapshot.disk.totalBytes > 0
            ? [DiskVolumeSnapshot(id: "/", name: snapshot.disk.volumeName, totalBytes: snapshot.disk.totalBytes, freeBytes: snapshot.disk.freeBytes)]
            : snapshot.volumes
        return VStack(spacing: 0) {
            VStack(spacing: 8) {
                if volumes.isEmpty { PopupNote(tr("menubar.collecting")) }
                ForEach(volumes) { volume in
                    PopupVolumeCard(volume: volume, history: snapshot.diskHistory[volume.id] ?? MenuBarIOHistory())
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 10)

            if showsDetails {
                PopupSection(tr("menubar.section.processes"))
                PopupProcessTable(columns: [tr("menubar.disk.read"), tr("menubar.disk.write")],
                                  columnColors: [PopupColor.download, PopupColor.upload],
                                  rows: snapshot.topDisk.map {
                                      .init(pid: $0.pid, name: $0.name,
                                            values: [ByteFormat.networkRate($0.primary), ByteFormat.networkRate($0.secondary)])
                                  },
                                  emptyText: snapshot.volumes.isEmpty ? tr("menubar.collecting") : tr("menubar.disk.idle"))
            }
        }
    }

    // MARK: Network

    private var network: some View {
        let network = snapshot.network
        let detail = snapshot.networkDetail
        let upPeak = max(snapshot.upHistory.max() ?? 0, 1_000)
        let downPeak = max(snapshot.downHistory.max() ?? 0, 1_000)
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                PopupSpeed(title: tr("detail.downSpeed"), value: rate(network.downBytesPerSec), color: PopupColor.download)
                PopupSpeed(title: tr("detail.upSpeed"), value: rate(network.upBytesPerSec), color: PopupColor.upload)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            PopupSection(tr("menubar.section.history"))
            PopupDualChart(first: snapshot.upHistory, firstColor: PopupColor.upload, firstPeak: upPeak,
                           second: snapshot.downHistory, secondColor: PopupColor.download, secondPeak: downPeak,
                           firstCaption: ByteFormat.networkRate(upPeak), secondCaption: ByteFormat.networkRate(downPeak))
                .frame(height: 74)
                .padding(.horizontal, 12).padding(.vertical, 8)

            if showsDetails {
                PopupSection(tr("menubar.section.details"))
                PopupRows {
                    PopupRow(dot: PopupColor.upload, title: tr("detail.totalUp"),
                             value: snapshot.hasSample ? ByteFormat.networkBytes(Double(network.totalUpBytes)) : "—")
                    PopupRow(dot: PopupColor.download, title: tr("detail.totalDown"),
                             value: snapshot.hasSample ? ByteFormat.networkBytes(Double(network.totalDownBytes)) : "—")
                }
                PopupSection(tr("detail.interface"))
                PopupRows {
                    PopupRow(title: tr("detail.interface"), value: interfaceName(detail, fallback: network.primaryInterface))
                    PopupRow(title: tr("menubar.net.status"), badge: detail.map { $0.isUp ? ("UP", AppColor.success) : ("DOWN", AppColor.danger) })
                    PopupRow(title: tr("menubar.net.mac"), value: detail?.macAddress ?? "—")
                }
                PopupSection(tr("menubar.section.address"))
                PopupRows {
                    PopupRow(title: tr("menubar.net.localIP"), value: detail?.ipv4 ?? "—")
                    if let ipv6 = detail?.ipv6 { PopupRow(title: "IPv6", value: ipv6) }
                }
                PopupSection(tr("menubar.section.processes"))
                PopupProcessTable(columns: ["↓", "↑"],
                                  columnColors: [PopupColor.download, PopupColor.upload],
                                  rows: snapshot.topNetwork.map {
                                      .init(pid: $0.pid, name: $0.name,
                                            values: [ByteFormat.networkRate($0.primary), ByteFormat.networkRate($0.secondary)])
                                  })
            }
        }
    }

    private func interfaceName(_ detail: NetworkDetail?, fallback: String) -> String {
        guard let detail else { return fallback }
        return detail.displayName.map { "\($0) (\(detail.bsdName))" } ?? detail.bsdName
    }

    private func rate(_ bytesPerSecond: Double) -> String {
        snapshot.hasSample ? ByteFormat.networkRate(bytesPerSecond) : "—"
    }

    // MARK: Sensors

    private var sensors: some View {
        let reading = snapshot.temperatureSnapshot
        let pinned = settings.menuBarSensorID
        return VStack(spacing: 0) {
            // Groups this Mac does not report are left out instead of shown as "—".
            let groups: [(String, Double?)] = [
                (tr("temp.src.cpu"), reading.cpu), (tr("temp.src.gpu"), reading.gpu),
                (tr("temp.src.battery"), reading.battery), (tr("temp.src.average"), reading.average),
                (tr("temp.src.max"), reading.maxValue)
            ]
            let known = groups.filter { $0.1 != nil }
            if !known.isEmpty {
                PopupRows {
                    ForEach(known, id: \.0) { group in
                        PopupRow(title: group.0, value: temperature(group.1))
                    }
                }
            }
            if showsDetails {
                PopupSection(tr("sensor.list", reading.readings.count))
                if reading.readings.isEmpty {
                    PopupNote(tr("menubar.noSensors"))
                } else {
                    ScrollView {
                        PopupRows {
                            ForEach(reading.readings) { sensor in
                                PopupRow(dot: sensor.id == pinned ? AppColor.primary : nil,
                                         title: sensor.displayName, value: temperature(sensor.celsius, digits: 1))
                            }
                        }
                    }
                    .frame(maxHeight: min(300, CGFloat(reading.readings.count) * 21 + 12))
                }
            }
        }
    }

    private func temperature(_ celsius: Double?, digits: Int = 0) -> String {
        let fahrenheit = settings.menuBarFahrenheit
        return TelemetryFormat.number(fahrenheit ? celsius.map { $0 * 9 / 5 + 32 } : celsius,
                                      unit: fahrenheit ? "°F" : "°C", digits: digits)
    }

    // MARK: Battery

    @ViewBuilder
    private var battery: some View {
        let battery = snapshot.battery
        let electrical = battery.electrical
        if !battery.isPresent {
            VStack(spacing: 0) {
                PopupNote(tr("dash.battery.noBattery"))
                if showsDetails, electrical.systemWatts != nil || electrical.adapterRatedWatts != nil {
                    PopupSection(tr("power.adapter"))
                    PopupRows {
                        PopupRow(title: tr("power.rated"), value: TelemetryFormat.number(electrical.adapterRatedWatts, unit: "W", digits: 0))
                        PopupRow(title: tr("power.system"), value: TelemetryFormat.number(electrical.systemWatts, unit: "W"))
                    }
                }
            }
        } else {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: battery.isCharging ? "battery.100.bolt" : "battery.75")
                            .foregroundStyle(AppColor.secondaryText)
                        Text(batteryStatus(battery)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Spacer(minLength: 8)
                        Text("\(battery.percentage)%").font(.system(size: 13, weight: .semibold).monospacedDigit())
                    }
                    UsageBar(fraction: Double(battery.percentage) / 100,
                             tint: battery.percentage < 20 ? AppColor.danger : AppColor.success, height: 8)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                if showsDetails {
                    PopupSection(tr("menubar.section.details"))
                    PopupRows {
                        PopupRow(title: tr("menubar.row.level"), value: "\(battery.percentage)%")
                        PopupRow(title: tr("menubar.row.source"),
                                 value: battery.isPluggedIn ? tr("power.adapter") : tr("dash.card.battery"))
                        if battery.isPluggedIn {
                            PopupRow(title: tr("power.chargeTime"), value: duration(minutes: battery.timeToFullMinutes))
                        } else {
                            PopupRow(title: tr("detail.timeLeft"), value: duration(minutes: battery.timeToEmptyMinutes))
                        }
                        PopupRow(title: tr("detail.condition"), value: battery.localizedHealth ?? "—")
                        PopupRow(title: tr("detail.cycles"), value: battery.cycleCount.map { "\($0)" } ?? "—")
                        PopupRow(title: tr("power.ratio"),
                                 value: electrical.capacityRatio.map { ByteFormat.percent($0) } ?? "—")
                        PopupRow(title: tr("power.maximum"), value: TelemetryFormat.capacity(electrical.maximumCapacity))
                        PopupRow(title: tr("power.design"), value: TelemetryFormat.capacity(electrical.designCapacity))
                        PopupRow(title: tr("dash.card.temperature"), value: temperature(electrical.temperature, digits: 1))
                    }
                    PopupSection(tr("detail.power"))
                    PopupRows {
                        PopupRow(title: tr("power.voltage"), value: TelemetryFormat.number(electrical.voltage, unit: "V", digits: 2))
                        PopupRow(title: tr("power.batteryWatts"), value: TelemetryFormat.number(electrical.batteryWatts, unit: "W"))
                        PopupRow(title: tr("power.system"), value: TelemetryFormat.number(electrical.systemWatts, unit: "W"))
                        if battery.isPluggedIn {
                            PopupRow(title: tr("power.rated"), value: TelemetryFormat.number(electrical.adapterRatedWatts, unit: "W", digits: 0))
                            PopupRow(title: tr("power.input"), value: TelemetryFormat.number(electrical.inputWatts, unit: "W"))
                        }
                    }
                }
            }
        }
    }

    private func batteryStatus(_ battery: BatterySnapshot) -> String {
        if battery.isCharging { return tr("dash.battery.charging") }
        return battery.isPluggedIn ? tr("dash.battery.pluggedIn") : tr("dash.battery.onBattery")
    }

    private func duration(minutes: Int?) -> String {
        guard let minutes, minutes > 0 else { return "—" }
        return MenuBarSystemInfo.durationText(seconds: Double(minutes) * 60, units: [.hours, .minutes])
    }

    // MARK: Shared pieces

    private func bytes(_ value: Int64, known: Bool) -> String {
        known ? ByteFormat.string(fromBytes: value) : "—"
    }

    private func open(_ item: NavItem, keepSelection: Bool = false) {
        if !keepSelection { NavigationModel.shared.selection = item }
        onClose?()
        openMainWindow()
    }

    private func openMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows where window.canBecomeMain && !window.isMiniaturized {
            window.makeKeyAndOrderFront(nil)
            return
        }
        if let window = NSApp.windows.first(where: \.canBecomeMain) {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
            return
        }

        // Ask Launch Services to reopen this single-instance app. SwiftUI then
        // recreates the WindowGroup even if the last main window was closed.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(
            at: Bundle.main.bundleURL,
            configuration: configuration
        ) { _, _ in }
    }
}

// MARK: - Popup building blocks

private enum PopupColor {
    static let system = Color(nsColor: .systemRed)
    static let user = Color(nsColor: .systemBlue)
    static let idle = Color(nsColor: .systemGray).opacity(0.45)
    static let efficiency = Color(nsColor: .systemTeal)
    static let performance = Color(nsColor: .systemIndigo)
    static let app = Color(nsColor: .systemBlue)
    static let wired = Color(nsColor: .systemOrange)
    static let compressed = Color(nsColor: .systemPink)
    static let upload = Color(nsColor: .systemRed)
    static let download = Color(nsColor: .systemBlue)
}

/// A centred title between two hairlines, heading the block below it.
private struct PopupSection: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        HStack(spacing: 8) {
            line
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AppColor.secondaryText)
                .lineLimit(1)
                .fixedSize()
            line
        }
        .padding(.horizontal, 12)
        .frame(height: 20)
        .accessibilityAddTraits(.isHeader)
    }

    private var line: some View {
        Rectangle().fill(AppColor.divider).frame(height: 1).frame(maxWidth: .infinity)
    }
}

private struct PopupRows<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
    }
}

private struct PopupRow: View {
    var dot: Color?
    let title: String
    var value: String = ""
    /// A coloured capsule shown instead of a plain value, e.g. the link state.
    var badge: (text: String, color: Color)?

    init(dot: Color? = nil, title: String, value: String) {
        self.dot = dot
        self.title = title
        self.value = value
    }

    init(title: String, badge: (String, Color)?) {
        self.title = title
        self.value = badge == nil ? "—" : ""
        self.badge = badge.map { (text: $0.0, color: $0.1) }
    }

    var body: some View {
        HStack(spacing: 6) {
            if let dot {
                RoundedRectangle(cornerRadius: 2.5).fill(dot).frame(width: 9, height: 9)
            }
            Text(title + ":")
                .font(.system(size: 12))
                .foregroundStyle(AppColor.primaryText)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 8)
            if let badge {
                Text(badge.text)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 16)
                    .background(badge.color, in: RoundedRectangle(cornerRadius: 4))
            } else {
                Text(value)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(AppColor.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
        .frame(height: 21)
        .accessibilityElement(children: .combine)
    }
}

private struct PopupNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(AppColor.secondaryText)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
    }
}

private struct PopupSpeed: View {
    let title: String
    let value: String
    let color: Color

    var body: some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(size: 19, weight: .regular).monospacedDigit())
                .foregroundStyle(AppColor.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 2.5).fill(color).frame(width: 9, height: 9)
                Text(title).font(.system(size: 11)).foregroundStyle(AppColor.secondaryText)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// A ring whose coloured arcs are parts of the whole; the rest stays grey.
private struct PopupRing: View {
    let segments: [(fraction: Double, color: Color)]
    let label: String
    var caption: String?
    var size: CGFloat = 72

    private var lineWidth: CGFloat { size >= 70 ? 9 : 6.5 }

    private var arcs: [(start: Double, end: Double, color: Color)] {
        var start = 0.0
        return segments.map { segment in
            let end = min(1, start + min(1, max(0, segment.fraction.isFinite ? segment.fraction : 0)))
            defer { start = end }
            return (start, end, segment.color)
        }
    }

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                Circle().stroke(PopupColor.idle, lineWidth: lineWidth)
                ForEach(Array(arcs.enumerated()), id: \.offset) { _, arc in
                    Circle()
                        .trim(from: arc.start, to: arc.end)
                        .stroke(arc.color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
                        .rotationEffect(.degrees(-90))
                }
                Text(label)
                    .font(.system(size: size >= 70 ? 15 : 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(AppColor.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, lineWidth + 3)
            }
            .frame(width: size, height: size)
            .padding(lineWidth / 2)
            // Smaller rings sit on the big ring's centre line.
            .frame(height: 76 + 9)
            if let caption {
                Text(caption)
                    .font(.system(size: 10))
                    .foregroundStyle(AppColor.secondaryText)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Memory pressure as a half dial: green, yellow and red zones with a needle.
private struct PopupPressureGauge: View {
    /// 0...1; nil falls back to the zone the system reports.
    let level: Double?
    let pressure: MemoryPressure

    private var fraction: Double {
        if let level { return min(1, max(0, level)) }
        switch pressure {
        case .normal: return 0.2
        case .warning: return 0.6
        case .critical: return 0.9
        }
    }

    var body: some View {
        VStack(spacing: 2) {
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height - 6)
                let radius = min(size.width / 2, size.height - 6) - 5
                let zones: [(Double, Double, Color)] = [
                    (0, 0.5, Color(nsColor: .systemGreen)), (0.5, 0.8, Color(nsColor: .systemYellow)),
                    (0.8, 1, Color(nsColor: .systemRed))
                ]
                for zone in zones {
                    var arc = Path()
                    arc.addArc(center: center, radius: radius,
                               startAngle: .degrees(180 + 180 * zone.0 + 3), endAngle: .degrees(180 + 180 * zone.1 - 3), clockwise: false)
                    context.stroke(arc, with: .color(zone.2), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                }
                let angle = Angle.degrees(180 + 180 * fraction).radians
                var needle = Path()
                needle.move(to: center)
                needle.addLine(to: CGPoint(x: center.x + cos(angle) * (radius - 9), y: center.y + sin(angle) * (radius - 9)))
                context.stroke(needle, with: .color(PopupColor.user), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                context.fill(Path(ellipseIn: CGRect(x: center.x - 3.5, y: center.y - 3.5, width: 7, height: 7)), with: .color(PopupColor.user))
            }
            .frame(width: 84, height: 50)
            .environment(\.layoutDirection, .leftToRight)
            Text(pressure.title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(AppColor.primaryText)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("mem.stat.pressure.subtitle") + " " + pressure.title)
    }
}

/// One vertical level bar per value (0...1), e.g. per CPU core.
private struct PopupBars: View {
    let values: [Double]
    /// A fixed colour per bar; nil colours the bar by how busy it is.
    var color: (Int) -> Color? = { _ in nil }

    var body: some View {
        GeometryReader { geometry in
            HStack(alignment: .bottom, spacing: values.count > 12 ? 1.5 : 3) {
                ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                    let fraction = min(1, max(0, value.isFinite ? value : 0))
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 2).fill(PopupColor.idle.opacity(0.35))
                        RoundedRectangle(cornerRadius: 2)
                            .fill(color(index) ?? usageTint(for: fraction))
                            .frame(height: max(2, geometry.size.height * fraction))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Parts of a whole in one horizontal bar; the remainder stays grey.
private struct PopupStackedBar: View {
    let segments: [(Double, Color)]

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    Rectangle().fill(segment.1)
                        .frame(width: geometry.size.width * min(1, max(0, segment.0.isFinite ? segment.0 : 0)))
                }
                Rectangle().fill(PopupColor.idle)
            }
        }
        .frame(height: 8)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .accessibilityHidden(true)
    }
}

private func chartPoints(_ values: [Double], peak: Double, in rect: CGRect, rising: Bool) -> [CGPoint] {
    let slots = MenuBarMonitorSnapshot.historyLimit
    let step = rect.width / CGFloat(slots - 1)
    let recent = Array(values.suffix(slots))
    return recent.enumerated().map { index, value in
        let fraction = peak > 0 ? min(1, max(0, (value.isFinite ? value : 0) / peak)) : 0
        let offset = rect.height * CGFloat(fraction)
        return CGPoint(x: rect.maxX - CGFloat(recent.count - 1 - index) * step,
                       y: rising ? rect.maxY - offset : rect.minY + offset)
    }
}

private func drawArea(_ context: GraphicsContext, points: [CGPoint], baseline: CGFloat, color: Color) {
    guard points.count > 1 else { return }
    var line = Path()
    line.move(to: points[0])
    points.dropFirst().forEach { line.addLine(to: $0) }
    var area = line
    area.addLine(to: CGPoint(x: points[points.count - 1].x, y: baseline))
    area.addLine(to: CGPoint(x: points[0].x, y: baseline))
    area.closeSubpath()
    context.fill(area, with: .color(color.opacity(0.45)))
    context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1, lineJoin: .round))
}

private struct PopupChartFrame: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(AppColor.background, in: RoundedRectangle(cornerRadius: 5))
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(AppColor.divider.opacity(0.7)))
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityHidden(true)
    }
}

/// Recent history as filled lines; the newest sample sits at the trailing edge.
private struct PopupHistoryChart: View {
    struct Series {
        let values: [Double]
        let color: Color
    }

    let series: [Series]
    /// The value drawn at the top edge. Fractions use 1.
    var peak: Double = 1

    var body: some View {
        Canvas { context, size in
            let plot = CGRect(x: 0, y: 3, width: size.width, height: size.height - 3)
            for item in series {
                drawArea(context, points: chartPoints(item.values, peak: peak, in: plot, rising: true),
                         baseline: plot.maxY, color: item.color)
            }
        }
        .frame(height: 60)
        .modifier(PopupChartFrame())
    }
}

/// Two histories sharing a centre line: the first rises above it, the second hangs below.
private struct PopupDualChart: View {
    let first: [Double]
    let firstColor: Color
    let firstPeak: Double
    let second: [Double]
    let secondColor: Color
    let secondPeak: Double
    var firstCaption: String?
    var secondCaption: String?

    var body: some View {
        Canvas { context, size in
            let middle = size.height / 2
            let upper = CGRect(x: 0, y: 2, width: size.width, height: middle - 2)
            let lower = CGRect(x: 0, y: middle, width: size.width, height: middle - 2)
            drawArea(context, points: chartPoints(first, peak: firstPeak, in: upper, rising: true), baseline: middle, color: firstColor)
            drawArea(context, points: chartPoints(second, peak: secondPeak, in: lower, rising: false), baseline: middle, color: secondColor)
            var axis = Path()
            axis.move(to: CGPoint(x: 0, y: middle))
            axis.addLine(to: CGPoint(x: size.width, y: middle))
            context.stroke(axis, with: .color(AppColor.divider), lineWidth: 0.5)
        }
        .overlay(alignment: .topLeading) { caption(firstCaption) }
        .overlay(alignment: .bottomLeading) { caption(secondCaption) }
        .modifier(PopupChartFrame())
    }

    @ViewBuilder
    private func caption(_ text: String?) -> some View {
        if let text {
            Text(text)
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(AppColor.secondaryText)
                .padding(.horizontal, 5).padding(.vertical, 2)
        }
    }
}

/// One mounted volume: live read/write, its recent activity, and how full it is.
private struct PopupVolumeCard: View {
    let volume: DiskVolumeSnapshot
    let history: MenuBarIOHistory

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(volume.name)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(AppColor.primaryText)
                .lineLimit(1)
            if volume.readBytesPerSec != nil || volume.writeBytesPerSec != nil {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 5) {
                        rate(tr("menubar.disk.read"), volume.readBytesPerSec, PopupColor.download)
                        rate(tr("menubar.disk.write"), volume.writeBytesPerSec, PopupColor.upload)
                    }
                    .frame(width: 118, alignment: .leading)
                    PopupDualChart(first: history.second, firstColor: PopupColor.upload, firstPeak: max(history.second.max() ?? 0, 1_000),
                                   second: history.first, secondColor: PopupColor.download, secondPeak: max(history.first.max() ?? 0, 1_000))
                        .frame(height: 38)
                }
            }
            UsageBar(fraction: volume.usedFraction, tint: PopupColor.user, height: 6)
            HStack {
                Text(tr("menubar.disk.freeOf", ByteFormat.string(fromBytes: volume.freeBytes), ByteFormat.string(fromBytes: volume.totalBytes)))
                Spacer(minLength: 6)
                Text(ByteFormat.percent(volume.freeFraction))
            }
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(AppColor.primaryText)
            .lineLimit(1)
        }
        .padding(9)
        .background(AppColor.background, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(AppColor.divider.opacity(0.6)))
        .accessibilityElement(children: .combine)
    }

    private func rate(_ title: String, _ value: Double?, _ color: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2.5).fill((value ?? 0) >= 1 ? color : PopupColor.idle).frame(width: 9, height: 9)
            Text(title).font(.system(size: 10.5)).foregroundStyle(AppColor.secondaryText)
            Spacer(minLength: 2)
            Text(value.map { ByteFormat.networkRate($0) } ?? "—")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(AppColor.primaryText)
        }
        .lineLimit(1)
    }
}

/// A process list with a header row and one or two value columns.
private struct PopupProcessTable: View {
    struct Row: Identifiable {
        let pid: Int32
        let name: String
        let values: [String]
        var id: Int32 { pid }
    }

    let columns: [String]
    var columnColors: [Color] = []
    let rows: [Row]
    var emptyText: String = tr("menubar.collecting")

    private var columnWidth: CGFloat { columns.count > 1 ? 68 : 76 }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(tr("menubar.proc.process"))
                    .padding(.leading, 22)
                Spacer(minLength: 4)
                ForEach(Array(columns.enumerated()), id: \.offset) { index, column in
                    HStack(spacing: 4) {
                        if index < columnColors.count {
                            RoundedRectangle(cornerRadius: 2.5).fill(columnColors[index]).frame(width: 8, height: 8)
                        }
                        Text(column)
                    }
                    .frame(width: columnWidth, alignment: .trailing)
                }
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(AppColor.secondaryText)
            .lineLimit(1)
            .frame(height: 20)

            if rows.isEmpty {
                Text(emptyText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(AppColor.secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            ForEach(rows) { row in
                HStack(spacing: 6) {
                    Image(nsImage: ProcessIconCache.icon(for: row.pid))
                        .resizable()
                        .frame(width: 15, height: 15)
                    Text(row.name)
                        .font(.system(size: 12))
                        .foregroundStyle(AppColor.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    ForEach(Array(row.values.enumerated()), id: \.offset) { _, value in
                        Text(value)
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(AppColor.primaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(width: columnWidth, alignment: .trailing)
                    }
                }
                .frame(height: 21)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 2).padding(.bottom, 6)
    }
}

/// Icons for the process lists. Helper processes borrow the icon of the app that contains them.
@MainActor
enum ProcessIconCache {
    private static let generic = NSWorkspace.shared.icon(for: .unixExecutable)
    private static var byBundle: [String: NSImage] = [:]
    /// Icons for example rows in rendered previews, keyed by their made-up pid. Empty in the running app.
    static var fixtures: [Int32: NSImage] = [:]

    static func icon(for pid: Int32) -> NSImage {
        if let fixture = fixtures[pid] { return fixture }
        if let icon = NSRunningApplication(processIdentifier: pid)?.icon { return icon }
        guard let bundle = enclosingApp(of: pid) else { return generic }
        if let cached = byBundle[bundle] { return cached }
        let icon = NSWorkspace.shared.icon(forFile: bundle)
        if byBundle.count > 200 { byBundle.removeAll() }
        byBundle[bundle] = icon
        return icon
    }

    /// The outermost `.app` in the executable's path, e.g. the browser for one of its renderers.
    private static func enclosingApp(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = String(cString: buffer)
        guard let range = path.range(of: ".app/") else { return nil }
        return String(path[..<range.lowerBound]) + ".app"
    }
}
