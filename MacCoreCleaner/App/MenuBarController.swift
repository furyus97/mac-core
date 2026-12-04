import SwiftUI
import AppKit
import Combine

/// Which popup the menu-bar popover is showing.
@MainActor
final class MenuBarPopupState: ObservableObject {
    @Published var module: MenuBarModule = .overview
}

/// Owns the menu-bar status items and their shared popover. Every widget is its
/// own `NSStatusItem`, so a click always opens the popup of the widget under the
/// pointer, the system highlights just that widget, and each can be ⌘-dragged.
@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private struct Entry {
        let key: String
        let item: NSStatusItem
        let strip: MenuBarWidgetStripView
        var module: MenuBarModule
    }

    private let vm: MenuBarMonitorViewModel
    private let settings: SettingsStore
    private var entries: [Entry] = []
    private var isShown = false
    private let popover = NSPopover()
    private let popup = MenuBarPopupState()
    private var cancellables = Set<AnyCancellable>()
    /// A transient popover closes on the same click that reaches the button,
    /// so remember what just closed to avoid reopening it straight away.
    private var lastClose: (key: String, time: TimeInterval)?
    private var openKey: String?

    private static let textKey = "text"

    init(vm: MenuBarMonitorViewModel, settings: SettingsStore) {
        self.vm = vm
        self.settings = settings
        super.init()
    }

    func show() {
        guard !isShown else { return }
        isShown = true
        popover.behavior = .transient
        popover.delegate = self
        let host = NSHostingController(rootView: MenuBarPanel(
            vm: vm,
            settings: settings,
            localization: .shared,
            popup: popup,
            onClose: { [weak self] in self?.popover.performClose(nil) }
        ))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host

        vm.startIfNeeded()
        // Redraw the widgets whenever the monitor publishes new readings.
        vm.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                DispatchQueue.main.async { self?.refresh() }
            }
            .store(in: &cancellables)

        settings.$menuBarMetrics
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak vm] _ in vm?.restart() }
            .store(in: &cancellables)
        settings.$menuBarRefreshRate
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak vm] _ in vm?.restart() }
            .store(in: &cancellables)
        settings.$temperatureSource
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak vm] _ in vm?.restart() }
            .store(in: &cancellables)
        settings.$menuBarSensorID.dropFirst().receive(on: RunLoop.main)
            .sink { [weak vm] _ in vm?.restart() }.store(in: &cancellables)

        // Any setting (metrics, style, icon, formats, language) can change what the items show.
        settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.refresh() }
            }.store(in: &cancellables)

        refresh()

        #if DEBUG
        // `-MCMenuBarPopup cpu` presses that widget's button after launch, for visual checks.
        if let raw = UserDefaults.standard.string(forKey: "MCMenuBarPopup"),
           let module = MenuBarModule(rawValue: raw) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let self else { return }
                // Keep it open while other windows take focus, so it can be captured.
                self.popover.behavior = .applicationDefined
                if let entry = self.entries.first(where: { $0.module == module }) {
                    entry.item.button?.performClick(nil)
                } else if let entry = self.entries.first, let button = entry.item.button {
                    // No widget for this module: open its popup from the first item.
                    self.present(module, key: entry.key, from: button)
                }
            }
        }
        #endif
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        cancellables.removeAll()
        popover.performClose(nil)
        vm.setActiveModule(nil)
        vm.stop()
        removeItems()
    }

    private func removeItems() {
        for entry in entries {
            entry.strip.removeFromSuperview()
            NSStatusBar.system.removeStatusItem(entry.item)
        }
        entries = []
    }

    private var usesWidgets: Bool { settings.menuBarWidgetStyle != .text }

    /// Brings the status items in line with the settings and the latest readings.
    private func refresh() {
        guard isShown else { return }
        let title = MenuBarTitleFormatter.title(snapshot: vm.snapshot, settings: settings)
        let widgets = usesWidgets ? MenuBarWidgetBuilder.widgets(snapshot: vm.snapshot, settings: settings) : []
        let keys = usesWidgets ? widgets.map(\.id) : [Self.textKey]
        if keys != entries.map(\.key) { rebuildItems(keys: keys, modules: usesWidgets ? widgets.map(\.module) : [.overview]) }

        for (index, entry) in entries.enumerated() {
            guard let button = entry.item.button else { continue }
            if usesWidgets {
                let widget = widgets[index]
                entry.strip.colorByLoad = settings.menuBarColorByLoad
                entry.strip.update([widget])
                let width = entry.strip.intrinsicContentSize.width
                if abs(entry.item.length - width) > 0.5 { entry.item.length = width }
                let description = MenuBarWidgetBuilder.accessibilityText(for: widget, snapshot: vm.snapshot, settings: settings)
                button.toolTip = description
                button.setAccessibilityLabel(description)
            } else {
                button.font = .monospacedDigitSystemFont(ofSize: min(13, max(11, settings.menuBarFontSize)), weight: .medium)
                if settings.menuBarShowIcon {
                    let image = NSImage(systemSymbolName: MenuBarModule.overview.systemImage, accessibilityDescription: "Mac Core")
                    image?.isTemplate = true
                    button.image = image
                    button.imagePosition = .imageLeading
                    button.title = " " + title
                } else {
                    button.image = nil
                    button.imagePosition = .noImage
                    button.title = title
                }
                button.toolTip = "Mac Core · " + title
                button.setAccessibilityLabel("Mac Core · " + title)
            }
        }
    }

    private func rebuildItems(keys: [String], modules: [MenuBarModule]) {
        popover.performClose(nil)
        removeItems()
        // The system places each new item to the left of the previous one, so
        // create them last-to-first to keep the order chosen in Settings.
        var created: [Entry] = []
        for (key, module) in zip(keys, modules).reversed() {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            // A name of its own lets macOS remember where the user ⌘-dragged this widget.
            item.autosaveName = "MacCore.menubar." + key
            let strip = MenuBarWidgetStripView()
            if let button = item.button {
                button.target = self
                button.action = #selector(itemClicked(_:))
                if key != Self.textKey {
                    strip.frame = button.bounds
                    strip.autoresizingMask = [.width, .height]
                    button.addSubview(strip)
                }
            }
            created.append(Entry(key: key, item: item, strip: strip, module: module))
        }
        entries = created.reversed()
    }

    @objc private func itemClicked(_ sender: NSStatusBarButton) {
        guard let entry = entries.first(where: { $0.item.button === sender }) else { return }
        if popover.isShown {
            let sameItem = openKey == entry.key
            popover.performClose(sender)
            if sameItem { return }
        } else if let lastClose, lastClose.key == entry.key,
                  ProcessInfo.processInfo.systemUptime - lastClose.time < 0.3 {
            self.lastClose = nil
            return
        }
        present(entry.module, key: entry.key, from: sender)
    }

    private func present(_ module: MenuBarModule, key: String, from button: NSStatusBarButton) {
        popup.module = module
        openKey = key
        vm.setActiveModule(module)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        // Ignore the close that precedes switching to another widget's popup.
        guard !popover.isShown else { return }
        if let openKey { lastClose = (openKey, ProcessInfo.processInfo.systemUptime) }
        openKey = nil
        vm.setActiveModule(nil)
    }
}

/// App delegate that wires the menu-bar monitor to the `menuBarMonitor` setting.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: MenuBarController?
    private var cancellable: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let settings = AppServices.shared.settings
        controller = MenuBarController(vm: MenuBarMonitorViewModel(), settings: settings)
        apply(settings.menuBarMonitor)
        cancellable = settings.$menuBarMonitor
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in self?.apply(enabled) }
    }

    private func apply(_ enabled: Bool) {
        enabled ? controller?.show() : controller?.hide()
    }

    /// Closing the dashboard is not quitting the app. The app-owned status item
    /// and sampling task continue until the user explicitly chooses Quit (⌘Q).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        if !flag, let window = sender.windows.first(where: \.canBecomeMain) {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        }
        return true
    }
}
