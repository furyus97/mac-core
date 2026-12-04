import Foundation

struct MenuBarMonitorSnapshot {
    var cpu: Double = 0
    var memFraction: Double = 0
    var memUsedBytes: Int64 = 0
    var diskFree: Int64 = 0
    var diskUsedFraction: Double = 0
    var temperature: Double?
    var temperatureSnapshot: TemperatureSnapshot = .none
    var network: NetworkSnapshot = .empty
    var battery: BatterySnapshot = .none
    var hasSample = false
    // Detail readings for the widgets and popups; filled only for what is shown.
    var cpuDetail: CPUSnapshot = .empty
    var memory: MemorySnapshot = .empty
    var disk: DiskSnapshot = .unknown
    var coreUsages: [Double] = []
    var cpuHistory: [Double] = []
    var memHistory: [Double] = []
    var downHistory: [Double] = []
    var upHistory: [Double] = []
    var topCPU: [ProcessSample] = []
    var topMemory: [ProcessSample] = []
    var loadAverage: [Double] = []
    var uptime: TimeInterval?
    var memoryPressureLevel: Double?
    /// Average core temperature from the SMC, read while the CPU or GPU popup is open.
    var cpuTemperature: Double?
    var gpuTemperature: Double?
    var gpu: GPUSnapshot = .none
    var gpuHistory: [Double] = []
    var topGPU: [MenuBarProcessValue] = []
    var volumes: [DiskVolumeSnapshot] = []
    /// Read (first) and write (second) rates per volume id.
    var diskHistory: [String: MenuBarIOHistory] = [:]
    var topDisk: [MenuBarProcessValue] = []
    var networkDetail: NetworkDetail?
    var topNetwork: [MenuBarProcessValue] = []

    static let historyLimit = 60
    static func appending(_ value: Double, to history: [Double]) -> [Double] {
        Array((history + [value]).suffix(historyLimit))
    }
}

/// Drives the menu-bar live monitor. Uses its OWN `ProcessMonitorService` so its
/// delta-based CPU sampling never contends with the main window's samplers. It
/// also owns a NetworkService because network throughput is delta-based too.
@MainActor
final class MenuBarMonitorViewModel: ObservableObject {
    private let monitor = ProcessMonitorService()
    private let networkMonitor = NetworkService()
    private let gpuMonitor = GPUService()
    private let smc = SMCTemperatureReader()
    private let diskMonitor = DiskActivityService()
    private let networkProcesses = NetworkProcessService()
    private let services: AppServices

    @Published private(set) var snapshot = MenuBarMonitorSnapshot()
    /// The popup currently on screen; its module is sampled even if it has no widget.
    private(set) var activeModule: MenuBarModule?

    private var monitorTask: Task<Void, Never>?
    private var networkProcessTask: Task<Void, Never>?
    private var latestNetworkProcesses: [MenuBarProcessValue] = []

    init(services: AppServices? = nil, snapshot: MenuBarMonitorSnapshot = .init()) {
        self.services = services ?? .shared
        self.snapshot = snapshot
    }

    /// Starts the sampling loop once (idempotent).
    func startIfNeeded() {
        guard monitorTask == nil else { return }
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                var seconds = self?.services.settings.menuBarRefreshRate.seconds ?? 2.5
                // An open popup is watched closely, so it updates every second.
                if self?.activeModule != nil { seconds = min(seconds, 1) }
                let nanoseconds = UInt64(seconds * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                if self == nil { break }
            }
        }
    }

    func stop() {
        monitorTask?.cancel()
        monitorTask = nil
    }

    func restart() {
        stop()
        startIfNeeded()
    }

    /// Called when a popup opens or closes. Opening samples right away so details are not stale.
    func setActiveModule(_ module: MenuBarModule?) {
        guard module != activeModule else { return }
        activeModule = module
        // Rates in the process tables are deltas; start them fresh for each opening.
        diskMonitor.resetProcesses()
        networkProcesses.reset()
        latestNetworkProcesses = []
        guard module != nil else { return }
        // Restart the loop so the popup gets a sample now and then once a second.
        restart()
    }

    /// `nettop` can take a second or more on a busy Mac, so it runs beside the
    /// sampling loop instead of holding up the rest of the popup.
    private func refreshNetworkProcesses() {
        guard networkProcessTask == nil else { return }
        let networkProcesses = networkProcesses
        networkProcessTask = Task { [weak self] in
            let rows = await Task.detached(priority: .userInitiated) { networkProcesses.sample(limit: 8) }.value
            guard let self else { return }
            self.networkProcessTask = nil
            guard self.activeModule == .network else { return }
            self.latestNetworkProcesses = rows
            self.snapshot.topNetwork = rows
        }
    }

    private func tick() async {
        let metrics = Set(services.settings.menuBarMetrics)
        let active = activeModule
        // The overview popup lists every selected metric, so it needs nothing extra.
        func shows(_ module: MenuBarModule, _ selected: Bool) -> Bool { selected || active == module }
        var next = snapshot

        if shows(.cpu, metrics.contains(.cpu)) {
            let cpu = await monitor.sampleCPU()
            next.cpu = cpu.totalUsage
            next.cpuDetail = cpu
            next.coreUsages = cpu.coreUsages
            next.cpuHistory = MenuBarMonitorSnapshot.appending(cpu.totalUsage, to: next.cpuHistory)
        }
        if shows(.gpu, metrics.contains(.gpu)) {
            let gpuMonitor = gpuMonitor
            let wantsProcesses = active == .gpu
            let reading = await Task.detached(priority: .utility) { gpuMonitor.sample(includeProcesses: wantsProcesses) }.value
            next.gpu = reading.gpu
            next.topGPU = Array(reading.processes.prefix(8))
            next.gpuHistory = MenuBarMonitorSnapshot.appending(reading.gpu.utilization ?? 0, to: next.gpuHistory)
        }
        if shows(.memory, metrics.contains(.memory)) {
            let memory = await monitor.sampleMemory()
            next.memFraction = memory.usedFraction
            next.memUsedBytes = memory.usedBytes
            next.memory = memory
            next.memHistory = MenuBarMonitorSnapshot.appending(memory.usedFraction, to: next.memHistory)
        }
        if shows(.disk, metrics.contains(.diskFree)) {
            let disk = services.storage.diskSnapshot()
            next.diskFree = disk.freeBytes
            next.diskUsedFraction = disk.usedFraction
            next.disk = disk
        }
        if shows(.sensors, metrics.contains(.temperature)) {
            let temperatureMonitor = services.temperature
            next.temperatureSnapshot = await Task.detached(priority: .utility) { temperatureMonitor.sample() }.value
            next.temperature = MenuBarTitleFormatter.selectedTemperature(next.temperatureSnapshot, settings: services.settings)
        }
        if shows(.network, metrics.contains(.networkDown) || metrics.contains(.networkUp)) {
            next.network = networkMonitor.sample()
            next.downHistory = MenuBarMonitorSnapshot.appending(next.network.downBytesPerSec, to: next.downHistory)
            next.upHistory = MenuBarMonitorSnapshot.appending(next.network.upBytesPerSec, to: next.upHistory)
        }
        if shows(.battery, metrics.contains(.battery) || metrics.contains(.batteryPower) || metrics.contains(.systemPower)) {
            let batteryMonitor = services.battery
            next.battery = await Task.detached(priority: .utility) { batteryMonitor.sample() }.value
        }

        // Everything below is detail that only an open popup shows, so it is read only then.
        if active == .cpu || active == .gpu {
            let smc = smc
            let reading = await Task.detached(priority: .userInitiated) { smc.read() }.value
            next.cpuTemperature = reading.cpu
            next.gpuTemperature = reading.gpu
        }
        switch active {
        case .cpu:
            next.topCPU = await monitor.topProcesses(limit: 8)
            next.loadAverage = MenuBarSystemInfo.loadAverage()
            next.uptime = MenuBarSystemInfo.uptime()
        case .memory:
            next.topMemory = await monitor.topMemoryProcesses(limit: 8)
            next.memoryPressureLevel = MenuBarSystemInfo.memoryPressureLevel()
        case .disk:
            let diskMonitor = diskMonitor
            let reading = await Task.detached(priority: .userInitiated) {
                (diskMonitor.volumes(), diskMonitor.topProcesses(limit: 8))
            }.value
            next.volumes = reading.0
            next.topDisk = reading.1
            var history: [String: MenuBarIOHistory] = [:]
            for volume in reading.0 {
                var entry = next.diskHistory[volume.id] ?? MenuBarIOHistory()
                entry.first = MenuBarMonitorSnapshot.appending(volume.readBytesPerSec ?? 0, to: entry.first)
                entry.second = MenuBarMonitorSnapshot.appending(volume.writeBytesPerSec ?? 0, to: entry.second)
                history[volume.id] = entry
            }
            next.diskHistory = history
        case .network:
            let interface = next.network.primaryInterface
            next.networkDetail = await Task.detached(priority: .userInitiated) { NetworkDetail.read(interface: interface) }.value
            refreshNetworkProcesses()
            next.topNetwork = latestNetworkProcesses
        default:
            break
        }

        guard !Task.isCancelled else { return }
        next.hasSample = true
        snapshot = next
    }
}
