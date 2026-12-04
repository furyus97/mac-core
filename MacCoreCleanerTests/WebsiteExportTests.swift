import XCTest
import SwiftUI
import AppKit
@testable import MacCoreCleaner

/// Opt-in export of the menu-bar widgets and popups for the product page.
/// Every reading, process name and address is an illustrative fixture shown by
/// the real production views; nothing is sampled from this Mac except the core layout.
/// TEST_RUNNER_MACCORE_EXPORT_WEBSITE=1 enables this test with xcodebuild.
final class WebsiteExportTests: XCTestCase {
    @MainActor
    func testExportMenuBarImages() async throws {
        guard ProcessInfo.processInfo.environment["MACCORE_EXPORT_WEBSITE"] == "1" else {
            throw XCTSkip("Set TEST_RUNNER_MACCORE_EXPORT_WEBSITE=1 to export website images.")
        }
        for window in NSApplication.shared.windows { window.close() }
        let localization = LocalizationManager.shared
        let previous = localization.language
        defer { localization.language = previous }
        let suite = "MacCore.Website.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["gpu", "cpu", "memory", "diskFree", "networkDown", "networkUp"], forKey: "menuBarMetrics")
        defaults.set(true, forKey: "menuBarDiskPercent")
        defaults.set(false, forKey: "menuBarShowIcon")
        let settings = SettingsStore(defaults: defaults)
        settings.appearance = .light
        let snapshot = Self.fixture()
        defer { ProcessIconCache.fixtures = [:] }
        let output = FileManager.default.temporaryDirectory.appending(path: "MacCore-Website")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        for style in [MenuBarWidgetStyle.mini, .lineChart, .barChart] {
            settings.menuBarWidgetStyle = style
            let strip = MenuBarWidgetStripView()
            strip.update(MenuBarWidgetBuilder.widgets(snapshot: snapshot, settings: settings))
            strip.frame = NSRect(origin: .zero, size: strip.intrinsicContentSize)
            try write(strip, to: output.appending(path: "menubar-\(style.rawValue).png"))
        }
        settings.menuBarWidgetStyle = .mini

        for (language, code) in [(AppLanguage.english, "en"), (.korean, "ko")] {
            localization.language = language
            for module in [MenuBarModule.gpu, .cpu, .memory, .disk, .network] {
                let popup = MenuBarPopupState()
                popup.module = module
                let panel = MenuBarPanel(vm: MenuBarMonitorViewModel(snapshot: snapshot), settings: settings,
                                         localization: localization, popup: popup, automaticallyRefresh: false)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .environment(\.colorScheme, .light)
                let host = NSHostingView(rootView: panel)
                host.frame = NSRect(origin: .zero, size: host.fittingSize)
                try await Task.sleep(nanoseconds: 400_000_000)
                host.frame = NSRect(origin: .zero, size: host.fittingSize)
                try write(host, to: output.appending(path: "popup-\(module.rawValue)-\(code).png"))
            }
        }
    }

    @MainActor
    private func write(_ view: NSView, to file: URL) throws {
        let size = view.frame.size
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let scale = 3
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 1_000, "Empty rendering: \(file.lastPathComponent)")
        try png.write(to: file)
        print("WEBSITE_EXPORT: \(file.path)")
        window.close()
    }

    /// Smooth, repeatable example curves.
    private static func wave(_ count: Int, base: Double, swing: Double, phase: Double, quietStart: Bool = false) -> [Double] {
        (0..<count).map { index in
            let x = Double(index)
            let value = max(0, base + swing * sin(x / 4.5 + phase) + swing * 0.45 * sin(x / 1.7 + phase * 2))
            // Network examples start low so the peak captions stay readable.
            return quietStart ? value * min(1, 0.25 + x / 24) : value
        }
    }

    /// Example rows use made-up pids; each shows the icon of an installed Apple app, when it is installed.
    @MainActor
    private static func pid(_ bundle: String, _ pid: Int32) -> Int32 {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            ProcessIconCache.fixtures[pid] = NSWorkspace.shared.icon(forFile: url.path)
        }
        return pid
    }

    @MainActor
    private static func fixture() -> MenuBarMonitorSnapshot {
        let gb: Int64 = 1_000_000_000
        let coreCount = ProcessInfo.processInfo.activeProcessorCount
        let cores = (0..<coreCount).map { 0.12 + 0.5 * abs(sin(Double($0) * 1.9 + 0.6)) }
        var sample = MenuBarMonitorSnapshot(cpu: 0.23, memFraction: 0.61, memUsedBytes: 19 * gb + gb / 2,
            diskFree: 262 * gb, diskUsedFraction: 0.48, temperature: 49, hasSample: true)
        sample.cpuDetail = CPUSnapshot(totalUsage: 0.23, userUsage: 0.16, systemUsage: 0.07, idle: 0.77,
                                       coreUsages: cores, coreCount: coreCount)
        sample.coreUsages = cores
        sample.cpuHistory = wave(60, base: 0.24, swing: 0.11, phase: 0.4)
        sample.loadAverage = [2.31, 2.74, 2.52]
        sample.uptime = 3 * 86_400 + 7 * 3_600 + 42 * 60
        sample.cpuTemperature = 49
        sample.gpuTemperature = 44
        let finder = pid("com.apple.finder", 99_901), safari = pid("com.apple.Safari", 99_902)
        let xcode = pid("com.apple.dt.Xcode", 99_903), music = pid("com.apple.Music", 99_904)
        let mail = pid("com.apple.mail", 99_905), photos = pid("com.apple.Photos", 99_906)
        let notes = pid("com.apple.Notes", 99_907), terminal = pid("com.apple.Terminal", 99_908)
        func process(_ pid: Int32, _ name: String, cpu: Double, memory: Double) -> ProcessSample {
            ProcessSample(pid: pid, name: name, cpuPercent: cpu, memoryBytes: Int64(memory * Double(gb)), isOwnedByCurrentUser: true)
        }
        let processes = [
            process(xcode, "Xcode", cpu: 38.4, memory: 3.82), process(safari, "Safari", cpu: 21.7, memory: 2.94),
            process(photos, "Photos", cpu: 12.9, memory: 1.71), process(music, "Music", cpu: 6.2, memory: 0.64),
            process(mail, "Mail", cpu: 3.8, memory: 0.92), process(finder, "Finder", cpu: 2.1, memory: 0.48),
            process(terminal, "Terminal", cpu: 1.4, memory: 0.21), process(notes, "Notes", cpu: 0.6, memory: 0.33)
        ]
        sample.topCPU = processes
        sample.topMemory = processes.sorted { $0.memoryBytes > $1.memoryBytes }

        sample.memory = MemorySnapshot(totalBytes: 32 * gb, usedBytes: 19 * gb + gb / 2, freeBytes: 2 * gb,
            activeBytes: 12 * gb, wiredBytes: 3 * gb + gb / 2, compressedBytes: 4 * gb, appBytes: 12 * gb,
            cachedBytes: 10 * gb + gb / 2, swapUsedBytes: gb / 2, pressure: .normal)
        sample.memHistory = wave(60, base: 0.6, swing: 0.025, phase: 1.1)
        sample.memoryPressureLevel = 0.34

        sample.gpu = GPUSnapshot(model: "Apple GPU", utilization: 0.12, renderer: 0.11, tiler: 0.09,
                                 memoryInUse: 2 * gb + gb / 3, memoryAllocated: 5 * gb)
        sample.gpuHistory = wave(60, base: 0.14, swing: 0.07, phase: 2.2)
        sample.topGPU = [
            MenuBarProcessValue(pid: safari, name: "Safari", primary: 0.052), MenuBarProcessValue(pid: photos, name: "Photos", primary: 0.031),
            MenuBarProcessValue(pid: xcode, name: "Xcode", primary: 0.018), MenuBarProcessValue(pid: music, name: "Music", primary: 0.006),
            MenuBarProcessValue(pid: finder, name: "Finder", primary: 0.003)
        ]

        sample.disk = DiskSnapshot(volumeName: "Macintosh HD", totalBytes: 500 * gb, freeBytes: 262 * gb)
        sample.volumes = [
            DiskVolumeSnapshot(id: "/", name: "Macintosh HD", totalBytes: 500 * gb, freeBytes: 262 * gb,
                               readBytesPerSec: 1_840_000, writeBytesPerSec: 612_000),
            DiskVolumeSnapshot(id: "/Volumes/Backup", name: "Backup", totalBytes: 1_000 * gb, freeBytes: 418 * gb,
                               readBytesPerSec: 0, writeBytesPerSec: 24_300_000)
        ]
        sample.diskHistory = [
            "/": MenuBarIOHistory(first: wave(60, base: 1_600_000, swing: 900_000, phase: 0.2),
                                  second: wave(60, base: 700_000, swing: 420_000, phase: 1.6)),
            "/Volumes/Backup": MenuBarIOHistory(first: wave(60, base: 40_000, swing: 30_000, phase: 0.9),
                                                second: wave(60, base: 21_000_000, swing: 6_000_000, phase: 2.4))
        ]
        sample.topDisk = [
            MenuBarProcessValue(pid: photos, name: "Photos", primary: 1_210_000, secondary: 22_800_000),
            MenuBarProcessValue(pid: xcode, name: "Xcode", primary: 486_000, secondary: 1_320_000),
            MenuBarProcessValue(pid: safari, name: "Safari", primary: 112_000, secondary: 304_000),
            MenuBarProcessValue(pid: mail, name: "Mail", primary: 28_000, secondary: 61_000)
        ]

        sample.network = NetworkSnapshot(downBytesPerSec: 2_480_000, upBytesPerSec: 184_000,
            totalDownBytes: 18 * gb + gb / 4, totalUpBytes: 2 * gb + gb / 10, primaryInterface: "en0")
        sample.downHistory = wave(60, base: 2_300_000, swing: 1_250_000, phase: 0.7, quietStart: true)
        sample.upHistory = wave(60, base: 170_000, swing: 95_000, phase: 2.9, quietStart: true)
        sample.networkDetail = NetworkDetail(bsdName: "en0", displayName: "Wi-Fi", isUp: true,
            macAddress: "00:00:5e:00:53:2a", ipv4: "192.0.2.24", ipv6: "2001:db8::24")
        sample.topNetwork = [
            MenuBarProcessValue(pid: safari, name: "Safari", primary: 1_920_000, secondary: 96_000),
            MenuBarProcessValue(pid: music, name: "Music", primary: 412_000, secondary: 8_200),
            MenuBarProcessValue(pid: mail, name: "Mail", primary: 96_000, secondary: 61_000),
            MenuBarProcessValue(pid: photos, name: "Photos", primary: 38_000, secondary: 14_500)
        ]
        return sample
    }
}
