import Foundation

struct DuplicateGroup: Identifiable {
  let id: String
  let files: [ScanItem]
  /// Path → space only that file occupies. Smaller than its allocated size when the file
  /// shares blocks with an APFS clone. Missing where the file system does not report it.
  var privateBytes: [String: Int64] = [:]
  /// Path → clone identifier; files with the same value share storage.
  var cloneIDs: [String: UInt64] = [:]
  /// Estimated space freed by removing every copy but the first, without the part clones share.
  var copyBytes: Int64 { files.dropFirst().reduce(0) { boundedBytes($0, reclaimable($1)) } }
  /// What removing this one file would free.
  func reclaimable(_ item: ScanItem) -> Int64 { min(item.bytes, max(0, privateBytes[item.id] ?? item.bytes)) }
  func reclaimable(selected: Set<String>) -> Int64 {
    files.filter { selected.contains($0.id) }.reduce(0) { boundedBytes($0, reclaimable($1)) }
  }
  /// True when most of this file is shared with another file, so removing it frees little.
  func sharesStorage(_ item: ScanItem) -> Bool {
    guard let own = privateBytes[item.id] else { return false }
    return item.bytes - own >= max(4096, item.bytes / 100)
  }
  /// True when another file in the group is a clone of this one.
  func isClone(_ item: ScanItem) -> Bool {
    guard let id = cloneIDs[item.id] else { return false }
    return files.contains { $0.id != item.id && cloneIDs[$0.id] == id }
  }
}
/// Which copy of each duplicate group to keep when selecting the rest.
enum DuplicateKeepRule: Equatable {
  case newest, oldest
  /// Keep every copy inside this folder; groups with no copy there are left alone.
  case inFolder(URL)
}
struct DuplicateResult {
  var groups: [DuplicateGroup] = []
  var inspected = 0
  var verified = 0
  var bytesRead: Int64 = 0
  var issues: [String] = []
  var cancelled = false
}
enum DuplicateFinder {
  static func scan(
    roots: [URL], home: URL, minimum: Int64 = 100_000, cancellation: ScanCancellation,
    progressData: @escaping (OperationProgress) -> Void = { _ in },
    progress: @escaping (String) -> Void = { _ in }
  ) -> DuplicateResult {
    var result = DuplicateResult()
    let scanned = DiskScanner(policy: SafetyPolicy(home: home), minimumBytes: minimum).scan(
      roots: roots, cancellation: cancellation
    ) { p in
      progress("检查 \(p.visited) 项")
      progressData(OperationProgress(phase: "扫描", current: p.current, completedItems: p.visited))
    }
    result.inspected = scanned.items.count
    result.issues = scanned.issues
    let sizeGroups = Dictionary(grouping: scanned.items, by: { $0.stamp.size }).values.filter {
      $0.count > 1
    }
    var verified: [String: [ScanItem]] = [:]
    let prefixTotal = sizeGroups.flatMap { $0 }.reduce(Int64(0)) { $0 + min(65536, $1.stamp.size) }
    var prefixRead: Int64 = 0
    for candidates in sizeGroups {
      if cancellation.isCancelled { break }
      var prefixGroups: [String: [ScanItem]] = [:]
      for item in candidates {
        do {
          let key = try LocalFiles.digest(
            item.url, expected: item.stamp, prefix: 65536, cancellation: cancellation
          ) {
            result.bytesRead += $0
            prefixRead += $0
            progressData(
              OperationProgress(
                phase: "片段比较", current: item.url.lastPathComponent, completedBytes: prefixRead,
                totalBytes: prefixTotal))
          }
          prefixGroups[key, default: []].append(item)
        } catch {
          if !(error is ToolFailure && cancellation.isCancelled), result.issues.count < 100 {
            result.issues.append(item.url.lastPathComponent + "：" + error.localizedDescription)
          }
        }
      }
      for bucket in prefixGroups.values where bucket.count > 1 {
        for item in bucket {
          if cancellation.isCancelled { break }
          progress("校验内容 · " + item.url.lastPathComponent)
          progressData(
            OperationProgress(
              phase: "完整内容校验", current: item.url.lastPathComponent,
              completedBytes: result.bytesRead, completedItems: result.verified))
          do {
            let hash = try LocalFiles.digest(
              item.url, expected: item.stamp, cancellation: cancellation
            ) { result.bytesRead += $0 }
            verified[String(item.stamp.size) + ":" + hash, default: []].append(item)
            result.verified += 1
          } catch {
            if result.issues.count < 100 {
              result.issues.append(item.url.lastPathComponent + "：" + error.localizedDescription)
            }
          }
        }
      }
    }
    result.groups = verified.filter { $0.value.count > 1 }.map { key, files in
      let sorted = files.sorted { $0.url.path < $1.url.path }
      var own: [String: Int64] = [:], clones: [String: UInt64] = [:]
      for item in sorted {
        guard let info = CloneInfo.read(item.url) else { continue }
        own[item.id] = info.privateBytes
        if let id = info.cloneID { clones[item.id] = id }
      }
      return DuplicateGroup(id: key, files: sorted, privateBytes: own, cloneIDs: clones)
    }.sorted { $0.copyBytes == $1.copyBytes ? $0.id < $1.id : $0.copyBytes > $1.copyBytes }
    result.cancelled = cancellation.isCancelled
    return result
  }
  /// The copies to select so that each group keeps what the rule names. At least one file
  /// per group always stays unselected. Selecting only fills the checkboxes: every file
  /// still goes through review and confirmation before anything is moved.
  static func selection(groups: [DuplicateGroup], keep rule: DuplicateKeepRule) -> Set<String> {
    var chosen = Set<String>()
    for group in groups where group.files.count > 1 {
      let kept: Set<String>
      switch rule {
      case .newest, .oldest:
        let ordered = group.files.sorted { a, b in
          let left = (a.stamp.modifiedSeconds, a.stamp.modifiedNanos), right = (b.stamp.modifiedSeconds, b.stamp.modifiedNanos)
          if left == right { return a.id < b.id }
          return rule == .newest ? left > right : left < right
        }
        kept = [ordered[0].id]
      case .inFolder(let folder):
        kept = Set(group.files.filter { SafetyPolicy.within($0.url, folder) }.map(\.id))
      }
      guard !kept.isEmpty, kept.count < group.files.count else { continue }
      chosen.formUnion(group.files.map(\.id).filter { !kept.contains($0) })
    }
    return chosen
  }
  static func guards(groups: [DuplicateGroup], selected: Set<String>) throws -> [String:
    RetainedCopy]
  {
    var guards: [String: RetainedCopy] = [:]
    for group in groups {
      let chosen = group.files.filter { selected.contains($0.id) }
      guard !chosen.isEmpty else { continue }
      guard let keep = group.files.first(where: { !selected.contains($0.id) }) else {
        throw ToolFailure.invalid("每组至少保留一份文件")
      }
      let retained = RetainedCopy(url: keep.url, stamp: keep.stamp)
      try retained.validate()
      for item in chosen { guards[item.id] = retained }
    }
    return guards
  }
}
