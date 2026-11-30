import AppKit
import Foundation
import Darwin

/// 1.10 review fixes: history files are never overwritten when unreadable, Beta builds see
/// final releases, background checks are bounded, and the new read-only explainers never
/// move anything or weaken the selection rules.
@main struct Release110Tests {
    @MainActor static func main() async throws {
        setbuf(stdout, nil); _ = NSApplication.shared
        let fm = FileManager.default
        let base = URL(fileURLWithPath: "/Users/Shared").appendingPathComponent("qingsweep-r110-" + UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: base.appendingPathComponent("locked").path); try? fm.removeItem(at: base) }
        var count = 0
        func check(_ value: @autoclosure () -> Bool, _ name: String) {
            guard value() else { fputs("FAIL: \(name)\n", stderr); exit(1) }
            count += 1
            print("PASS: \(name)")
        }
        @discardableResult func file(_ path: String, bytes: Int = 4096, daysOld: Double = 0) throws -> URL {
            let url = base.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 0x1a, count: bytes).write(to: url)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -daysOld * 86_400)], ofItemAtPath: url.path)
            return url
        }
        func age(_ path: String, days: Double) throws {
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -days * 86_400)], ofItemAtPath: base.appendingPathComponent(path).path)
        }
        func record(_ id: UUID = UUID()) -> TrashRecord {
            TrashRecord(id: id, original: base.appendingPathComponent("a"), trashed: base.appendingPathComponent(".Trash/a"), bytes: 1, date: Date(), stamp: nil)
        }

        // Saved lists: unreadable files are moved aside, never overwritten.
        let missing = SavedList<TrashRecord>.load(base.appendingPathComponent("none.json"))
        check(missing.values.isEmpty && missing.preserved == nil && !missing.blocked, "a missing history file loads as empty")
        let duplicate = UUID()
        let listURL = base.appendingPathComponent("list/history.json")
        try fm.createDirectory(at: listURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode([record(duplicate), record(duplicate), record()]).write(to: listURL)
        let deduped = SavedList<TrashRecord>.load(listURL)
        check(deduped.values.count == 2 && deduped.values.first?.id == duplicate, "duplicate record ids keep the first entry")
        try Data("{not json".utf8).write(to: listURL)
        let damaged = SavedList<TrashRecord>.load(listURL)
        check(damaged.values.isEmpty && !damaged.blocked && damaged.preserved != nil, "an unreadable history file is set aside")
        check(!fm.fileExists(atPath: listURL.path) && (try? Data(contentsOf: damaged.preserved!)) == Data("{not json".utf8), "the set-aside copy keeps the original bytes")
        try Data("{also bad".utf8).write(to: listURL)
        let second = SavedList<TrashRecord>.load(listURL)
        check(second.preserved != nil && second.preserved != damaged.preserved, "a second unreadable file never replaces the first copy")
        let lockedURL = base.appendingPathComponent("locked/history.json")
        try fm.createDirectory(at: lockedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{bad".utf8).write(to: lockedURL)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedURL.deletingLastPathComponent().path)
        let locked = SavedList<TrashRecord>.load(lockedURL)
        check(locked.blocked && locked.preserved == nil && fm.fileExists(atPath: lockedURL.path), "when the file cannot be set aside, saving is blocked and the file stays")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedURL.deletingLastPathComponent().path)

        // The model reports a set-aside history file and keeps the copy.
        let modelHome = base.appendingPathComponent("home")
        let support = modelHome.appendingPathComponent("Library/Application Support/QingSweep")
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try Data("garbage".utf8).write(to: support.appendingPathComponent("history.json"))
        let model = AppModel(home: modelHome, loadSavedScan: false, startTimer: false)
        let kept = (try? fm.contentsOfDirectory(atPath: support.path))?.filter { $0.hasPrefix("history.unreadable-") } ?? []
        check(model.history.isEmpty && !model.savedRecordsBlocked && kept.count == 1, "an unreadable history file is kept beside the new one")
        check(model.message?.contains(kept.first ?? "?") == true, "the person is told where the unreadable history went")

        // Background checks.
        check(!AppModel.shouldSampleOnTimer(windowVisible: false, menuMonitor: false), "nothing is sampled while hidden without the menu bar monitor")
        check(AppModel.shouldSampleOnTimer(windowVisible: false, menuMonitor: true) && AppModel.shouldSampleOnTimer(windowVisible: true, menuMonitor: false), "a visible window or the menu bar monitor keeps sampling")
        let now = Date()
        check(AppModel.recordsCheckDue(lastChecked: nil, now: now, showingHistory: false), "records are checked the first time")
        check(!AppModel.recordsCheckDue(lastChecked: now.addingTimeInterval(-60), now: now, showingHistory: false), "records are not re-checked every 15 seconds")
        check(AppModel.recordsCheckDue(lastChecked: now.addingTimeInterval(-60), now: now, showingHistory: true), "Cleanup History always shows fresh restore states")
        check(AppModel.recordsCheckDue(lastChecked: now.addingTimeInterval(-AppModel.recordCheckInterval), now: now, showingHistory: false), "records are re-checked after the interval")
        let states = AppModel.restoreStates(for: [record(duplicate), record(duplicate)], policy: SafetyPolicy(home: base))
        check(states.count == 1, "duplicate record ids do not trap when restore states are built")
        let growthA = GrowthSnapshot(id: UUID(), date: now.addingTimeInterval(-86_400), coverage: "c", values: [GrowthValue(id: "x", title: "X", bytes: 1, folder: nil), GrowthValue(id: "x", title: "X", bytes: 2, folder: nil)])
        let growthB = GrowthSnapshot(id: UUID(), date: now, coverage: "c", values: [GrowthValue(id: "x", title: "X", bytes: 5_000_000_000, folder: nil)])
        let changes = GrowthHistory.changes(from: growthA, to: growthB)
        check(changes.count == 1 && changes[0].before == 1, "duplicate growth ids do not trap and keep the first value")
        check(SpaceAlerts.growthSummary(changes, days: 7)?.contains("X") == true, "a meaningful growth names where it came from")
        check(SpaceAlerts.growthSummary([GrowthChange(id: "y", title: "Y", before: 0, after: 10_000, folder: nil)], days: 7) == nil, "small growth is not reported")
        check(SpaceAlerts.lowSpaceDue(free: 5_000_000_000, lastSent: nil, now: now), "low space is reported")
        check(!SpaceAlerts.lowSpaceDue(free: 5_000_000_000, lastSent: now.addingTimeInterval(-3600), now: now), "low space is reported at most daily")
        check(!SpaceAlerts.lowSpaceDue(free: 50_000_000_000, lastSent: nil, now: now) && !SpaceAlerts.lowSpaceDue(free: 0, lastSent: nil, now: now), "enough or unknown free space is not reported")
        check(!SpaceAlertCenter(defaults: UserDefaults(suiteName: "QingSweep.R110." + UUID().uuidString)!).enabled, "low-space reminders are off by default")

        // Update check: Beta builds are offered the final release of the same version.
        let releases = #"""
        [{"tag_name":"v1.9.0-beta","name":"Stowfin 1.9.0 Beta","html_url":"https://github.com/FishyJ10312/Stowfin/releases/tag/v1.9.0-beta","draft":false,"prerelease":true},
         {"tag_name":"v1.9.0","name":"Stowfin 1.9.0","html_url":"https://github.com/FishyJ10312/Stowfin/releases/tag/v1.9.0","draft":false,"prerelease":false}]
        """#
        let final = try UpdateCheck.newerRelease(than: "1.9.0", currentIsPrerelease: true, in: Data(releases.utf8))
        check(final?.version == "1.9.0" && final?.prerelease == false, "a 1.9.0 Beta build is offered 1.9.0")
        let sameFinal = try UpdateCheck.newerRelease(than: "1.9.0", currentIsPrerelease: false, in: Data(releases.utf8))
        check(sameFinal == nil, "a final build is not offered its own version")
        let betaOnly = #"[{"tag_name":"v1.9.0-beta","name":"b","html_url":"https://github.com/FishyJ10312/Stowfin/releases/tag/v1.9.0-beta","draft":false,"prerelease":true}]"#
        let sameBeta = try UpdateCheck.newerRelease(than: "1.9.0", currentIsPrerelease: true, in: Data(betaOnly.utf8))
        check(sameBeta == nil, "a Beta build is not offered its own Beta")
        let olderFinal = try UpdateCheck.newerRelease(than: "1.10.0", currentIsPrerelease: true, in: Data(releases.utf8))
        check(olderFinal == nil, "an older final release is not offered")
        let beta = UpdateChecker(defaults: UserDefaults(suiteName: "QingSweep.R110." + UUID().uuidString)!, currentVersion: "1.9.0", currentIsPrerelease: true) { Data(releases.utf8) }
        check(beta.displayCurrentVersion == "1.9.0 Beta", "the sidebar shows the Beta channel")

        // Running apps that cleanup would quit are listed once.
        let cacheItem = ScanItem(url: base.appendingPathComponent("x"), root: base, stamp: FileStamp.read(try file("blocker.bin"))!,
                                 assessment: FileAssessment(category: .cache, disposition: .conditional, owner: "Chrome", group: "g", reason: "r", evidence: "e", ruleID: "cache-chrome", blockingAppIDs: ["com.google.Chrome"], needsClosedApps: true))
        let blockers = AppModel.runningBlockers(for: [cacheItem, cacheItem], running: [CleanupBlocker(id: "com.google.Chrome", name: "Chrome"), CleanupBlocker(id: "com.google.Chrome", name: "Chrome"), CleanupBlocker(id: "com.other", name: "Other")])
        check(blockers == [CleanupBlocker(id: "com.google.Chrome", name: "Chrome")], "review lists each running app it would quit once")

        // New cache rules.
        let classifier = FileClassifier(policy: SafetyPolicy(home: base), context: InspectionContext())
        func assess(_ path: String, daysOld: Double = 10) throws -> FileAssessment {
            let url = try file(path, bytes: 2_000_000, daysOld: daysOld)
            return classifier.assess(url, stamp: FileStamp.read(url)!)
        }
        let yarn = try assess("Library/Caches/Yarn/v6/npm-left-pad-1.3.0-abc123-integrity/node_modules/left-pad/package.json")
        check(yarn.requiresIndividualConfirmation, "extracted package caches with project markers stay protected as projects")
        let spotify = try assess("Library/Caches/com.spotify.client/Data/ab/abcdef0123456789.file")
        check(spotify.ruleID == "cache-spotify" && spotify.disposition == .conditional && spotify.blockingAppIDs == ["com.spotify.client"], "Spotify streaming cache is optional and waits for Spotify to quit")
        let spotifyOther = try assess("Library/Caches/com.spotify.client/fsCachedData/x.bin")
        check(spotifyOther.ruleID != "cache-spotify", "Spotify files outside Data are not matched")
        let derived = try assess("Library/Developer/Xcode/DerivedData/App-abc/Build/Intermediates.noindex/App.build/x.o")
        check(derived.ruleID == "cache-xcode-intermediates" && CleanupScope.forAssessment(derived) == .optional, "Xcode intermediates are an optional choice")
        let cachedPhoto = try assess("Library/Caches/com.spotify.client/Data/ab/photo.jpg")
        check(cachedPhoto.requiresIndividualConfirmation, "media inside a cache still needs individual confirmation")

        // System Data explainer: measured, never changed.
        struct FakeCommands: ToolCommandRunning {
            func run(_ executable: String, _ arguments: [String], cancellation: ScanCancellation?) throws -> ToolCommandResult {
                ToolCommandResult(status: 0, output: "Snapshots for disk /:\ncom.apple.TimeMachine.2026-11-29-101010.local\ncom.apple.TimeMachine.2026-11-30-101010.local\n")
            }
        }
        check(SystemDataReport.localSnapshotCount(fromListing: "Snapshots for disk /:\ncom.apple.TimeMachine.2026-11-29-101010.local\n") == 1, "local snapshots are counted from tmutil output")
        let backup = try file("Library/Application Support/MobileSync/Backup/0000-device/Manifest.db", bytes: 300_000)
        try file("Library/Developer/Xcode/iOS DeviceSupport/17.0 (21A1)/Symbols/dyld", bytes: 200_000)
        var snapshot = SystemSnapshot(); snapshot.diskFree = 10_000_000_000; snapshot.diskAvailableIncludingPurgeable = 30_000_000_000; snapshot.swap = 1_000_000
        let entries = SystemDataReport.collect(home: base, snapshot: snapshot, commands: FakeCommands())
        check(entries.contains { $0.id == "ios-backups" && ($0.bytes ?? 0) >= 300_000 }, "device backups are measured")
        check(entries.contains { $0.id == "device-support" } && entries.contains { $0.id == "local-snapshots" } && entries.contains { $0.id == "swap" }, "snapshots, device support and swap are explained")
        check(entries.first { $0.id == "purgeable" }?.bytes == 20_000_000_000 && snapshot.diskPurgeable == 20_000_000_000, "purgeable space is the Finder figure minus free space")
        check(!entries.contains { $0.id == "docker" }, "missing folders are not listed")
        check(fm.fileExists(atPath: backup.path), "explaining System Data never removes files")

        // Dependency folders in inactive projects.
        try file("Developer/old-web/package.json", daysOld: 400)
        try file("Developer/old-web/node_modules/lib/index.js", bytes: 500_000, daysOld: 400)
        try file("Developer/old-web/node_modules/lib/node_modules/inner/index.js", bytes: 1000, daysOld: 400)
        try age("Developer/old-web/node_modules", days: 400)
        try file("Developer/new-web/package.json")
        try file("Developer/new-web/node_modules/lib/index.js", bytes: 500_000)
        try file("Developer/old-rust/Cargo.toml", daysOld: 400)
        try file("Developer/old-rust/target/debug/app", bytes: 400_000, daysOld: 400)
        try file("Developer/not-rust/target/model.bin", bytes: 400_000, daysOld: 400)
        try file("Developer/not-rust/notes.txt", daysOld: 400)
        try file("Developer/group/old-py/main.py", daysOld: 400)
        try file("Developer/group/old-py/.venv/pyvenv.cfg", daysOld: 400)
        try file("Developer/group/old-py/.venv/lib/site.py", bytes: 100_000, daysOld: 400)
        try age("Developer/group/old-py/.venv", days: 400)
        let found = StaleDependencyFinder.find(home: base, roots: [base.appendingPathComponent("Developer")], unusedDays: 90)
        let names = Set(found.items.map { $0.project.lastPathComponent + "/" + $0.folder.lastPathComponent })
        check(found.complete && names == ["old-web/node_modules", "old-rust/target", "old-py/.venv"], "only dependency folders of inactive projects are listed (got \(names))")
        check(found.items.first { $0.folder.lastPathComponent == "node_modules" }.map { $0.bytes >= 500_000 && $0.rebuild == "npm install" } == true, "dependency folders carry their size and rebuild command")
        check(fm.fileExists(atPath: base.appendingPathComponent("Developer/old-web/node_modules/lib/index.js").path), "finding dependency folders never removes them")

        // Diagnostics carry no paths.
        let report = Diagnostics.report(version: "1.9.0 Beta", build: "23", fullDiskAccess: false, scanLabel: "常用位置", itemCount: 3, historyCount: 1,
                                        issues: ["无法读取：" + base.path + "/Secret Project/clip.mov", "/Volumes/Backup/私人/a.txt：权限不足"], home: base.path)
        check(!report.contains(base.path) && !report.contains("Secret Project") && !report.contains("/Volumes/Backup"), "diagnostics remove file names and paths")
        check(report.contains("1.9.0 Beta") && report.contains("Full Disk Access: no"), "diagnostics keep the version and access state")

        // First-run guide appears once.
        let suite = "QingSweep.R110.onboarding." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try fm.createDirectory(at: base.appendingPathComponent("fresh"), withIntermediateDirectories: true)
        let fresh = AppModel(home: base.appendingPathComponent("fresh"), loadSavedScan: false, startTimer: false)
        fresh.showOnboardingIfNeeded(defaults: defaults, isApplicationBundle: false)
        check(!fresh.showingOnboarding, "interface harnesses outside the app bundle skip the guide")
        fresh.showOnboardingIfNeeded(defaults: defaults, isApplicationBundle: true)
        check(fresh.showingOnboarding, "the first-run guide appears on first launch")
        fresh.finishOnboarding(scan: false, defaults: defaults)
        fresh.showOnboardingIfNeeded(defaults: defaults, isApplicationBundle: true)
        check(!fresh.showingOnboarding && !fresh.scanning, "the guide appears once and skipping it starts no scan")

        // New interface text is translated.
        let catalog = try TranslationCatalog(url: URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Resources/Translations.json"))
        check(catalog.text("开始扫描", language: .english) == "Start Scan" && catalog.text("系统数据与其他占用", language: .english) == "System Data and Other Space", "new labels have English text")
        check(catalog.text("含可清除空间共 42.1 GB，与 Finder 显示一致", language: .english) == "42.1 GB including purgeable space, as Finder shows it", "the Finder free-space line translates with its value")
        print("\(count) release 1.10 checks passed")
    }
}
