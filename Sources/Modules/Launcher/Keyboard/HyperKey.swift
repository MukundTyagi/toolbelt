import Foundation

/// Caps Lock → F18 through `hidutil` (a per-boot keyboard remap, nothing written to disk);
/// KeyboardHub then turns F18 into ⌃⌥⌘(⇧). Only our own mapping is added or removed.
enum HyperKeyMapping {
    static let capsLock: UInt64 = 0x7_0000_0039
    static let f18: UInt64 = 0x7_0000_006D

    struct Pair: Equatable { var src: UInt64; var dst: UInt64 }

    /// Pure: the mapping list with ours added or removed, keeping everyone else's.
    static func merged(_ existing: [Pair], enable: Bool) -> [Pair] {
        var out = existing.filter { $0.src != capsLock }
        if enable { out.append(Pair(src: capsLock, dst: f18)) }
        else if let mine = existing.first(where: { $0.src == capsLock }), mine.dst != f18 { out.append(mine) }
        return out
    }

    /// Parses `hidutil property --get UserKeyMapping` output.
    static func parse(_ text: String) -> [Pair] {
        var out: [Pair] = []
        var src: UInt64?, dst: UInt64?
        for line in text.split(separator: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            func num() -> UInt64? {
                guard let eq = l.firstIndex(of: "=") else { return nil }
                return UInt64(l[l.index(after: eq)...].trimmingCharacters(in: CharacterSet(charactersIn: " ;")))
            }
            if l.hasPrefix("HIDKeyboardModifierMappingSrc") { src = num() }
            if l.hasPrefix("HIDKeyboardModifierMappingDst") { dst = num() }
            if l.hasPrefix("}") {
                if let s = src, let d = dst { out.append(Pair(src: s, dst: d)) }
                src = nil; dst = nil
            }
        }
        return out
    }

    static func json(_ pairs: [Pair]) -> String {
        let items = pairs.map { "{\"HIDKeyboardModifierMappingSrc\":\($0.src),\"HIDKeyboardModifierMappingDst\":\($0.dst)}" }
        return "{\"UserKeyMapping\":[\(items.joined(separator: ","))]}"
    }

    static func current() -> [Pair] { parse(run(["property", "--get", "UserKeyMapping"])) }

    static var isApplied: Bool { current().contains(Pair(src: capsLock, dst: f18)) }

    static func apply(enable: Bool) {
        #if APP_STORE
        return   // hidutil can't change key mappings from the sandbox
        #endif
        let now = current()
        let next = merged(now, enable: enable)
        guard next != now else { return }
        _ = run(["property", "--set", json(next)])
    }

    @discardableResult
    private static func run(_ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
