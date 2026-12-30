// ByteCodecs/ZlibStream.swift

/// Unpacks messages that come one after the other as one stream, so that each may repeat what was in those before it.
///
///     var stream = ZlibStream()
///     while let part = try connection.next() { if let message = try stream.decompress(part.span) { show(message) } }
///
/// Whoever sends them ends each with a flush (`Z_SYNC_FLUSH`), whose last bytes are 00 00 FF FF. WebSockets with `permessage-deflate` leave those
/// away: `append` the message and then these four, and call `inflatePending`.
public struct ZlibStream: ~Copyable, Sendable {
    private static let window = 32_768
    /// What came out, of which at least the last 32 KB are kept, and room for more from `end` on.
    private var out = [UInt8](repeating: 0, count: 4 * window), end = 0
    private var pending: [UInt8] = []
    private let isRaw: Bool, limit: Int
    private var hasHeader = false, isBroken = false

    /// - Parameters:
    ///   - raw: Whether it is only Deflate (RFC 1951), without the header of zlib (RFC 1950).
    ///   - limit: How large a message may be, packed or not. A thousandth of that is enough to make one so large.
    public init(raw: Bool = false, limit: Int = 64 << 20) { isRaw = raw; self.limit = limit }

    /// Begins anew, for another connection.
    public mutating func reset() { end = 0; pending = []; hasHeader = false; isBroken = false }

    /// Keeps a part of a message for later.
    public mutating func append(_ part: Span<UInt8>) throws(CodecError) {
        guard part.count <= limit &- pending.count else { isBroken = true; throw .unsupported }
        pending.append(addingCapacity: part.count) { for i in part.indices { $0.append(part[i]) } }
    }
    /// Takes the next part. Returns the message if this was its last one.
    public mutating func decompress(_ part: Span<UInt8>) throws(CodecError) -> [UInt8]? {
        try append(part)
        return pending.suffix(4).elementsEqual([0, 0, 0xFF, 0xFF]) ? try inflatePending() : nil
    }
    /// Unpacks what was kept. After an error, only `reset` helps.
    public mutating func inflatePending() throws(CodecError) -> [UInt8] {
        if isBroken { throw .damaged }
        if pending.isEmpty { return [] }
        isBroken = true
        var start = 0
        if !isRaw, !hasHeader {
            let header = ByteView(pending.span).u16(0)
            guard pending.count >= 2, header &>> 8 & 15 == 8, header % 31 == 0 else { throw .damaged }
            // It would need a dictionary that both sides know.
            guard header & 0x20 == 0 else { throw .unsupported }
            hasHeader = true; start = 2
        }
        let first = end
        do {
            var stream = InflateStream(pending.span.extracting(start...).bytes)
            while true {
                var span = out.mutableSpan, place = span.mutableBytes
                if try stream.read(into: &place, at: &end, stopsAtEnd: true) { break }
                guard end &- first <= limit else { throw .unsupported }
                out.append(contentsOf: repeatElement(0, count: out.count))
            }
        }
        guard end &- first <= limit else { throw .unsupported }
        let message = [UInt8](out[first..<end])
        if end > 3 * Self.window {
            out.replaceSubrange(..<Self.window, with: out[(end &- Self.window)..<end]); end = Self.window
            if out.count > 32 * Self.window { out = [UInt8](out[..<(4 * Self.window)]) }
        }
        pending.removeAll(keepingCapacity: pending.capacity < 32 * Self.window)
        isBroken = false
        return message
    }
}
