import Foundation

public struct ProcessInfoRow: Hashable, Sendable {
    public let pid: Int32
    public let cpu: Double
    /// Resident memory in kilobytes.
    public let rssKB: Int
    public let command: String

    public var name: String { (command as NSString).lastPathComponent }
}

public struct ListeningPort: Hashable, Sendable {
    public let pid: Int32
    public let command: String
    public let port: Int
    public let address: String
}

public enum ProcessListing {
    /// Parses `ps -axo pid=,pcpu=,rss=,comm=`.
    public static func parsePS(_ output: String) -> [ProcessInfoRow] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4,
                  let pid = Int32(parts[0]),
                  let cpu = Double(parts[1]),
                  let rss = Int(parts[2]) else { return nil }
            return ProcessInfoRow(pid: pid, cpu: cpu, rssKB: rss, command: String(parts[3]).trimmingCharacters(in: .whitespaces))
        }
    }

    /// Parses `lsof -nP -iTCP -sTCP:LISTEN -F pcn` field output. Deduplicates IPv4/IPv6 listeners.
    public static func parseLsof(_ output: String) -> [ListeningPort] {
        var result: [ListeningPort] = []
        var seen = Set<String>()
        var pid: Int32?
        var command = ""
        for line in output.split(whereSeparator: \.isNewline) {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p":
                pid = Int32(value)
                command = ""
            case "c":
                command = value
            case "n":
                guard let pid, let colon = value.lastIndex(of: ":"),
                      let port = Int(value[value.index(after: colon)...]) else { continue }
                let address = String(value[..<colon])
                let key = "\(pid):\(port)"
                guard seen.insert(key).inserted else { continue }
                result.append(ListeningPort(pid: pid, command: command, port: port, address: address))
            default:
                continue
            }
        }
        return result.sorted { $0.port < $1.port }
    }

    /// `"3000"` or `":3000"` → 3000.
    public static func portQuery(_ query: String) -> Int? {
        var q = query.trimmingCharacters(in: .whitespaces)
        if q.hasPrefix(":") { q.removeFirst() }
        guard !q.isEmpty, q.allSatisfy(\.isNumber), let port = Int(q), (1...65535).contains(port) else { return nil }
        return port
    }

    public static func formatMemory(kilobytes: Int) -> String {
        let mb = Double(kilobytes) / 1024
        return mb >= 1024 ? String(format: "%.1f GB", mb / 1024) : String(format: "%.0f MB", mb)
    }
}

public enum ColorFormatter {
    /// sRGB components in 0...1 → `#RRGGBB`.
    public static func hex(red: Double, green: Double, blue: Double) -> String {
        func byte(_ value: Double) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }
}
