import Foundation
import IOKit
import SystemConfiguration
import Darwin

// Readings that only the menu-bar popups show. Everything here is read locally
// (IORegistry, sysctl, libproc, getifaddrs); nothing contacts the network.

/// One row of a popup's process table. `primary`/`secondary` mean different things per table:
/// GPU share (0...1), disk read/write bytes per second, or network down/up bytes per second.
struct MenuBarProcessValue: Equatable, Identifiable {
    let pid: Int32
    let name: String
    var primary: Double
    var secondary: Double = 0
    var id: Int32 { pid }
}

struct MenuBarIOHistory: Equatable {
    var first: [Double] = []
    var second: [Double] = []
}

// MARK: - GPU

struct GPUSnapshot: Equatable {
    var model: String?
    /// Fractions in 0...1; nil when the driver does not publish the value.
    var utilization: Double?
    var renderer: Double?
    var tiler: Double?
    var memoryInUse: Int64?
    var memoryAllocated: Int64?

    static let none = GPUSnapshot()
}

final class GPUService: @unchecked Sendable {
    private let lock = NSLock()
    private var previousTimes: [Int32: UInt64] = [:]
    private var previousStamp: UInt64?

    func sample(includeProcesses: Bool) -> (gpu: GPUSnapshot, processes: [MenuBarProcessValue]) {
        lock.lock()
        defer { lock.unlock() }
        var best = GPUSnapshot.none
        var times: [Int32: UInt64] = [:]
        var names: [Int32: String] = [:]

        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return (best, [])
        }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            let candidate = Self.snapshot(of: service)
            // With more than one GPU, show the busier one.
            if best.utilization == nil || (candidate.utilization ?? -1) > (best.utilization ?? -1) { best = candidate }
            if includeProcesses { Self.collectClients(of: service, times: &times, names: &names) }
        }

        guard includeProcesses else {
            previousStamp = nil
            previousTimes = [:]
            return (best, [])
        }
        let now = DispatchTime.now().uptimeNanoseconds
        var processes: [MenuBarProcessValue] = []
        if let previousStamp, now > previousStamp {
            let elapsed = Double(now - previousStamp)
            for (pid, time) in times {
                guard let before = previousTimes[pid], time >= before else { continue }
                let share = Double(time - before) / elapsed
                if share > 0.0005 { processes.append(.init(pid: pid, name: names[pid] ?? "\(pid)", primary: min(1, share))) }
            }
        }
        previousStamp = now
        previousTimes = times
        return (best, processes.sorted { $0.primary > $1.primary })
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func snapshot(of service: io_registry_entry_t) -> GPUSnapshot {
        let stats = property(service, "PerformanceStatistics") as? [String: Any] ?? [:]
        func percent(_ keys: String...) -> Double? {
            for key in keys {
                if let value = (stats[key] as? NSNumber)?.doubleValue, value.isFinite { return min(1, max(0, value / 100)) }
            }
            return nil
        }
        func bytes(_ key: String) -> Int64? {
            guard let value = (stats[key] as? NSNumber)?.int64Value, value > 0 else { return nil }
            return value
        }
        var model: String?
        if let text = property(service, "model") as? String {
            model = text
        } else if let data = property(service, "model") as? Data {
            model = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
        }
        return GPUSnapshot(
            model: model?.isEmpty == false ? model : nil,
            utilization: percent("Device Utilization %", "GPU Activity(%)"),
            renderer: percent("Renderer Utilization %"),
            tiler: percent("Tiler Utilization %"),
            memoryInUse: bytes("In use system memory"),
            memoryAllocated: bytes("Alloc system memory")
        )
    }

    /// Each client of the accelerator names its process and how long the GPU has worked for it.
    private static func collectClients(of service: io_registry_entry_t, times: inout [Int32: UInt64], names: inout [Int32: String]) {
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &children) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(children) }
        while case let child = IOIteratorNext(children), child != 0 {
            defer { IOObjectRelease(child) }
            guard let creator = property(child, "IOUserClientCreator") as? String,
                  let usage = property(child, "AppUsage") as? [[String: Any]],
                  let parsed = parseCreator(creator) else { continue }
            let total = usage.reduce(UInt64(0)) { $0 &+ (($1["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0) }
            times[parsed.pid, default: 0] &+= total
            names[parsed.pid] = parsed.name
        }
    }

    /// "pid 423, WindowServer" → (423, "WindowServer")
    static func parseCreator(_ text: String) -> (pid: Int32, name: String)? {
        guard text.hasPrefix("pid "), let comma = text.firstIndex(of: ",") else { return nil }
        guard let pid = Int32(text[text.index(text.startIndex, offsetBy: 4)..<comma].trimmingCharacters(in: .whitespaces)) else { return nil }
        let name = text[text.index(after: comma)...].trimmingCharacters(in: .whitespaces)
        return (pid, name.isEmpty ? "\(pid)" : name)
    }
}

// MARK: - Processor temperatures (SMC)

/// Core temperatures from the System Management Controller, read-only. The HID
/// sensors the Sensors screen lists do not include the processor cores on Apple silicon.
final class SMCTemperatureReader: @unchecked Sendable {
    private struct Version { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0; var release: UInt16 = 0 }
    private struct PLimit { var version: UInt16 = 0, length: UInt16 = 0; var cpu: UInt32 = 0, gpu: UInt32 = 0, mem: UInt32 = 0 }
    private struct KeyInfo { var dataSize: UInt32 = 0, dataType: UInt32 = 0; var attributes: UInt8 = 0 }
    private typealias Bytes = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                               UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)
    /// The controller's 80-byte request/response record.
    private struct Param {
        var key: UInt32 = 0
        var vers = Version()
        var pLimit = PLimit()
        var keyInfo = KeyInfo()
        var padding: UInt16 = 0
        var result: UInt8 = 0, status: UInt8 = 0, data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: Bytes = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }

    private let lock = NSLock()
    private var connection: io_connect_t = 0
    private var cpuKeys: [UInt32]?
    private var gpuKeys: [UInt32] = []

    deinit { if connection != 0 { IOServiceClose(connection) } }

    func read() -> (cpu: Double?, gpu: Double?) {
        lock.lock()
        defer { lock.unlock() }
        guard MemoryLayout<Param>.stride == 80, open() else { return (nil, nil) }
        if cpuKeys == nil { discoverKeys() }
        return (average(cpuKeys ?? []), average(gpuKeys))
    }

    private func open() -> Bool {
        if connection != 0 { return true }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        return IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS && connection != 0
    }

    private func call(_ input: inout Param) -> Param? {
        var output = Param()
        var size = MemoryLayout<Param>.stride
        let status = IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<Param>.stride, &output, &size)
        return status == KERN_SUCCESS && output.result == 0 ? output : nil
    }

    private func value(_ key: UInt32) -> (type: UInt32, bytes: [UInt8])? {
        var query = Param()
        query.key = key
        query.data8 = 9   // key info
        guard let info = call(&query), info.keyInfo.dataSize <= 32 else { return nil }
        var request = Param()
        request.key = key
        request.keyInfo.dataSize = info.keyInfo.dataSize
        request.data8 = 5   // read
        guard let output = call(&request) else { return nil }
        let all = withUnsafeBytes(of: output.bytes) { Array($0) }
        return (info.keyInfo.dataType, Array(all.prefix(Int(info.keyInfo.dataSize))))
    }

    private func celsius(_ key: UInt32) -> Double? {
        guard let value = value(key) else { return nil }
        var result: Double?
        if value.type == Self.code("flt "), value.bytes.count == 4 {
            result = Double(value.bytes.withUnsafeBytes { $0.loadUnaligned(as: Float32.self) })
        } else if value.type == Self.code("sp78"), value.bytes.count == 2 {
            result = Double(Int16(bitPattern: UInt16(value.bytes[0]) << 8 | UInt16(value.bytes[1]))) / 256
        }
        guard let result, result.isFinite, result > 5, result < 125 else { return nil }
        return result
    }

    private func average(_ keys: [UInt32]) -> Double? {
        let values = keys.compactMap(celsius)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// Lists the controller's keys once and keeps the per-core processor and GPU sensors.
    private func discoverKeys() {
        var cpu: [UInt32] = [], intel: [UInt32] = [], gpu: [UInt32] = []
        let count = value(Self.code("#KEY")).map { $0.bytes.reduce(UInt32(0)) { $0 << 8 | UInt32($1) } } ?? 0
        for index in 0..<min(count, 10_000) {
            var query = Param()
            query.data8 = 8   // key at index
            query.data32 = index
            guard let key = call(&query)?.key, key >> 24 == UInt32(UInt8(ascii: "T")) else { continue }
            let second = UInt8(key >> 16 & 0xFF)
            switch second {
            case UInt8(ascii: "p"), UInt8(ascii: "e"): if celsius(key) != nil { cpu.append(key) }   // Apple silicon cores
            case UInt8(ascii: "C"): if celsius(key) != nil { intel.append(key) }                    // Intel CPU
            case UInt8(ascii: "g"), UInt8(ascii: "G"): if celsius(key) != nil { gpu.append(key) }
            default: break
            }
        }
        cpuKeys = cpu.isEmpty ? intel : cpu
        gpuKeys = gpu
    }

    private static func code(_ text: String) -> UInt32 { text.utf8.reduce(0) { $0 << 8 | UInt32($1) } }
}

// MARK: - CPU topology and system facts

/// Which logical cores are efficiency cores and which are performance cores (Apple silicon).
struct CPUTopology: Equatable {
    var efficiency: [Int] = []
    var performance: [Int] = []

    var isSplit: Bool { !efficiency.isEmpty && !performance.isEmpty }

    static let current = load()

    func average(_ usages: [Double], of cores: [Int]) -> Double? {
        let values = cores.compactMap { $0 < usages.count ? usages[$0] : nil }
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    private static func load() -> CPUTopology {
        if let registry = fromRegistry() { return registry }
        // Without the device tree, trust the kernel's counts; efficiency cores are numbered first.
        let efficiency = sysctlInt("hw.perflevel1.logicalcpu"), performance = sysctlInt("hw.perflevel0.logicalcpu")
        guard sysctlInt("hw.nperflevels") == 2, efficiency > 0, performance > 0 else { return CPUTopology() }
        return CPUTopology(efficiency: Array(0..<efficiency), performance: Array(efficiency..<(efficiency + performance)))
    }

    private static func fromRegistry() -> CPUTopology? {
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpus != 0 else { return nil }
        defer { IOObjectRelease(cpus) }
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(cpus, "IODeviceTree", &children) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(children) }
        var topology = CPUTopology()
        var total = 0
        while case let child = IOIteratorNext(children), child != 0 {
            defer { IOObjectRelease(child) }
            var nameBuffer = [CChar](repeating: 0, count: 128)
            guard IORegistryEntryGetName(child, &nameBuffer) == KERN_SUCCESS else { return nil }
            let name = String(cString: nameBuffer)
            guard name.hasPrefix("cpu"), let index = Int(name.dropFirst(3)) else { continue }
            total += 1
            let raw = IORegistryEntryCreateCFProperty(child, "cluster-type" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            let kind = (raw as? String) ?? (raw as? Data).map { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            switch kind {
            case "E": topology.efficiency.append(index)
            case "P": topology.performance.append(index)
            default: return nil
            }
        }
        guard total > 0, topology.isSplit else { return nil }
        topology.efficiency.sort()
        topology.performance.sort()
        return topology
    }
}

func sysctlInt(_ name: String) -> Int {
    var value: Int64 = 0
    var size = MemoryLayout<Int64>.size
    return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : 0
}

/// Small system facts the popups show next to the sampled readings.
enum MenuBarSystemInfo {
    static func uptime() -> TimeInterval {
        var boot = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &boot, &size, nil, 0) == 0, boot.tv_sec > 0 else {
            return ProcessInfo.processInfo.systemUptime
        }
        return max(0, Date().timeIntervalSince1970 - Double(boot.tv_sec))
    }

    static func loadAverage() -> [Double] {
        var loads = [Double](repeating: 0, count: 3)
        return getloadavg(&loads, 3) == 3 ? loads : []
    }

    /// 0...1, how hard the system is squeezing memory (the inverse of the kernel's free level).
    static func memoryPressureLevel() -> Double? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_level", &level, &size, nil, 0) == 0, (0...100).contains(level) else { return nil }
        return Double(100 - level) / 100
    }

    static func durationText(seconds: TimeInterval, units: Set<Duration.UnitsFormatStyle.Unit>) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        return Duration.seconds(seconds).formatted(
            .units(allowed: units, width: .narrow, maximumUnitCount: 2).locale(activeLanguage().locale))
    }
}

// MARK: - Disks

struct DiskVolumeSnapshot: Equatable, Identifiable {
    /// The mount path.
    var id: String
    var name: String
    var totalBytes: Int64
    var freeBytes: Int64
    /// nil when the drive behind the volume publishes no I/O statistics (network shares, some images).
    var readBytesPerSec: Double?
    var writeBytesPerSec: Double?

    var freeFraction: Double { totalBytes > 0 ? min(1, max(0, Double(freeBytes) / Double(totalBytes))) : 0 }
    var usedFraction: Double { 1 - freeFraction }
}

final class DiskActivityService: @unchecked Sendable {
    private let lock = NSLock()
    private var previousDrives: [UInt64: (read: Int64, written: Int64)] = [:]
    private var previousDriveTime: TimeInterval?
    private var previousProcesses: [Int32: (read: UInt64, written: UInt64)] = [:]
    private var previousProcessTime: TimeInterval?

    func volumes() -> [DiskVolumeSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                      .volumeAvailableCapacityForImportantUsageKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = previousDriveTime.map { now - $0 }
        var drives: [UInt64: (read: Int64, written: Int64)] = [:]
        var result: [DiskVolumeSnapshot] = []
        for url in urls.prefix(8) {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  let total = values.volumeTotalCapacity, total > 0 else { continue }
            let important = values.volumeAvailableCapacityForImportantUsage ?? 0
            let free = important > 0 ? important : Int64(values.volumeAvailableCapacity ?? 0)
            var volume = DiskVolumeSnapshot(id: url.path, name: values.volumeName ?? url.lastPathComponent,
                                            totalBytes: Int64(total), freeBytes: min(Int64(total), free))
            if let bsd = Self.bsdName(ofMount: url.path), let drive = Self.driveStatistics(bsd: bsd) {
                drives[drive.id] = (drive.read, drive.written)
                if let elapsed, elapsed > 0.05, let before = previousDrives[drive.id] {
                    volume.readBytesPerSec = max(0, Double(drive.read - before.read) / elapsed)
                    volume.writeBytesPerSec = max(0, Double(drive.written - before.written) / elapsed)
                } else {
                    volume.readBytesPerSec = 0
                    volume.writeBytesPerSec = 0
                }
            }
            result.append(volume)
        }
        previousDrives = drives
        previousDriveTime = now
        return result
    }

    /// Processes ranked by how much they read and wrote since the previous call.
    func topProcesses(limit: Int) -> [MenuBarProcessValue] {
        lock.lock()
        defer { lock.unlock() }
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        var pids = [pid_t](repeating: 0, count: max(capacity, 256))
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = previousProcessTime.map { now - $0 }
        var current: [Int32: (read: UInt64, written: UInt64)] = [:]
        var rows: [MenuBarProcessValue] = []
        for pid in pids.prefix(max(0, count)) where pid > 0 {
            var info = rusage_info_v2()
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            guard status == 0 else { continue }   // other users' processes are not readable
            current[pid] = (info.ri_diskio_bytesread, info.ri_diskio_byteswritten)
            guard let elapsed, elapsed > 0.05, let before = previousProcesses[pid],
                  info.ri_diskio_bytesread >= before.read, info.ri_diskio_byteswritten >= before.written else { continue }
            let read = Double(info.ri_diskio_bytesread - before.read) / elapsed
            let written = Double(info.ri_diskio_byteswritten - before.written) / elapsed
            guard read + written >= 1 else { continue }
            rows.append(.init(pid: pid, name: Self.processName(pid), primary: read, secondary: written))
        }
        previousProcesses = current
        previousProcessTime = now
        return Array(rows.sorted { $0.primary + $0.secondary > $1.primary + $1.secondary }.prefix(limit))
    }

    func resetProcesses() {
        lock.lock()
        previousProcesses = [:]
        previousProcessTime = nil
        lock.unlock()
    }

    static func processName(_ pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 {
            let name = (String(cString: buffer) as NSString).lastPathComponent
            if !name.isEmpty { return name }
        }
        var short = [CChar](repeating: 0, count: 256)
        return proc_name(pid, &short, UInt32(short.count)) > 0 ? String(cString: short) : "\(pid)"
    }

    private static func bsdName(ofMount path: String) -> String? {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return nil }
        let device = withUnsafePointer(to: &info.f_mntfromname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return device.hasPrefix("/dev/") ? String(device.dropFirst(5)) : nil
    }

    /// Walks from the volume's media up to the block-storage driver of the drive it lives on.
    private static func driveStatistics(bsd: String) -> (id: UInt64, read: Int64, written: Int64)? {
        var name = bsd
        var entry: io_registry_entry_t = 0
        while entry == 0 {
            entry = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, name))
            if entry != 0 { break }
            // Snapshot mounts such as disk3s1s1 have no media of their own; try the enclosing slice.
            guard let slice = name.range(of: "s[0-9]+$", options: .regularExpression), slice.lowerBound > name.startIndex else { return nil }
            name.removeSubrange(slice)
        }
        for _ in 0..<16 {
            if IOObjectConformsTo(entry, "IOBlockStorageDriver") != 0 {
                defer { IOObjectRelease(entry) }
                var id: UInt64 = 0
                IORegistryEntryGetRegistryEntryID(entry, &id)
                guard let stats = IORegistryEntryCreateCFProperty(entry, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [String: Any],
                      let read = (stats["Bytes (Read)"] as? NSNumber)?.int64Value,
                      let written = (stats["Bytes (Write)"] as? NSNumber)?.int64Value else { return nil }
                return (id, read, written)
            }
            var parent: io_registry_entry_t = 0
            let status = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent)
            IOObjectRelease(entry)
            guard status == KERN_SUCCESS, parent != 0 else { return nil }
            entry = parent
        }
        IOObjectRelease(entry)
        return nil
    }
}

// MARK: - Network

struct NetworkDetail: Equatable {
    var bsdName: String
    /// The hardware port name, e.g. "Wi-Fi" or "USB 10/100/1000 LAN".
    var displayName: String?
    var isUp = false
    var macAddress: String?
    var ipv4: String?
    var ipv6: String?

    static func read(interface bsdName: String) -> NetworkDetail {
        var detail = NetworkDetail(bsdName: bsdName)
        for interface in (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface]) ?? []
        where SCNetworkInterfaceGetBSDName(interface) as String? == bsdName {
            detail.displayName = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?
            detail.macAddress = SCNetworkInterfaceGetHardwareAddressString(interface) as String?
            break
        }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return detail }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard String(cString: entry.ifa_name) == bsdName, let address = entry.ifa_addr else { continue }
            let flags = Int32(entry.ifa_flags)
            if flags & IFF_UP != 0, flags & IFF_RUNNING != 0 { detail.isUp = true }
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            // Drop the "%en0" scope suffix of link-local addresses.
            let text = String(cString: host).split(separator: "%").first.map(String.init) ?? ""
            if family == AF_INET, detail.ipv4 == nil {
                detail.ipv4 = text
            } else if family == AF_INET6, detail.ipv6 == nil || detail.ipv6?.hasPrefix("fe80") == true, !text.isEmpty {
                detail.ipv6 = text
            }
        }
        return detail
    }
}

/// Per-process traffic from the system's `nettop`, one short run per sample.
final class NetworkProcessService: @unchecked Sendable {
    private let lock = NSLock()
    private var previous: [Int32: (down: Int64, up: Int64)] = [:]
    private var previousTime: TimeInterval?

    func sample(limit: Int) -> [MenuBarProcessValue] {
        lock.lock()
        defer { lock.unlock() }
        let path = "/usr/bin/nettop"
        guard FileManager.default.isExecutableFile(atPath: path) else { return [] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["-P", "-L", "1", "-x", "-J", "bytes_in,bytes_out"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do { try process.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let totals = Self.parse(String(decoding: data, as: UTF8.self))

        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = previousTime.map { now - $0 }
        var rows: [(row: MenuBarProcessValue, total: Int64)] = []
        for (pid, entry) in totals {
            var row = MenuBarProcessValue(pid: pid, name: entry.name, primary: 0, secondary: 0)
            if let elapsed, elapsed > 0.05, let before = previous[pid] {
                row.primary = max(0, Double(entry.down - before.down) / elapsed)
                row.secondary = max(0, Double(entry.up - before.up) / elapsed)
            }
            rows.append((row, entry.down + entry.up))
        }
        previous = totals.mapValues { ($0.down, $0.up) }
        previousTime = now
        // Busiest now first; quiet processes follow by how much they have moved in total.
        rows.sort {
            let a = $0.row.primary + $0.row.secondary, b = $1.row.primary + $1.row.secondary
            return a != b ? a > b : $0.total > $1.total
        }
        return rows.prefix(limit).map(\.row)
    }

    func reset() {
        lock.lock()
        previous = [:]
        previousTime = nil
        lock.unlock()
    }

    /// Lines look like "Google Chrome H.1234,5120,2048,".
    static func parse(_ text: String) -> [Int32: (name: String, down: Int64, up: Int64)] {
        var result: [Int32: (name: String, down: Int64, up: Int64)] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 3, let dot = fields[0].lastIndex(of: "."),
                  let pid = Int32(fields[0][fields[0].index(after: dot)...]),
                  let down = Int64(fields[1]), let up = Int64(fields[2]) else { continue }
            let name = String(fields[0][..<dot])
            let existing = result[pid]
            result[pid] = (name, (existing?.down ?? 0) + down, (existing?.up ?? 0) + up)
        }
        return result
    }
}
