import Foundation

/// Read-only explanations for space that the cleanup list does not cover: what macOS
/// files under "System Data", and rebuildable dependency folders in projects that have
/// not been touched for a while. Nothing here moves or deletes anything.

/// Allocated size of a folder, with a time budget. Links are not followed and hard links count once.
struct FolderSize: Equatable {
    let bytes: Int64
    let files: Int
    /// False when the time budget ran out or part of the folder could not be read.
    let complete: Bool

    static func measure(_ folder: URL, deadline: Date, cancellation: ScanCancellation? = nil) -> FolderSize? {
        guard let root = FileStamp.read(folder), root.isDirectory, !root.isSymlink,
              (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil else { return nil }
        var bytes: Int64 = 0, files = 0, complete = true, seen = Set<String>()
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [],
                                                              errorHandler: { _, _ in complete = false; return true }) else { return nil }
        while let url = autoreleasepool(invoking: { enumerator.nextObject() as? URL }) {
            if cancellation?.isCancelled == true || Date() > deadline { complete = false; break }
            guard let entry = FileStamp.read(url) else { complete = false; continue }
            if entry.isSymlink || !entry.isRegular { continue }
            if entry.links > 1, !seen.insert("\(entry.device):\(entry.inode)").inserted { continue }
            bytes += entry.allocated; files += 1
        }
        return FolderSize(bytes: bytes, files: files, complete: complete)
    }
}

struct SystemDataEntry: Identifiable, Equatable {
    let id: String
    let title: String
    /// Nil when the size cannot be measured (for example local snapshots).
    let bytes: Int64?
    let complete: Bool
    let detail: String
    /// Where and how to deal with it; Stowfin never removes these itself.
    let guidance: String
    let location: URL?
}

enum SystemDataReport {
    struct Folder { let id, title, path, guidance: String }
    /// Folders measured relative to the home folder. Each one is read-only here.
    static let folders: [Folder] = [
        Folder(id: "ios-backups", title: "iPhone / iPad 备份", path: "Library/Application Support/MobileSync/Backup",
               guidance: "在访达边栏选择设备 →「管理备份」删除不再需要的备份。删除前确认已有 iCloud 或其他备份。"),
        Folder(id: "device-support", title: "Xcode 设备支持文件", path: "Library/Developer/Xcode/iOS DeviceSupport",
               guidance: "每个系统版本一份，连接设备调试时会重新生成。可在访达中删除旧系统版本的文件夹。"),
        Folder(id: "xcode-archives", title: "Xcode 归档", path: "Library/Developer/Xcode/Archives",
               guidance: "包含已提交版本的符号文件，删除后无法再符号化对应版本的崩溃报告。在 Xcode 的 Organizer 中管理。"),
        Folder(id: "simulator-devices", title: "iOS 模拟器设备", path: "Library/Developer/CoreSimulator/Devices",
               guidance: "在终端运行 xcrun simctl delete unavailable 可移除已不支持的模拟器；其余在 Xcode 的设备与模拟器窗口中管理。"),
        Folder(id: "docker", title: "Docker 磁盘映像", path: "Library/Containers/com.docker.docker/Data/vms",
               guidance: "在 Docker Desktop 的设置 → Resources 中调整磁盘大小，或运行 docker system prune 清理不用的镜像。"),
    ]

    /// Counts Time Machine local snapshots from `tmutil listlocalsnapshots /` output.
    static func localSnapshotCount(fromListing output: String) -> Int {
        output.split(separator: "\n").filter { $0.contains("com.apple.TimeMachine.") }.count
    }

    static func collect(home: URL, snapshot: SystemSnapshot, timeLimit: TimeInterval = 20, cancellation: ScanCancellation? = nil,
                        commands: ToolCommandRunning = SystemToolCommands(timeout: 10)) -> [SystemDataEntry] {
        var entries: [SystemDataEntry] = []
        let deadline = Date().addingTimeInterval(timeLimit)
        if snapshot.diskPurgeable > 0 {
            entries.append(SystemDataEntry(id: "purgeable", title: "可清除空间", bytes: snapshot.diskPurgeable, complete: true,
                detail: "本地快照、可移除的 iCloud 文件和系统缓存中，macOS 可以自行释放的部分。",
                guidance: "不需要手动处理；空间不够时 macOS 会自动释放。", location: nil))
        }
        if let listing = try? commands.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"], cancellation: cancellation), listing.status == 0 {
            let count = localSnapshotCount(fromListing: listing.output)
            if count > 0 {
                entries.append(SystemDataEntry(id: "local-snapshots", title: "Time Machine 本地快照", bytes: nil, complete: true,
                    detail: "共 \(count) 个。快照会占用「系统数据」，系统无法单独报告大小。",
                    guidance: "macOS 通常在 24 小时后或空间不足时自动删除。完成一次 Time Machine 备份后会更快释放。", location: nil))
            }
        }
        if snapshot.swap > 0 {
            entries.append(SystemDataEntry(id: "swap", title: "内存交换文件", bytes: snapshot.swap, complete: true,
                detail: "内存不够时写到磁盘上的部分。", guidance: "退出占用内存多的应用或重启后会减少。", location: nil))
        }
        for folder in folders {
            let url = home.appendingPathComponent(folder.path)
            guard let size = FolderSize.measure(url, deadline: deadline, cancellation: cancellation), size.bytes > 0 else { continue }
            entries.append(SystemDataEntry(id: folder.id, title: folder.title, bytes: size.bytes, complete: size.complete,
                detail: "\(size.files) 个文件" + (size.complete ? "" : "，未读完"), guidance: folder.guidance, location: url))
        }
        return entries.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
    }
}

/// A rebuildable dependency or build folder inside a project that has not changed for a while.
struct StaleDependency: Identifiable, Equatable {
    var id: String { folder.path }
    let folder: URL
    let project: URL
    let kind: String
    /// How to get the folder back after removing it.
    let rebuild: String
    let bytes: Int64
    let complete: Bool
    /// The newest modification among the project's own top-level entries (the folder itself excluded).
    let projectActivity: Date
}

enum StaleDependencyFinder {
    struct Rule { let folder, kind, rebuild: String; let marker: (URL) -> Bool }
    private static func sibling(_ name: String) -> (URL) -> Bool {
        { FileManager.default.fileExists(atPath: $0.deletingLastPathComponent().appendingPathComponent(name).path) }
    }
    static let rules: [Rule] = [
        Rule(folder: "node_modules", kind: "Node.js 依赖", rebuild: "npm install", marker: sibling("package.json")),
        Rule(folder: "target", kind: "Rust 编译产物", rebuild: "cargo build", marker: sibling("Cargo.toml")),
        Rule(folder: ".venv", kind: "Python 虚拟环境", rebuild: "python3 -m venv .venv，再安装依赖", marker: { FileManager.default.fileExists(atPath: $0.appendingPathComponent("pyvenv.cfg").path) }),
        Rule(folder: "venv", kind: "Python 虚拟环境", rebuild: "python3 -m venv venv，再安装依赖", marker: { FileManager.default.fileExists(atPath: $0.appendingPathComponent("pyvenv.cfg").path) }),
        Rule(folder: "Pods", kind: "CocoaPods 依赖", rebuild: "pod install", marker: sibling("Podfile")),
        Rule(folder: ".next", kind: "Next.js 构建缓存", rebuild: "npm run build", marker: sibling("package.json")),
    ]
    /// Folders under the home folder where projects usually live.
    static let projectRoots = ["Developer", "Projects", "projects", "Code", "code", "src", "GitHub", "Documents", "Desktop"]
    static let maximumDepth = 6

    static func rule(for folder: URL) -> Rule? {
        rules.first { $0.folder == folder.lastPathComponent && $0.marker(folder) }
    }
    static func projectActivity(_ project: URL, excluding folder: URL) -> Date? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: project.path) else { return nil }
        let dependencyNames = Set(rules.map(\.folder))
        return names.filter { !dependencyNames.contains($0) && $0 != ".DS_Store" }.compactMap { name -> Date? in
            guard let stamp = FileStamp.read(project.appendingPathComponent(name)) else { return nil }
            return Date(timeIntervalSince1970: TimeInterval(stamp.modifiedSeconds))
        }.max()
    }

    static func find(home: URL, roots: [URL]? = nil, unusedDays: Int = 90, now: Date = Date(), timeLimit: TimeInterval = 60,
                     cancellation: ScanCancellation? = nil) -> (items: [StaleDependency], complete: Bool) {
        let deadline = now.addingTimeInterval(timeLimit), cutoff = now.addingTimeInterval(-Double(unusedDays) * 86_400)
        var found: [StaleDependency] = [], complete = true, visited = Set<String>()
        let starts = (roots ?? projectRoots.map { home.appendingPathComponent($0) }).filter { FileStamp.read($0)?.isDirectory == true }
        func walk(_ directory: URL, depth: Int) {
            guard depth <= maximumDepth, cancellation?.isCancelled != true else { return }
            if Date() > deadline { complete = false; return }
            guard let stamp = FileStamp.read(directory), stamp.isDirectory, !stamp.isSymlink,
                  visited.insert("\(stamp.device):\(stamp.inode)").inserted,
                  let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
            for name in names.sorted() {
                let child = directory.appendingPathComponent(name)
                guard let entry = FileStamp.read(child), entry.isDirectory, !entry.isSymlink else { continue }
                if let rule = rule(for: child) {
                    let project = directory
                    if let activity = projectActivity(project, excluding: child), activity < cutoff,
                       let size = FolderSize.measure(child, deadline: deadline, cancellation: cancellation), size.bytes > 0 {
                        found.append(StaleDependency(folder: child, project: project, kind: rule.kind, rebuild: rule.rebuild,
                                                     bytes: size.bytes, complete: size.complete, projectActivity: activity))
                    }
                    continue // never look inside dependency folders
                }
                // Skip hidden folders, packages and libraries; they are not project trees.
                if name.hasPrefix(".") || name == "Library" || name.hasSuffix(".app") || name.hasSuffix(".photoslibrary") { continue }
                walk(child, depth: depth + 1)
            }
        }
        for start in starts { walk(start, depth: 0) }
        return (found.sorted { $0.bytes > $1.bytes }, complete && cancellation?.isCancelled != true)
    }
}

/// Bug-report text. File names and paths are removed; only counts and states remain.
enum Diagnostics {
    static let rulesURL = URL(string: "https://github.com/FishyJ10312/Stowfin/blob/main/docs/RULES.zh-CN.md")!
    /// Replaces anything that looks like an absolute path with a placeholder.
    static func redact(_ text: String, home: String) -> String {
        var value = text.replacingOccurrences(of: home, with: "~")
        if let expression = try? NSRegularExpression(pattern: #"(?:~|/(?:Users|Volumes|private|var|Applications|Library))(?:/[^\s：:，,；;）)]*)+"#) {
            value = expression.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value), withTemplate: "<path>")
        }
        return value
    }
    static func report(version: String, build: String, fullDiskAccess: Bool, scanLabel: String?, itemCount: Int, historyCount: Int,
                       issues: [String], home: String, system: String = ProcessInfo.processInfo.operatingSystemVersionString) -> String {
        var arch = utsname(); uname(&arch)
        let machine = withUnsafeBytes(of: &arch.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        var lines = ["Stowfin \(version) (build \(build))", "macOS \(system) · \(machine)",
                     "Full Disk Access: " + (fullDiskAccess ? "yes" : "no"),
                     "Last scan: " + (scanLabel ?? "none") + " · \(itemCount) items", "Cleanup records: \(historyCount)"]
        let recent = issues.suffix(5).map { "- " + redact($0, home: home) }
        lines.append(recent.isEmpty ? "Recent issues: none" : "Recent issues:")
        lines += recent
        return lines.joined(separator: "\n")
    }
}
