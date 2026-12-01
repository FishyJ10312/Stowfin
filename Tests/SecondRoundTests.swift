import AppKit
import Foundation
import Darwin

/// Second-round improvements: configurable low-space threshold, background mode, clearing
/// unrestorable history, clone-aware duplicates and keep rules, growth across changed
/// coverage, wider uninstall leftovers, whole-rule ignoring, read-only app explainers,
/// release notes, folder drops and the folder space map. Fixtures live only under
/// /Users/Shared/qingsweep-r2-*; the real Trash is never used.
@main struct SecondRoundTests {
    @MainActor static func main() async throws {
        setbuf(stdout, nil); _ = NSApplication.shared
        let fm = FileManager.default
        let base = URL(fileURLWithPath: "/Users/Shared").appendingPathComponent("qingsweep-r2-" + UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        var count = 0
        func check(_ value: @autoclosure () throws -> Bool, _ name: String) {
            guard (try? value()) == true else { fputs("FAIL: \(name)\n", stderr); exit(1) }
            count += 1
            print("PASS: \(name)")
        }
        @discardableResult func file(_ path: String, bytes: Int = 4096, fill: UInt8 = 0x2b, daysOld: Double = 0) throws -> URL {
            let url = base.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: fill, count: bytes).write(to: url)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -daysOld * 86_400)], ofItemAtPath: url.path)
            return url
        }
        func item(_ url: URL, rule: String = "fixture", category: FileCategory = .cache, disposition: CleanupDisposition = .priority) -> ScanItem {
            ScanItem(url: url, root: base, stamp: FileStamp.read(url)!,
                     assessment: FileAssessment(category: category, disposition: disposition, owner: "Fixture", group: "夹具缓存", reason: "r", evidence: "e", ruleID: rule))
        }
        func settle(_ model: AppModel) async {
            for _ in 0..<800 {
                if !model.sampling && !model.busy { return }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
        }
        let now = Date()

        // Low-space threshold.
        check(SpaceAlerts.thresholdBytes(gigabytes: 50) == 50_000_000_000 && SpaceAlerts.thresholdBytes(gigabytes: 7) == 20_000_000_000, "only offered thresholds are used; anything else falls back to 20 GB")
        check(SpaceAlerts.lowSpaceDue(free: 30_000_000_000, lastSent: nil, now: now, threshold: 50_000_000_000) && !SpaceAlerts.lowSpaceDue(free: 30_000_000_000, lastSent: nil, now: now), "a higher threshold reminds earlier than the default")
        check(!SpaceAlerts.lowSpaceDue(free: 4_000_000_000, lastSent: now.addingTimeInterval(-3600), now: now, threshold: 5_000_000_000), "a custom threshold still reminds at most once a day")
        let suite = "qingsweep-r2-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = SpaceAlertCenter(defaults: defaults)
        check(center.thresholdGB == 20 && center.thresholdBytes == SpaceAlerts.lowSpaceThreshold, "the reminder threshold starts at the previous fixed 20 GB")
        center.thresholdGB = 100
        check(SpaceAlertCenter(defaults: defaults).thresholdGB == 100, "the chosen threshold survives relaunch")
        defaults.set(3, forKey: SpaceAlertCenter.thresholdKey)
        check(SpaceAlertCenter(defaults: defaults).thresholdGB == 20, "an unknown saved threshold is ignored")

        // Background mode.
        check(DockPresence.wantsDockIcon(windowVisible: true, menuBarMonitor: true) && DockPresence.wantsDockIcon(windowVisible: false, menuBarMonitor: false) && DockPresence.wantsDockIcon(windowVisible: true, menuBarMonitor: false), "the Dock icon stays while a window is open or the menu bar monitor is off")
        check(!DockPresence.wantsDockIcon(windowVisible: false, menuBarMonitor: true), "only the menu bar item is left once the last window closes")
        let login = LoginItemSettings()
        login.set(true)
        check(!LoginItemSettings.canManage && !login.enabled && login.failure != nil && !LoginItemSettings.launchedAsLoginItem, "a check binary never registers a login item")
        check(AppModel.dailyStorageUpdateDue(enabled: true, lastAnalysis: now.addingTimeInterval(-90_000), lastAttempt: nil, now: now), "the daily update is due a day after the last analysis")
        check(!AppModel.dailyStorageUpdateDue(enabled: false, lastAnalysis: now.addingTimeInterval(-90_000), lastAttempt: nil, now: now) && !AppModel.dailyStorageUpdateDue(enabled: true, lastAnalysis: nil, lastAttempt: nil, now: now) && !AppModel.dailyStorageUpdateDue(enabled: true, lastAnalysis: now.addingTimeInterval(-3600), lastAttempt: nil, now: now), "the daily update stays off by default, without a first analysis, and within a day")
        check(!AppModel.dailyStorageUpdateDue(enabled: true, lastAnalysis: now.addingTimeInterval(-90_000), lastAttempt: now.addingTimeInterval(-600), now: now), "a failed daily update is not retried every 15 seconds")

        // Free-space readings.
        var readings = FreeSpaceHistory()
        check(readings.record(free: 40, total: 100, at: now.addingTimeInterval(-86_400)) && !readings.record(free: 39, total: 100, at: now.addingTimeInterval(-86_000)), "free-space readings are at least six hours apart")
        check(readings.record(free: 30, total: 100, at: now) && !readings.record(free: 200, total: 100, at: now.addingTimeInterval(86_400)) && !readings.record(free: 1, total: 0, at: now.addingTimeInterval(86_400)), "impossible readings are not recorded")
        check(readings.samples.map(\.used) == [60, 70] && GrowthSeries.usedSpace(readings.samples).map(\.bytes) == [60, 70], "used space is plotted from the readings in order")
        var many = FreeSpaceHistory()
        for index in 0..<(FreeSpaceHistory.limit + 20) { many.record(free: 1, total: 2, at: now.addingTimeInterval(Double(index) * 7 * 3600)) }
        check(many.samples.count == FreeSpaceHistory.limit && FreeSpaceHistory(samples: many.samples.reversed()).samples.first?.date == many.samples.first?.date, "the reading history is bounded and loads in date order")

        // Growth across a coverage change.
        func value(_ id: String, _ bytes: Int64, partial: Bool? = false) -> GrowthValue { GrowthValue(id: id, title: id.uppercased(), bytes: bytes, folder: nil, partial: partial) }
        let first = GrowthSnapshot(id: UUID(), date: now.addingTimeInterval(-3 * 86_400), coverage: "a", values: [value("xcode", 10), value("docker", 5), value("mail", 7, partial: true)])
        let second = GrowthSnapshot(id: UUID(), date: now.addingTimeInterval(-2 * 86_400), coverage: "a", values: [value("xcode", 30), value("docker", 5), value("mail", 9, partial: true)])
        let widened = GrowthSnapshot(id: UUID(), date: now, coverage: "b", values: [value("xcode", 45), value("docker", 5), value("mail", 900), value("photos", 400)])
        let across = GrowthHistory.changes(from: second, to: widened)
        check(across.map(\.id) == ["xcode"] && across[0].delta == 15, "after a coverage change only apps fully read both times are compared")
        check(GrowthHistory.changes(from: first, to: second).map(\.id) == ["xcode", "mail"], "same-coverage records still compare every app")
        let legacy = try JSONDecoder().decode(GrowthValue.self, from: Data(#"{"id":"x","title":"X","bytes":3}"#.utf8))
        check(legacy.partial == nil && GrowthHistory.changes(from: GrowthSnapshot(id: UUID(), date: now, coverage: "a", values: [legacy]), to: GrowthSnapshot(id: UUID(), date: now, coverage: "b", values: [value("x", 9)])).isEmpty, "records saved before this version are never compared across coverage")
        var history = GrowthHistory(snapshots: [first, second])
        history.record(widened)
        check(history.comparison() == nil && history.looseComparison()?.0.id == second.id && history.looseComparison(days: 3)?.0.id == first.id, "a changed coverage still compares against the latest earlier record")
        let series = GrowthSeries.topOwners(GrowthHistory(snapshots: [first, second]), limit: 4)
        check(series.map(\.series) == ["XCODE", "MAIL", "XCODE", "MAIL"] && series.map(\.bytes) == [10, 7, 30, 9], "the chart follows the apps that grew, one point per record")
        check(GrowthSeries.topOwners(history).isEmpty && GrowthSeries.topOwners(GrowthHistory(snapshots: [first])).isEmpty, "the app chart waits for two records of the same coverage")

        // Whole-rule ignoring.
        let cacheA = item(try file("rules/a.cache"), rule: "cache-fixture"), cacheB = item(try file("rules/b.cache"), rule: "cache-fixture"), other = item(try file("rules/c.log"), rule: "log-fixture")
        var preferences = CleanupPreferences()
        preferences.ignoreRule("cache-fixture", title: "夹具缓存"); preferences.ignoreRule("", title: "空")
        check(preferences.isIgnored(cacheA) && preferences.isIgnored(cacheB) && !preferences.isIgnored(other) && preferences.ignoredRules == ["cache-fixture": "夹具缓存"], "ignoring a rule hides every item it produces and nothing else")
        check(!preferences.isIgnored(cacheA.url), "a hidden rule is not a path rule")
        let preferencesURL = base.appendingPathComponent("rules/preferences.json")
        try preferences.save(url: preferencesURL)
        check(try CleanupPreferences.load(url: preferencesURL) == preferences, "hidden rules survive a save and load")
        try Data(#"{"ignoredPaths":["/Folder"]}"#.utf8).write(to: preferencesURL)
        let older = try CleanupPreferences.load(url: preferencesURL)
        check(older.ignoredPaths == ["/Folder"] && older.ignoredRules.isEmpty, "an ignore list saved by an earlier version still loads")
        preferences.unignoreRule("cache-fixture")
        check(!preferences.isIgnored(cacheA) && preferences.ignoredRules.isEmpty, "a hidden rule can be shown again")
        let rulesModel = AppModel(home: base.appendingPathComponent("rules-home"), loadSavedScan: false, startTimer: false)
        await settle(rulesModel)
        rulesModel.items = [cacheA, cacheB, other]; rulesModel.selected = [cacheA.id, cacheB.id, other.id]
        rulesModel.ignoreRule(cacheA)
        check(rulesModel.items.count == 3 && rulesModel.selected == [other.id] && !rulesModel.isSelectedForReview(cacheB) && rulesModel.priorityBytes == other.bytes, "hiding a rule deselects its items but keeps them in the report")
        check(AppModel(home: base.appendingPathComponent("rules-home"), loadSavedScan: false, startTimer: false).preferences.ignoresRule("cache-fixture"), "the hidden rule is saved with the ignore list")
        rulesModel.unignoreRule("cache-fixture")
        check(!rulesModel.preferences.ignoresRule("cache-fixture") && rulesModel.selected == [other.id], "showing a rule again never reselects its items")

        // Duplicate keep rules and clone-aware estimates.
        let newest = item(try file("dups/keep/new.bin", bytes: 8192, daysOld: 1)), middle = item(try file("dups/b/mid.bin", bytes: 8192, daysOld: 10)), oldest = item(try file("dups/a/old.bin", bytes: 8192, daysOld: 100))
        let lone = item(try file("dups/a/x.bin", bytes: 8192, daysOld: 5)), twin = item(try file("dups/b/y.bin", bytes: 8192, daysOld: 6))
        let groups = [DuplicateGroup(id: "one", files: [oldest, middle, newest]), DuplicateGroup(id: "two", files: [lone, twin])]
        check(DuplicateFinder.selection(groups: groups, keep: .newest) == [oldest.id, middle.id, twin.id], "keep-newest selects every older copy")
        check(DuplicateFinder.selection(groups: groups, keep: .oldest) == [middle.id, newest.id, lone.id], "keep-oldest selects every newer copy")
        check(DuplicateFinder.selection(groups: groups, keep: .inFolder(base.appendingPathComponent("dups/keep"))) == [oldest.id, middle.id], "keep-in-folder leaves groups with no copy in that folder alone")
        check(DuplicateFinder.selection(groups: groups, keep: .inFolder(base.appendingPathComponent("dups"))).isEmpty, "a rule never selects every copy of a group")
        let bySelection = DuplicateFinder.selection(groups: groups, keep: .newest)
        check((try? DuplicateFinder.guards(groups: groups, selected: bySelection))?.count == 3, "a rule selection always leaves a retained copy to guard")
        var shared = DuplicateGroup(id: "clones", files: [oldest, middle, newest])
        shared.privateBytes = [oldest.id: 0, middle.id: 0]; shared.cloneIDs = [oldest.id: 9, middle.id: 9, newest.id: 4]
        check(shared.reclaimable(oldest) == 0 && shared.reclaimable(newest) == newest.bytes && shared.copyBytes == newest.bytes && shared.reclaimable(selected: [oldest.id, middle.id]) == 0, "space shared by clones is not counted as savings")
        check(shared.sharesStorage(oldest) && !shared.sharesStorage(newest) && shared.isClone(middle) && !shared.isClone(newest), "clones are marked; an independent copy is not")
        var reply = [UInt8](repeating: 0, count: 64)
        func put<T: FixedWidthInteger>(_ value: T, at offset: Int) { withUnsafeBytes(of: value.littleEndian) { for (index, byte) in $0.enumerated() { reply[offset + index] = byte } } }
        put(UInt32(40), at: 0); put(UInt32(0x108), at: 20); put(Int64(12_288), at: 24); put(UInt64(77), at: 32)
        check(CloneInfo.parse(reply) == CloneInfo(privateBytes: 12_288, cloneID: 77), "the attribute reply is read as private size then clone id")
        put(UInt32(32), at: 0); put(UInt32(0x8), at: 20)
        check(CloneInfo.parse(reply) == CloneInfo(privateBytes: 12_288, cloneID: nil), "a reply without a clone id still gives the private size")
        put(UInt32(0x100), at: 20)
        check(CloneInfo.parse(reply) == nil && CloneInfo.parse([UInt8](repeating: 0, count: 8)) == nil && CloneInfo.read(base.appendingPathComponent("missing")) == nil, "a reply without the private size, a short reply or a missing file gives no estimate")
        var volume = statfs()
        let mounted = statfs(base.path, &volume) == 0
        let kind = withUnsafeBytes(of: &volume.f_fstypename) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        let apfs = mounted && kind == "apfs"
        if apfs {
            let source = base.appendingPathComponent("clones/source.bin")
            try fm.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
            var random = Data(count: 1_048_576)
            random.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
            let handle = fm.createFile(atPath: source.path, contents: random) ? try FileHandle(forWritingTo: source) : nil
            try handle?.synchronize(); try handle?.close()
            let clone = base.appendingPathComponent("clones/clone.bin"), copy = base.appendingPathComponent("clones/zcopy.bin")
            check(clonefile(source.path, clone.path, 0) == 0, "the fixture clone is created")
            try random.write(to: copy)
            let copyHandle = try FileHandle(forWritingTo: copy); try copyHandle.synchronize(); try copyHandle.close()
            let result = DuplicateFinder.scan(roots: [source.deletingLastPathComponent()], home: base, cancellation: ScanCancellation())
            check(result.groups.count == 1 && result.groups[0].files.map { $0.url.lastPathComponent } == ["clone.bin", "source.bin", "zcopy.bin"], "a file, its clone and an independent copy form one duplicate group")
            if let group = result.groups.first {
                let files = group.files
                check(group.privateBytes.count == 3, "every copy reports the space it alone occupies")
                check(group.sharesStorage(files[0]) && group.sharesStorage(files[1]) && !group.sharesStorage(files[2]), "the clone pair shares storage; the independent copy does not")
                check(group.reclaimable(files[1]) < files[1].bytes / 2 && group.reclaimable(files[2]) >= files[2].bytes / 2, "removing a clone frees far less than its listed size")
                check(group.copyBytes < files[1].bytes + files[2].bytes, "the group estimate no longer counts clone-shared space twice")
                if !group.cloneIDs.isEmpty { check(group.isClone(files[0]) && group.isClone(files[1]) && !group.isClone(files[2]), "clone identifiers match only for the clone pair") }
            }
        } else { print("NOTE: fixture volume is not APFS; live clone checks skipped") }

        // Uninstall leftovers.
        let appID = "com.fixture.editor", home = base.appendingPathComponent("apps-home")
        check(ManagedLocations.groupContainerMatches("group.com.fixture.editor", id: appID) && ManagedLocations.groupContainerMatches("ABCDE12345.com.fixture.editor", id: appID) && ManagedLocations.groupContainerMatches("ABCDE12345.group.com.fixture.editor.shared", id: appID), "group containers named after the app are recognised")
        check(!ManagedLocations.groupContainerMatches("group.com.fixture.editor2", id: appID) && !ManagedLocations.groupContainerMatches("com.fixture.editor", id: appID) && !ManagedLocations.groupContainerMatches("group.com.fixture.other", id: "com.fixture") && !ManagedLocations.groupContainerMatches("abcde12345.com.fixture.editor", id: appID), "similar names, bare identifiers and vendor-wide prefixes are not claimed")
        check(ManagedLocations.launchAgentMatches("com.fixture.editor.plist", id: appID) && ManagedLocations.launchAgentMatches("com.fixture.editor.helper.plist", id: appID) && !ManagedLocations.launchAgentMatches("com.fixture.editorial.plist", id: appID) && !ManagedLocations.launchAgentMatches("com.fixture.editor", id: appID) && !ManagedLocations.launchAgentMatches("com.apple.finder.plist", id: "com.apple.finder"), "launch agents match by identifier, never by a longer word or a system identifier")
        func make(_ path: String, directory: Bool = true) throws -> URL {
            let url = home.appendingPathComponent(path)
            if directory { try fm.createDirectory(at: url, withIntermediateDirectories: true); try Data(repeating: 1, count: 2048).write(to: url.appendingPathComponent("data.bin")) }
            else { try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(repeating: 1, count: 512).write(to: url) }
            return url
        }
        let scripts = try make("Library/Application Scripts/" + appID), webkit = try make("Library/WebKit/" + appID)
        let group = try make("Library/Group Containers/group." + appID), agent = try make("Library/LaunchAgents/" + appID + ".agent.plist", directory: false)
        let foreign = try make("Library/Group Containers/group.com.fixture.other")
        for url in [scripts, webkit, group, agent] { check(ManagedLocations.permits(url, id: appID, home: home), "uninstall may offer " + url.deletingLastPathComponent().lastPathComponent) }
        check(!ManagedLocations.permits(foreign, id: appID, home: home) && !ManagedLocations.permits(group.appendingPathComponent("data.bin"), id: appID, home: home) && !ManagedLocations.permits(home.appendingPathComponent("Library/LaunchAgents"), id: appID, home: home), "another app's container, a file inside one and the folders themselves stay off limits")
        try fm.removeItem(at: group)
        check(ManagedLocations.permits(group, id: appID, home: home), "a moved group container can still be validated for restore")
        _ = try make("Library/Group Containers/group." + appID)
        let inspection = AppInventory.inspect(InstalledApplication(path: home.appendingPathComponent("Applications/Editor.app").path, id: appID, name: "Editor", version: "1", build: "1"), home: home, cancellation: ScanCancellation())
        check(Set(inspection.items.map(\.url.path)) == Set([scripts, webkit, group, agent].map(\.path)) && inspection.issues.isEmpty, "inspecting an app lists its scripts, web data, group container and launch agent, and nothing else")
        let orphan = try make("Library/Containers/org.gone.viewer"), helper = try make("Library/Containers/com.fixture.editor.ShareExtension"), state = try make("Library/Saved Application State/org.gone.viewer.savedState")
        let leftovers = AppInventory.possibleLeftovers(home: home, installed: [InstalledApplication(path: "/Applications/Editor.app", id: appID, name: "Editor", version: "1", build: "1")], cancellation: ScanCancellation())
        check(Set(leftovers.0.map(\.url.path)) == [orphan.path, state.path] && leftovers.0.allSatisfy { $0.bundleID == "org.gone.viewer" }, "leftovers now include containers and window state of apps that are gone")
        check(!leftovers.0.contains { [helper.path, scripts.path, webkit.path].contains($0.url.path) }, "an installed app's own folders and its extensions are not leftovers")
        check(fm.fileExists(atPath: orphan.path) && fm.fileExists(atPath: group.path), "listing leftovers moves nothing")

        // Read-only explainers for chat, office and music apps.
        let chatHome = base.appendingPathComponent("chat-home")
        let wechat = chatHome.appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Documents/media.bin")
        try fm.createDirectory(at: wechat.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(repeating: 7, count: 65_536).write(to: wechat)
        let musicCache = chatHome.appendingPathComponent("Library/Caches/com.netease.163music/a.cache"), musicData = chatHome.appendingPathComponent("Library/Containers/com.netease.163music/Data/b.bin")
        for (url, size) in [(musicCache, 8192), (musicData, 32_768)] { try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(repeating: 3, count: size).write(to: url) }
        let explained = AppDataExplainers.collect(home: chatHome)
        check(explained.map(\.id) == ["app-wechat", "app-netease-music"] && explained.allSatisfy { $0.complete && ($0.bytes ?? 0) > 0 && !$0.guidance.isEmpty }, "only installed chat and music apps are explained, largest first")
        check(explained[1].bytes == FileStamp.read(musicCache)!.allocated + FileStamp.read(musicData)!.allocated && explained[1].location?.lastPathComponent == "com.netease.163music" && explained[1].location?.path.contains("/Containers/") == true, "an app's folders are added up and the largest one is shown")
        check(fm.fileExists(atPath: wechat.path) && fm.fileExists(atPath: musicCache.path) && AppDataExplainers.collect(home: base.appendingPathComponent("nobody")).isEmpty, "explaining app data reads sizes only and lists nothing for apps that are absent")
        check(Set(AppDataExplainers.apps.map(\.id)).count == AppDataExplainers.apps.count && AppDataExplainers.apps.allSatisfy { !$0.paths.isEmpty && $0.paths.allSatisfy { $0.hasPrefix("Library/") && !$0.contains("..") } }, "every explained app names folders inside the user Library")

        // Release notes.
        let releases = Data(###"[{"tag_name":"v9.9.0","name":"Nine","html_url":"https://github.com/FishyJ10312/Stowfin/releases/tag/v9.9.0","draft":false,"prerelease":false,"body":"## What's new\r\n\r\n- **Settings** window with `⌘,`\r\n\r\n\r\n\r\n- Drag a folder to scan"},{"tag_name":"v9.8.0","html_url":"https://github.com/FishyJ10312/Stowfin/releases/tag/v9.8.0"}]"###.utf8)
        let latest = try UpdateCheck.latest(fromJSON: releases)
        check(latest?.version == "9.9.0" && latest?.notes == "What's new\n\n- Settings window with ⌘,\n\n- Drag a folder to scan", "release notes are shown as plain text without Markdown marks")
        check(UpdateCheck.plainNotes(nil).isEmpty && UpdateCheck.plainNotes(String(repeating: "长", count: 5000)).count == 3001, "missing notes are empty and long notes are shortened")
        check(try UpdateCheck.newerRelease(than: "9.8.0", in: releases)?.notes.isEmpty == false && UpdateCheck.newerRelease(than: "9.9.0", in: releases) == nil, "notes travel with the offered release only")

        // Clearing history that can no longer be restored.
        let historyHome = base.appendingPathComponent("history-home"), trash = historyHome.appendingPathComponent(".Trash")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        let stamp = FileStamp.read(try file("history-home/Documents/stamp.bin"))!
        let journalURL = historyHome.appendingPathComponent("Library/Application Support/QingSweep/cleanup-operations.sqlite")
        let emptied = UUID(), mixed = UUID()
        var goneIDs = Set<UUID>(), keptID = UUID()
        do {
            let journal = try CleanupOperationJournal(url: journalURL)
            func moved(_ batch: UUID, _ name: String, _ bytes: Int64) throws -> TrashRecord {
                let original = historyHome.appendingPathComponent("Documents/gone/" + name)
                let entry = CleanupJournalEntry(id: UUID(), batchID: batch, original: original, sourceStamp: stamp, trashDirectory: trash, bytes: bytes, date: now, contentSHA256: nil, managedBundleID: nil, treeDigest: nil, state: .pending)
                var record = TrashRecord(id: entry.id, original: original, trashed: trash.appendingPathComponent(name), bytes: bytes, date: now, stamp: stamp)
                record.batchID = batch
                try journal.didMove(entry, record: record)
                return record
            }
            for (id, title, requested) in [(emptied, "批次一", 2), (mixed, "批次二", 2)] {
                try journal.begin(CleanupJournalBatch(id: id, date: now, title: title, requestedCount: requested, freeBefore: 0, retryFiles: nil, retryManaged: nil, retryOf: nil))
            }
            goneIDs = [try moved(emptied, "a.bin", 1000).id, try moved(emptied, "b.bin", 2000).id, try moved(mixed, "c.bin", 500).id]
            keptID = try moved(mixed, "kept.bin", 4096).id
            try Data(repeating: 5, count: 4096).write(to: trash.appendingPathComponent("kept.bin"))
            for (id, title) in [(emptied, "批次一"), (mixed, "批次二")] {
                try journal.finish(CleanupReceipt(id: id, date: now, title: title, requestedCount: 2, movedCount: 2, movedBytes: 3000, freeBefore: 0, freeAfter: 0, errors: [], cancelled: false))
            }
            var records: [TrashRecord] = [], receipts: [CleanupReceipt] = []
            try journal.snapshot().merge(history: &records, receipts: &receipts)
            check(records.count == 4 && receipts.count == 2, "the fixture journal lists four moved files in two batches")
        }
        let historyModel = AppModel(home: historyHome, loadSavedScan: false, startTimer: false)
        await settle(historyModel); historyModel.refresh(); await settle(historyModel)
        check(historyModel.history.count == 4 && Set(historyModel.unrecoverableRecords.map(\.id)) == goneIDs && historyModel.restoreStates[keptID] != .missing, "records whose Trash copy is gone are the only ones offered for clearing")
        check(historyModel.clearableReceipts.map(\.id) == [emptied] && historyModel.canClearHistory && historyModel.freedBytes == 3500 && historyModel.freedCount == 3, "a batch is cleared only when none of its files remain; emptied files count as freed")
        historyModel.clearUnrecoverableRecords()
        check(historyModel.history.map(\.id) == [keptID] && historyModel.cleanupReceipts.map(\.id) == [mixed] && historyModel.historyBatches.count == 1, "clearing removes the unrestorable records and the emptied batch, and keeps the rest")
        check(historyModel.cleanupTotals == CleanupTotals(clearedBytes: 3500, clearedCount: 3) && historyModel.freedBytes == 3500 && !historyModel.canClearHistory, "the freed total survives clearing")
        check(fm.fileExists(atPath: trash.appendingPathComponent("kept.bin").path) && fm.fileExists(atPath: historyHome.appendingPathComponent("Documents/stamp.bin").path), "clearing history touches no file")
        let reopened = AppModel(home: historyHome, loadSavedScan: false, startTimer: false)
        await settle(reopened)
        check(reopened.history.map(\.id) == [keptID] && reopened.cleanupReceipts.map(\.id) == [mixed] && reopened.cleanupTotals.clearedCount == 3 && reopened.cleanupJournalFailure == nil, "cleared records stay cleared after relaunch and reconciliation")
        do {
            let journal = try CleanupOperationJournal(url: journalURL)
            let state = try journal.reconcile(policy: SafetyPolicy(home: historyHome))
            check(state.entries.filter { $0.dismissed == true }.count == 3 && state.entries.allSatisfy { $0.state == .moved } && state.batches.first { $0.id == emptied }?.dismissed == true, "cleared entries stay in the append-only journal, marked as cleared")
            try journal.dismiss(records: [keptID], batches: [mixed])
            var records: [TrashRecord] = [], receipts: [CleanupReceipt] = []
            let cleared = try journal.snapshot(); cleared.merge(history: &records, receipts: &receipts)
            check(records.isEmpty && receipts.isEmpty && !cleared.needsReconciliation, "a journal with every record cleared needs no further reconciliation")
        }

        // Folder drops and ⌘F.
        let dropModel = AppModel(home: base.appendingPathComponent("drop-home"), loadSavedScan: false, startTimer: false)
        await settle(dropModel)
        let dropped = base.appendingPathComponent("drop-home/Downloads/Bundle")
        try fm.createDirectory(at: dropped, withIntermediateDirectories: true); try Data(repeating: 9, count: 2_000_000).write(to: dropped.appendingPathComponent("old.dmg"))
        check(!dropModel.scanDroppedFolder(dropped.appendingPathComponent("old.dmg")) && dropModel.message != nil && dropModel.section == .overview, "dropping a file starts nothing")
        dropModel.message = nil
        check(!dropModel.scanDroppedFolder(URL(fileURLWithPath: "/System/Library")) && dropModel.message != nil && !dropModel.scanning, "dropping a folder outside the permitted locations is refused")
        dropModel.message = nil
        check(dropModel.scanDroppedFolder(dropped) && dropModel.section == .results, "dropping a folder scans it for cleanup")
        await settle(dropModel)
        check(dropModel.scanLabel == "Bundle" && dropModel.currentScanConfiguration?.roots.map(\.path) == [dropped.path] && dropModel.selected.isEmpty, "the dropped folder is the scanned scope and nothing is selected by the drop")
        dropModel.section = .history; dropModel.focusSearch()
        check(dropModel.section == .results && dropModel.takeSearchFocus() && !dropModel.takeSearchFocus(), "⌘F opens Cleanup and focuses its search field once")
        dropModel.section = .storage; dropModel.focusSearch()
        check(dropModel.section == .storage && dropModel.takeSearchFocus(), "⌘F stays in Storage when it is showing")

        // Space map for a folder being browsed.
        func entry(_ name: String, _ bytes: Int64, directory: Bool) -> IndexedStorageItem {
            IndexedStorageItem(url: base.appendingPathComponent("map/" + name), parent: base.appendingPathComponent("map").path, root: base, title: name, bytes: bytes, isDirectory: directory, fileCount: 1, ownerID: "o", ownerTitle: "O", component: .data, state: 1)
        }
        let mapped = SpaceMapLayout.blocks(items: [entry("small", 10, directory: false), entry("big", 300, directory: true), entry("empty", 0, directory: true), entry("mid", 90, directory: false)], limit: 2)
        check(mapped.map(\.title) == ["big", "mid", "其他 · 1 项"] && mapped.map(\.bytes) == [300, 90, 10] && mapped[0].item?.isDirectory == true && mapped[2].item == nil && mapped.allSatisfy { $0.app == nil }, "folder contents map largest first with the rest grouped")
        let tiles = SpaceMapLayout.tiles(mapped, in: CGRect(x: 0, y: 0, width: 400, height: 200))
        check(tiles.count == 3 && abs(tiles.reduce(0) { $0 + $1.rect.width * $1.rect.height } - 80_000) < 1, "folder tiles fill the map without gaps")

        print("\(count) second-round checks passed")
    }
}
