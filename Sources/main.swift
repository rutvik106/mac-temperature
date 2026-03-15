import Cocoa
import IOKit
import ServiceManagement

// MARK: - IOHIDEventSystem private API (available without sudo on Apple Silicon)

// Function signatures declared via @_silgen_name so Swift can call into IOKit's HID layer
@_silgen_name("IOHIDEventSystemClientCreate")
func IOHIDEventSystemClientCreate(_ allocator: CFAllocator?) -> OpaquePointer?

@_silgen_name("IOHIDEventSystemClientSetMatching")
func IOHIDEventSystemClientSetMatching(_ client: OpaquePointer, _ matching: CFDictionary)

@_silgen_name("IOHIDEventSystemClientCopyServices")
func IOHIDEventSystemClientCopyServices(_ client: OpaquePointer) -> CFArray?

@_silgen_name("IOHIDServiceClientCopyProperty")
func IOHIDServiceClientCopyProperty(_ service: OpaquePointer, _ key: CFString) -> CFTypeRef?

@_silgen_name("IOHIDServiceClientCopyEvent")
func IOHIDServiceClientCopyEvent(
    _ service: OpaquePointer,
    _ type: Int64,
    _ options: Int32,
    _ timeout: Double
) -> OpaquePointer?

@_silgen_name("IOHIDEventGetFloatValue")
func IOHIDEventGetFloatValue(_ event: OpaquePointer, _ field: Int32) -> Double

// kIOHIDEventTypeTemperature = 15, field = type << 16
private let kIOHIDEventTypeTemperature: Int64 = 15
private let kIOHIDEventFieldTemperatureLevel: Int32 = Int32(kIOHIDEventTypeTemperature << 16)

// MARK: - Temperature Reader (IOHIDEventSystem, works on Apple Silicon)

struct SensorReading {
    let name: String   // e.g. "PMU tdie1"
    let celsius: Double
}

class HIDTemperatureReader {
    private var client: OpaquePointer?
    private var services: [OpaquePointer] = []

    init() { open() }
    deinit { client = nil }

    private func open() {
        guard let c = IOHIDEventSystemClientCreate(kCFAllocatorDefault) else { return }
        client = c

        // Match temperature sensors: usage page 0xFF00, usage 5
        let matching: [String: Any] = [
            "PrimaryUsagePage": 0xFF00,
            "PrimaryUsage": 0x0005,
        ]
        IOHIDEventSystemClientSetMatching(c, matching as CFDictionary)

        guard let cfArray = IOHIDEventSystemClientCopyServices(c) else { return }

        var result: [OpaquePointer] = []
        for i in 0..<CFArrayGetCount(cfArray) {
            if let ptr = CFArrayGetValueAtIndex(cfArray, i) {
                result.append(OpaquePointer(ptr))
            }
        }
        services = result
    }

    func readAll() -> [SensorReading] {
        guard client != nil else { return [] }

        // Collect all valid readings, then deduplicate by name (keep highest temp per name)
        var byName: [String: Double] = [:]

        for svc in services {
            guard let event = IOHIDServiceClientCopyEvent(svc, kIOHIDEventTypeTemperature, 0, 0) else { continue }
            let celsius = IOHIDEventGetFloatValue(event, kIOHIDEventFieldTemperatureLevel)
            guard celsius > 0 && celsius < 150 else { continue }

            let name = (IOHIDServiceClientCopyProperty(svc, "Product" as CFString) as? String) ?? "sensor"
            byName[name] = max(byName[name] ?? celsius, celsius)
        }

        return byName.map { SensorReading(name: $0.key, celsius: $0.value) }
    }
}

// MARK: - App Delegate

class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var menu: NSMenu!
    private let reader = HIDTemperatureReader()
    private var timer: Timer?
    private var refreshInterval: TimeInterval = 3.0
    private var useCelsius = true
    private var sensorMenuItems: [NSMenuItem] = []
    private let sensorsInsertIndex = 3  // after: header, separator, "Sensors:" label

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        buildMenu()
        updateTemperature()
        startTimer()
        registerLoginItemIfNeeded()
    }

    // MARK: Login Item

    private var isLoginItemEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    private func registerLoginItemIfNeeded() {
        // Auto-register on first launch; silently skip if already registered or failed
        if SMAppService.mainApp.status == .notRegistered {
            try? SMAppService.mainApp.register()
        }
        updateLoginItemMenuItem()
    }

    private func updateLoginItemMenuItem() {
        if let item = menu.items.first(where: { $0.action == #selector(toggleLoginItem) }) {
            item.state = isLoginItemEnabled ? .on : .off
        }
    }

    @objc private func toggleLoginItem() {
        do {
            if isLoginItemEnabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            // Registration can fail if user denied it in System Settings — show an alert
            let alert = NSAlert()
            alert.messageText = "Login Item"
            alert.informativeText = "Could not change login item status.\n\nGo to System Settings → General → Login Items to manage it manually."
            alert.runModal()
        }
        updateLoginItemMenuItem()
    }

    // MARK: UI Setup

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let btn = statusItem.button else { return }
        btn.title = "-- °C"
        btn.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    }

    private func buildMenu() {
        menu = NSMenu()

        let header = NSMenuItem(title: "Mac Temperature Monitor", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let sensorsLabel = NSMenuItem(title: "Sensors:", action: nil, keyEquivalent: "")
        sensorsLabel.isEnabled = false
        menu.addItem(sensorsLabel)

        // placeholder row until first read
        let ph = NSMenuItem(title: "  Reading…", action: nil, keyEquivalent: "")
        ph.isEnabled = false
        sensorMenuItems = [ph]
        menu.addItem(ph)

        menu.addItem(.separator())

        let unitItem = NSMenuItem(title: "Switch to °F", action: #selector(toggleUnit), keyEquivalent: "u")
        unitItem.target = self
        menu.addItem(unitItem)

        // Refresh rate submenu
        let refreshSub = NSMenu()
        for sec in [1.0, 2.0, 3.0, 5.0, 10.0] {
            let it = NSMenuItem(
                title: sec == 1 ? "1 second" : "\(Int(sec)) seconds",
                action: #selector(setRefreshRate(_:)),
                keyEquivalent: ""
            )
            it.representedObject = sec
            it.target = self
            if sec == refreshInterval { it.state = .on }
            refreshSub.addItem(it)
        }
        let refreshItem = NSMenuItem(title: "Refresh Rate", action: nil, keyEquivalent: "")
        refreshItem.submenu = refreshSub
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLoginItem), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(loginItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        statusItem.menu = menu
    }

    // MARK: Update

    private func updateTemperature() {
        let readings = reader.readAll()

        // Status bar — show hottest die temperature (prefer tdie* over tdev*)
        let dieReadings = readings.filter { $0.name.contains("tdie") }
        let best = dieReadings.isEmpty ? readings.max(by: { $0.celsius < $1.celsius }) : dieReadings.max(by: { $0.celsius < $1.celsius })

        if let btn = statusItem.button {
            if let r = best {
                let val = convert(r.celsius)
                let unit = useCelsius ? "°C" : "°F"
                btn.title = String(format: "%.0f%@", val, unit)
                btn.toolTip = "\(r.name): \(String(format: "%.1f", val))\(unit)"
            } else {
                btn.title = "N/A"
                btn.toolTip = "No temperature data"
            }
        }

        // Rebuild sensor rows
        sensorMenuItems.forEach { menu.removeItem($0) }
        sensorMenuItems.removeAll()

        if readings.isEmpty {
            let it = NSMenuItem(title: "  No sensors found", action: nil, keyEquivalent: "")
            it.isEnabled = false
            sensorMenuItems.append(it)
        } else {
            for r in readings.sorted(by: { $0.celsius > $1.celsius }) {
                let it = NSMenuItem(title: "", action: nil, keyEquivalent: "")
                it.isEnabled = false
                it.attributedTitle = makeRow(name: r.name, celsius: r.celsius)
                sensorMenuItems.append(it)
            }
        }

        for (offset, it) in sensorMenuItems.enumerated() {
            menu.insertItem(it, at: sensorsInsertIndex + offset)
        }
    }

    private func makeRow(name: String, celsius: Double) -> NSAttributedString {
        let val = convert(celsius)
        let unit = useCelsius ? "°C" : "°F"
        let color: NSColor = val > (useCelsius ? 85 : 185) ? .systemRed
            : val > (useCelsius ? 70 : 158) ? .systemOrange
            : .labelColor

        let str = NSMutableAttributedString()
        str.append(NSAttributedString(
            string: "  \(name.padding(toLength: 14, withPad: " ", startingAt: 0))  ",
            attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                         .foregroundColor: NSColor.secondaryLabelColor]
        ))
        str.append(NSAttributedString(
            string: String(format: "%.1f%@", val, unit),
            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                         .foregroundColor: color]
        ))
        return str
    }

    private func convert(_ celsius: Double) -> Double {
        useCelsius ? celsius : celsius * 9 / 5 + 32
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            self?.updateTemperature()
        }
    }

    @objc private func toggleUnit() {
        useCelsius.toggle()
        menu.items.first { $0.action == #selector(toggleUnit) }?.title = useCelsius ? "Switch to °F" : "Switch to °C"
        updateTemperature()
    }

    @objc private func setRefreshRate(_ sender: NSMenuItem) {
        guard let interval = sender.representedObject as? Double else { return }
        refreshInterval = interval
        sender.menu?.items.forEach { $0.state = .off }
        sender.state = .on
        startTimer()
    }
}

// MARK: - Entry Point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
