import Foundation

struct GrowthValue: Codable, Identifiable {
  let id: String
  let title: String
  let bytes: Int64
  let folder: URL?
  /// True when part of this owner could not be read. Nil in records saved before 1.10.
  var partial: Bool? = nil
}
struct GrowthSnapshot: Codable, Identifiable {
  let id: UUID
  let date: Date
  let coverage: String
  let values: [GrowthValue]
}
struct GrowthChange: Identifiable {
  let id: String
  let title: String
  let before: Int64
  let after: Int64
  let folder: URL?
  var delta: Int64 { after - before }
}
struct GrowthHistory {
  private(set) var snapshots: [GrowthSnapshot] = []
  init(snapshots: [GrowthSnapshot] = []) { self.snapshots = snapshots.sorted { $0.date < $1.date } }
  mutating func record(_ snapshot: GrowthSnapshot, force: Bool = false) {
    if let last = snapshots.last, !force, last.coverage == snapshot.coverage,
      snapshot.date.timeIntervalSince(last.date) < 1800
    {
      return
    }
    snapshots.append(snapshot)
    snapshots = Array(snapshots.suffix(180))
  }
  func comparison(days: Int = 0) -> (GrowthSnapshot, GrowthSnapshot)? {
    guard let newest = snapshots.last else { return nil }
    let comparable = snapshots.dropLast().filter { $0.coverage == newest.coverage }
    guard !comparable.isEmpty else { return nil }
    let date = newest.date.addingTimeInterval(-Double(days) * 86400)
    let previous =
      days == 0 ? comparable.last : comparable.last(where: { $0.date <= date }) ?? comparable.first
    return previous.map { ($0, newest) }
  }
  /// The strict pair when one exists; otherwise the newest record against the latest earlier
  /// one, whose changes are then limited to owners fully read both times.
  func looseComparison(days: Int = 0) -> (GrowthSnapshot, GrowthSnapshot)? {
    if let strict = comparison(days: days) { return strict }
    guard let newest = snapshots.last else { return nil }
    let earlier = Array(snapshots.dropLast())
    guard !earlier.isEmpty else { return nil }
    let date = newest.date.addingTimeInterval(-Double(days) * 86400)
    let previous = days == 0 ? earlier.last : earlier.last(where: { $0.date <= date }) ?? earlier.first
    return previous.map { ($0, newest) }
  }
  /// Same coverage compares every owner. Different coverage (a new permission or scope)
  /// compares only owners that were completely read in both records, so newly readable
  /// folders never show up as growth.
  static func changes(from old: GrowthSnapshot, to new: GrowthSnapshot) -> [GrowthChange] {
    let a = Dictionary(old.values.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let b = Dictionary(new.values.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let ids: Set<String>
    if old.coverage == new.coverage {
      ids = Set(a.keys).union(b.keys)
    } else {
      ids = Set(a.keys).intersection(b.keys).filter { a[$0]?.partial == false && b[$0]?.partial == false }
    }
    return ids.map { id in
      GrowthChange(
        id: id, title: b[id]?.title ?? a[id]!.title, before: a[id]?.bytes ?? 0,
        after: b[id]?.bytes ?? 0, folder: b[id]?.folder ?? a[id]?.folder)
    }.filter { $0.delta != 0 }.sorted { abs($0.delta) > abs($1.delta) }
  }
  static func capture(index: StorageIndex, applications: [InstalledApplication], date: Date? = nil)
    throws -> GrowthSnapshot?
  {
    let info = try index.info()
    guard try index.pendingRoots().isEmpty, !info.cancelled, !info.limited else { return nil }
    let issues = try index.issues().map { $0.id }.sorted().joined(separator: "\n")
    let scope = info.roots.map {
      $0.url.path + ":" + (StorageVolumeUsage.identity(for: $0.url) ?? "unknown")
    }.sorted().joined(separator: "\n")
    let coverage = LocalFiles.textDigest("owners-v2\n" + scope + "\n" + issues)
    let apps = try index.summaries(applications: applications).map {
      GrowthValue(id: $0.id, title: $0.title, bytes: $0.bytes, folder: nil, partial: $0.partial)
    }
    return GrowthSnapshot(
      id: UUID(), date: date ?? info.scannedAt, coverage: coverage, values: apps)
  }
}
/// One point of a timeline chart.
struct GrowthSeriesPoint: Identifiable, Equatable {
  var id: String { series + "|" + String(date.timeIntervalSince1970) }
  let date: Date
  let series: String
  let bytes: Int64
  var gigabytes: Double { Double(bytes) / 1_000_000_000 }
}
enum GrowthSeries {
  /// Used space on the startup disk, from the daily free-space readings.
  static func usedSpace(_ samples: [FreeSpaceSample]) -> [GrowthSeriesPoint] {
    samples.map { GrowthSeriesPoint(date: $0.date, series: "磁盘已用", bytes: $0.used) }
  }
  /// The owners that grew most between the first and the newest comparable record, one
  /// point per record. Empty until two records share the newest coverage.
  static func topOwners(_ history: GrowthHistory, limit: Int = 5) -> [GrowthSeriesPoint] {
    guard let newest = history.snapshots.last else { return [] }
    let comparable = history.snapshots.filter { $0.coverage == newest.coverage }
    guard comparable.count > 1, let first = comparable.first else { return [] }
    let grown = GrowthHistory.changes(from: first, to: newest).filter { $0.delta > 0 }.prefix(max(0, limit))
    let chosen = Dictionary(grown.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    var points: [GrowthSeriesPoint] = []
    for snapshot in comparable {
      var seen = Set<String>()
      for value in snapshot.values {
        guard let title = chosen[value.id], seen.insert(value.id).inserted else { continue }
        points.append(GrowthSeriesPoint(date: snapshot.date, series: title, bytes: value.bytes))
      }
    }
    return points
  }
}
struct MemoryTrendSample {
  let date: Date
  let used: Int64
  let swap: Int64
  let pressure: Int32
  let processes: [String: Int64]
}
struct MemoryTrend {
  private(set) var samples: [MemoryTrendSample] = []
  mutating func record(_ snapshot: SystemSnapshot) {
    samples.append(
      MemoryTrendSample(
        date: snapshot.timestamp, used: snapshot.memoryUsed, swap: snapshot.swap,
        pressure: snapshot.pressure,
        processes: Dictionary(snapshot.processes.map { ($0.id, $0.bytes) }, uniquingKeysWith: max)))
    samples = Array(samples.suffix(120))
  }
  func delta(for process: String) -> Int64? {
    guard let last = samples.last, let now = last.processes[process],
      let first = samples.first(where: { $0.date >= last.date.addingTimeInterval(-300) }),
      first.date < last.date, let before = first.processes[process]
    else { return nil }
    return now - before
  }
}
