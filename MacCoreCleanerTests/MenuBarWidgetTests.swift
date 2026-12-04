import XCTest
@testable import MacCoreCleaner

@MainActor
final class MenuBarWidgetTests: XCTestCase {
    /// A store on a throwaway defaults suite, seeded with the metrics under test.
    private func makeSettings(_ metrics: [MenuBarMetric]) throws -> (SettingsStore, () -> Void) {
        let suite = "MacCore.MenuBarWidgetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(metrics.map(\.rawValue), forKey: "menuBarMetrics")
        return (SettingsStore(defaults: defaults), { defaults.removePersistentDomain(forName: suite) })
    }

    func testMiniWidgetsFollowMetricOrderAndMergeNetwork() throws {
        let (settings, cleanup) = try makeSettings([.cpu, .networkDown, .memory, .networkUp])
        defer { cleanup() }
        settings.menuBarShowIcon = false
        settings.menuBarWidgetStyle = .mini

        let widgets = MenuBarWidgetBuilder.widgets(snapshot: MenuBarTitleFormatter.widgetExample, settings: settings)

        // Both network directions share one two-row widget where the first one sits.
        XCTAssertEqual(widgets.map(\.id), ["cpu", "network", "memory"])
        XCTAssertEqual(widgets.map(\.module), [.cpu, .network, .memory])
        guard case let .mini(label, value, load) = widgets[0].content else { return XCTFail("CPU should be a mini widget") }
        XCTAssertEqual(label, "CPU")
        XCTAssertEqual(value, ByteFormat.percent(0.24))
        XCTAssertEqual(load, 0.24)
        guard case let .speed(up, down) = widgets[1].content else { return XCTFail("Network should be a speed widget") }
        XCTAssertEqual(up?.isActive, true)
        XCTAssertEqual(down?.value, ByteFormat.networkRate(1_250_000))
    }

    func testIconWidgetOpensOverviewAndSingleDirectionKeepsOneRow() throws {
        let (settings, cleanup) = try makeSettings([.networkUp])
        defer { cleanup() }
        settings.menuBarShowIcon = true

        let widgets = MenuBarWidgetBuilder.widgets(snapshot: MenuBarMonitorSnapshot(), settings: settings)

        XCTAssertEqual(widgets.first?.module, .overview)
        guard case let .speed(up, down) = widgets[1].content else { return XCTFail("Expected a speed widget") }
        XCTAssertNil(down)
        // Before the first sample nothing is claimed about traffic.
        XCTAssertEqual(up, .init(value: "—", isActive: false))
    }

    func testChartStylesOnlyChangeMetricsWithHistory() throws {
        let (settings, cleanup) = try makeSettings([.cpu, .temperature])
        defer { cleanup() }
        settings.menuBarShowIcon = false
        let snapshot = MenuBarTitleFormatter.widgetExample

        settings.menuBarWidgetStyle = .lineChart
        var widgets = MenuBarWidgetBuilder.widgets(snapshot: snapshot, settings: settings)
        guard case let .lineChart(_, _, _, history) = widgets[0].content else { return XCTFail("CPU should chart its history") }
        XCTAssertEqual(history, snapshot.cpuHistory)
        guard case .mini = widgets[1].content else { return XCTFail("Temperature has no chart") }

        settings.menuBarWidgetStyle = .barChart
        widgets = MenuBarWidgetBuilder.widgets(snapshot: snapshot, settings: settings)
        guard case let .barChart(_, _, _, bars) = widgets[0].content else { return XCTFail("CPU should show core bars") }
        XCTAssertEqual(bars, snapshot.coreUsages)
    }

    func testEveryWidgetIsItsOwnItemWithItsOwnPopup() throws {
        let (settings, cleanup) = try makeSettings([.gpu, .cpu, .memory, .diskFree, .networkDown, .networkUp])
        defer { cleanup() }
        settings.menuBarShowIcon = true
        let snapshot = MenuBarTitleFormatter.widgetExample
        let widgets = MenuBarWidgetBuilder.widgets(snapshot: snapshot, settings: settings)

        // One status item per widget: ids must be unique and each maps to exactly one popup.
        XCTAssertEqual(widgets.map(\.id), ["icon", "gpu", "cpu", "memory", "diskFree", "network"])
        XCTAssertEqual(widgets.map(\.module), [.overview, .gpu, .cpu, .memory, .disk, .network])
        XCTAssertEqual(Set(widgets.map(\.id)).count, widgets.count)
        guard case let .mini(label, value, _) = widgets[1].content else { return XCTFail("GPU should be a mini widget") }
        XCTAssertEqual(label, "GPU")
        XCTAssertEqual(value, ByteFormat.percent(0.31))

        // A single widget lays out to its own width plus the edge padding on both sides.
        let strip = MenuBarWidgetStripView(frame: .zero)
        strip.update([widgets[2]])
        XCTAssertEqual(strip.layout.frames.count, 1)
        XCTAssertEqual(strip.intrinsicContentSize.height, MenuBarWidgetRenderer.height)
        XCTAssertEqual(strip.intrinsicContentSize.width, strip.layout.frames[0].width + MenuBarWidgetRenderer.edge * 2, accuracy: 0.01)

        let text = MenuBarWidgetBuilder.accessibilityText(for: widgets[5], snapshot: snapshot, settings: settings)
        XCTAssertTrue(text.contains(ByteFormat.networkRate(1_250_000)))
        XCTAssertTrue(text.contains(ByteFormat.networkRate(84_000)))
    }

    func testDetailReadersParseSystemOutput() {
        let creator = GPUService.parseCreator("pid 423, WindowServer")
        XCTAssertEqual(creator?.pid, 423)
        XCTAssertEqual(creator?.name, "WindowServer")
        XCTAssertNil(GPUService.parseCreator("WindowServer"))

        let traffic = NetworkProcessService.parse(",bytes_in,bytes_out,\nGoogle Chrome H.1234,5120,2048,\nmDNSResponder.524,10,20,\nmDNSResponder.524,5,5,\nbroken line\n")
        XCTAssertEqual(traffic[1234]?.name, "Google Chrome H")
        XCTAssertEqual(traffic[1234]?.down, 5120)
        XCTAssertEqual(traffic[524]?.down, 15)
        XCTAssertEqual(traffic[524]?.up, 25)
        XCTAssertEqual(traffic.count, 2)

        let topology = CPUTopology(efficiency: [0, 1], performance: [2, 3])
        XCTAssertEqual(topology.average([1, 0.5, 0.2, 0.4], of: topology.efficiency) ?? 0, 0.75, accuracy: 0.0001)
        XCTAssertEqual(topology.average([1, 0.5, 0.2, 0.4], of: topology.performance) ?? 0, 0.3, accuracy: 0.0001)
        XCTAssertNil(CPUTopology().average([0.5], of: []))

        let volume = DiskVolumeSnapshot(id: "/", name: "Macintosh HD", totalBytes: 1_000, freeBytes: 250)
        XCTAssertEqual(volume.freeFraction, 0.25, accuracy: 0.0001)
        XCTAssertEqual(volume.usedFraction, 0.75, accuracy: 0.0001)
    }

    func testWidgetStyleAndLoadColorPersist() throws {
        let suite = "MacCore.MenuBarWidgetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        XCTAssertEqual(settings.menuBarWidgetStyle, .mini)
        XCTAssertFalse(settings.menuBarColorByLoad)
        settings.menuBarWidgetStyle = .barChart
        settings.menuBarColorByLoad = true
        let restored = SettingsStore(defaults: defaults)
        XCTAssertEqual(restored.menuBarWidgetStyle, .barChart)
        XCTAssertTrue(restored.menuBarColorByLoad)
        defaults.set("nonsense", forKey: "menuBarWidgetStyle")
        XCTAssertEqual(SettingsStore(defaults: defaults).menuBarWidgetStyle, .mini)

        XCTAssertNil(MenuBarWidgetRenderer.loadColor(0.4))
        XCTAssertEqual(MenuBarWidgetRenderer.loadColor(0.7), .systemOrange)
        XCTAssertEqual(MenuBarWidgetRenderer.loadColor(0.9), .systemRed)
    }

    func testHistoryKeepsOnlyRecentSamplesAndEveryMetricHasAPopup() {
        var history: [Double] = []
        for value in 0..<(MenuBarMonitorSnapshot.historyLimit + 25) {
            history = MenuBarMonitorSnapshot.appending(Double(value), to: history)
        }
        XCTAssertEqual(history.count, MenuBarMonitorSnapshot.historyLimit)
        XCTAssertEqual(history.last, Double(MenuBarMonitorSnapshot.historyLimit + 24))

        XCTAssertEqual(Set(MenuBarMetric.allCases.map(\.module)), [.cpu, .gpu, .memory, .disk, .network, .sensors, .battery])
        for language in Lang.allCases {
            for key in MenuBarModule.allCases.filter({ $0 != .overview }).map({ "menubar.module." + $0.rawValue })
                + MenuBarWidgetStyle.allCases.map({ "menubar.widget." + $0.rawValue })
                + ["menubar.section.history", "menubar.section.details", "menubar.section.processes", "menubar.disk.freeOf"] {
                XCTAssertNotEqual(LocalizationCatalog.string(key, language: language), key, "\(language) lacks \(key)")
            }
        }
    }
}
