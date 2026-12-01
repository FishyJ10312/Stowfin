import Foundation
import UserNotifications

/// Space reminders. Both are off unless the person turns them on, and neither sends anything off the Mac.
enum SpaceAlerts {
    static let lowSpaceThreshold: Int64 = 20_000_000_000
    /// Thresholds offered in Settings, in GB. Anything else falls back to the default.
    static let thresholdChoices = [5, 10, 20, 50, 100]
    static let defaultThresholdGB = 20
    static func thresholdBytes(gigabytes: Int) -> Int64 {
        Int64(thresholdChoices.contains(gigabytes) ? gigabytes : defaultThresholdGB) * 1_000_000_000
    }
    static let minimumInterval: TimeInterval = 86_400
    /// "In the last 7 days usage grew by 12 GB, mostly Xcode and Docker." Nil when nothing grew meaningfully.
    static func growthSummary(_ changes: [GrowthChange], days: Int, minimum: Int64 = 1_000_000_000) -> String? {
        let grown = changes.filter { $0.delta > 0 }.sorted { $0.delta > $1.delta }
        let total = grown.reduce(Int64(0)) { $0 + $1.delta }
        guard total >= minimum else { return nil }
        let names = grown.prefix(2).map(\.title).joined(separator: "、")
        return "过去 \(days) 天多用了 \(formatBytes(total))，主要来自 \(names)"
    }
    /// Whether a low-space reminder is due: below the threshold and none sent within the interval.
    static func lowSpaceDue(free: Int64, lastSent: Date?, now: Date = Date(), threshold: Int64 = lowSpaceThreshold) -> Bool {
        free > 0 && free < threshold && (lastSent.map { now.timeIntervalSince($0) >= minimumInterval } ?? true)
    }
}

@MainActor final class SpaceAlertCenter: ObservableObject {
    static let shared = SpaceAlertCenter()
    static let enabledKey = "QingSweep.lowSpaceAlerts"
    static let lastSentKey = "QingSweep.lowSpaceAlertSent"
    static let thresholdKey = "QingSweep.lowSpaceThresholdGB"
    private let defaults: UserDefaults
    @Published var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: Self.enabledKey)
            if enabled, Self.canNotify { UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in } }
        }
    }
    /// Reminder threshold in GB, one of `SpaceAlerts.thresholdChoices`.
    @Published var thresholdGB: Int { didSet { defaults.set(thresholdGB, forKey: Self.thresholdKey) } }
    var thresholdBytes: Int64 { SpaceAlerts.thresholdBytes(gigabytes: thresholdGB) }
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults; enabled = defaults.bool(forKey: Self.enabledKey)
        let saved = defaults.integer(forKey: Self.thresholdKey)
        thresholdGB = SpaceAlerts.thresholdChoices.contains(saved) ? saved : SpaceAlerts.defaultThresholdGB
    }
    /// Command-line check binaries have no bundle; notifications need one.
    static var canNotify: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }
    func consider(_ snapshot: SystemSnapshot, now: Date = Date()) {
        guard enabled, Self.canNotify,
              SpaceAlerts.lowSpaceDue(free: snapshot.diskFree, lastSent: defaults.object(forKey: Self.lastSentKey) as? Date, now: now, threshold: thresholdBytes) else { return }
        defaults.set(now, forKey: Self.lastSentKey)
        let content = UNMutableNotificationContent()
        content.title = L("磁盘可用空间较少")
        content.body = L("启动磁盘只剩 " + formatBytes(snapshot.diskFree) + "。打开轻扫查看哪些内容可以清理。")
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "low-space", content: content, trigger: nil))
    }
}
