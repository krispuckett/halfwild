import Foundation

/// Turns `text/event-stream` lines into (event, data) pairs. Feed it lines in
/// order; it returns a complete event on each blank line.
struct SSEParser {
    struct RawEvent: Equatable {
        let event: String
        let data: String
    }

    private var event = ""
    private var data: [String] = []

    mutating func feed(_ line: String) -> RawEvent? {
        if line.isEmpty { return flush() }
        if line.hasPrefix(":") { return nil } // comment / keep-alive
        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.first == " " { value = value.dropFirst() }
        } else {
            field = Substring(line)
            value = ""
        }
        switch field {
        case "event": event = String(value)
        case "data": data.append(String(value))
        default: break // id, retry: unused
        }
        return nil
    }

    /// Call at end of stream to emit a trailing event with no blank line after it.
    mutating func flush() -> RawEvent? {
        defer { event = ""; data = [] }
        guard !data.isEmpty else { return nil }
        return RawEvent(event: event.isEmpty ? "message" : event, data: data.joined(separator: "\n"))
    }
}

/// Splits an SSE byte stream into lines on LF only. Unlike `AsyncBytes.lines`,
/// it keeps empty lines (the event boundaries) and doesn't break on U+2028 or
/// U+0085, which JSON.stringify leaves unescaped inside `data:`.
struct SSELineSplitter {
    private var buffer: [UInt8] = []

    mutating func push(_ byte: UInt8) -> String? {
        guard byte == 0x0A else { buffer.append(byte); return nil }
        if buffer.last == 0x0D { buffer.removeLast() }
        defer { buffer.removeAll(keepingCapacity: true) }
        return String(decoding: buffer, as: UTF8.self)
    }

    mutating func finish() -> String? {
        guard !buffer.isEmpty else { return nil }
        defer { buffer.removeAll() }
        return String(decoding: buffer, as: UTF8.self)
    }
}
