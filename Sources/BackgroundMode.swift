import AppKit
import Foundation
import ServiceManagement

/// Launch at login, for people who keep the menu bar monitor on. Registration goes through
/// the system's own list (System Settings → General → Login Items); nothing is installed elsewhere.
@MainActor final class LoginItemSettings: ObservableObject {
    static let shared = LoginItemSettings()
    @Published private(set) var enabled = false
    /// Registered, but switched off or not yet allowed in System Settings.
    @Published private(set) var needsApproval = false
    @Published var failure: String?
    /// Check binaries and interface harnesses have no app bundle to register.
    static var canManage: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }
    init() { refresh() }
    func refresh() {
        guard Self.canManage else { enabled = false; needsApproval = false; return }
        let status = SMAppService.mainApp.status
        enabled = status == .enabled || status == .requiresApproval
        needsApproval = status == .requiresApproval
    }
    func set(_ value: Bool) {
        guard Self.canManage else { failure = "只有安装后的轻扫可以设为登录时启动。"; return }
        do {
            if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            failure = nil
        } catch { failure = "无法更改登录项：" + error.localizedDescription }
        refresh()
    }
    /// True when macOS started the app as a login item rather than the person opening it.
    /// Valid only while the launch event is being handled.
    static var launchedAsLoginItem: Bool {
        // 'oapp' kAEOpenApplication, 'prdt' keyAEPropData, 'lgit' keyAELaunchedAsLogInItem.
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == 0x6f61_7070 else { return false }
        return event.paramDescriptor(forKeyword: 0x7072_6474)?.enumCodeValue == 0x6c67_6974
    }
}

/// With the menu bar monitor on, closing the last window leaves only the menu bar item:
/// the Dock icon goes away and comes back when a window opens again.
enum DockPresence {
    static func wantsDockIcon(windowVisible: Bool, menuBarMonitor: Bool) -> Bool { windowVisible || !menuBarMonitor }
    @MainActor static var hasVisibleWindow: Bool {
        NSApplication.shared.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) && !($0 is NSPanel) }
    }
    @MainActor static func update(menuBarMonitor: Bool) {
        let wanted: NSApplication.ActivationPolicy = wantsDockIcon(windowVisible: hasVisibleWindow, menuBarMonitor: menuBarMonitor) ? .regular : .accessory
        if NSApplication.shared.activationPolicy() != wanted { NSApplication.shared.setActivationPolicy(wanted) }
    }
}

/// One free-space reading every few hours, kept on this Mac only, so the growth view has a
/// timeline between storage analyses.
struct FreeSpaceSample: Codable, Identifiable, Equatable {
    var id: Date { date }
    let date: Date
    let free: Int64
    let total: Int64
    var used: Int64 { max(0, total - free) }
}
struct FreeSpaceHistory {
    static let minimumInterval: TimeInterval = 6 * 3600
    static let limit = 730
    private(set) var samples: [FreeSpaceSample] = []
    init(samples: [FreeSpaceSample] = []) { self.samples = Array(samples.sorted { $0.date < $1.date }.suffix(Self.limit)) }
    /// Returns true when a reading was added.
    @discardableResult mutating func record(free: Int64, total: Int64, at date: Date = Date()) -> Bool {
        guard total > 0, free >= 0, free <= total else { return false }
        if let last = samples.last, date.timeIntervalSince(last.date) < Self.minimumInterval { return false }
        samples.append(FreeSpaceSample(date: date, free: free, total: total))
        if samples.count > Self.limit { samples.removeFirst(samples.count - Self.limit) }
        return true
    }
}

/// Running totals that outlive cleared history records.
struct CleanupTotals: Codable, Equatable {
    /// Files Stowfin moved to the Trash that were later emptied from it, and whose records were cleared.
    var clearedBytes: Int64 = 0
    var clearedCount = 0
    mutating func add(_ records: [TrashRecord]) {
        clearedCount += records.count
        clearedBytes = records.reduce(clearedBytes) { boundedBytes($0, $1.bytes) }
    }
}
