import Darwin
import Foundation

/// How much of a file's allocated space belongs to it alone. APFS clones (Finder copies,
/// `cp -c`, many app "duplicate" commands) share blocks, so removing one copy frees only
/// its private part. Read-only: one `getattrlist` call per file, links are not followed.
struct CloneInfo: Equatable {
    /// Bytes that would be freed if only this file were removed.
    let privateBytes: Int64
    /// Files with the same value share storage. Nil when the file system does not report it.
    let cloneID: UInt64?

    static func read(_ url: URL) -> CloneInfo? {
        // <sys/attr.h>: ATTR_CMN_RETURNED_ATTRS, ATTR_CMNEXT_PRIVATESIZE, ATTR_CMNEXT_CLONEID,
        // FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED. With the extended option the fork
        // attribute group carries the extended common attributes.
        let returnedAttributes: UInt32 = 0x8000_0000, privateSize: UInt32 = 0x8, cloneIdentifier: UInt32 = 0x100
        let options: UInt32 = 0x1 | 0x20
        var request = attrlist()
        request.bitmapcount = 5
        request.commonattr = returnedAttributes
        request.forkattr = privateSize | cloneIdentifier
        var buffer = [UInt8](repeating: 0, count: 64)
        let status = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return buffer.withUnsafeMutableBytes { raw in
                getattrlist(path, &request, raw.baseAddress, raw.count, numericCast(options))
            }
        }
        guard status == 0 else { return nil }
        return parse(buffer, privateSize: privateSize, cloneIdentifier: cloneIdentifier)
    }

    /// The reply is a 4-byte length, the 20-byte set of attributes actually returned, then
    /// each returned attribute in bit order, packed on 4-byte boundaries.
    static func parse(_ buffer: [UInt8], privateSize: UInt32 = 0x8, cloneIdentifier: UInt32 = 0x100) -> CloneInfo? {
        func value<T: FixedWidthInteger>(at offset: Int, as: T.Type) -> T? {
            guard offset >= 0, offset + MemoryLayout<T>.size <= buffer.count else { return nil }
            var result: T = 0
            withUnsafeMutableBytes(of: &result) { target in
                for index in 0..<MemoryLayout<T>.size { target[index] = buffer[offset + index] }
            }
            return T(littleEndian: result)
        }
        guard let length = value(at: 0, as: UInt32.self), length >= 24, let returned = value(at: 20, as: UInt32.self),
              returned & privateSize != 0, Int(length) <= buffer.count else { return nil }
        guard let bytes = value(at: 24, as: Int64.self), Int(length) >= 32, bytes >= 0 else { return nil }
        var clone: UInt64?
        if returned & cloneIdentifier != 0, Int(length) >= 40 { clone = value(at: 32, as: UInt64.self) }
        return CloneInfo(privateBytes: bytes, cloneID: clone)
    }
}
