import Foundation

/// Loads a saved JSON list (cleanup history, receipts) without ever risking the only copy.
///
/// A file that exists but cannot be decoded (damaged, written by a newer version, or
/// partly synced) used to load as an empty list and was then overwritten by the next
/// save. Now it is moved aside under a dated name first; if even that fails, saving is
/// blocked so nothing can replace it. Duplicate identifiers keep their first entry.
struct SavedList<Element: Codable & Identifiable> where Element.ID: Hashable {
    var values: [Element] = []
    /// Where an unreadable file was moved so it can still be inspected or recovered.
    var preserved: URL? = nil
    /// True when an unreadable file could not be moved aside; saving must not proceed.
    var blocked = false

    static func load(_ url: URL, now: Date = Date(), fileManager: FileManager = .default) -> SavedList {
        guard fileManager.fileExists(atPath: url.path) else { return SavedList() }
        if let data = try? Data(contentsOf: url), let decoded = try? JSONDecoder().decode([Element].self, from: data) {
            return SavedList(values: unique(decoded))
        }
        let stamp = ISO8601DateFormatter.string(from: now, timeZone: .current, formatOptions: [.withFullDate, .withTime])
            .replacingOccurrences(of: ":", with: "")
        let base = url.deletingPathExtension().lastPathComponent + ".unreadable-" + stamp
        var target = url.deletingLastPathComponent().appendingPathComponent(base + ".json"), suffix = 2
        while fileManager.fileExists(atPath: target.path) {
            target = url.deletingLastPathComponent().appendingPathComponent(base + "-\(suffix).json"); suffix += 1
        }
        do { try fileManager.moveItem(at: url, to: target); return SavedList(preserved: target) }
        catch { return SavedList(blocked: true) }
    }

    /// Keeps the first entry for each identifier, preserving order.
    static func unique(_ values: [Element]) -> [Element] {
        var seen = Set<Element.ID>()
        return values.filter { seen.insert($0.id).inserted }
    }
}
