import AppKit
import CoreWLAN
import IOKit.ps

/// What the Mac is doing right now, as far as triggers care.
struct AwakeContext {
    var runningApps: Set<String> = []
    var frontmostApp: String?
    var onPowerAdapter = true
    /// nil on Macs without a battery.
    var batteryPercent: Int?
    var externalDisplays = 0
    var wifiNetwork: String?
    var mountedVolumes: Set<String> = []
    var cpuPercent = 0.0
    var now = Date()
    var calendar = Calendar.current
}

/// One thing that has to be true for a trigger to keep the Mac awake.
enum AwakeCondition: Codable, Equatable, Hashable {
    case appRunning(bundleID: String, name: String)
    case appFrontmost(bundleID: String, name: String)
    case powerAdapter(connected: Bool)
    case batteryAbove(percent: Int)
    case externalDisplay(connected: Bool)
    case wifi(network: String)
    /// Days are 1 (Sunday) … 7; times are minutes after midnight. An end
    /// before the start runs past midnight.
    case schedule(days: Set<Int>, start: Int, end: Int)
    case driveMounted(name: String)
    case cpuAbove(percent: Int)

    func matches(_ c: AwakeContext) -> Bool {
        switch self {
        case .appRunning(let id, _): return c.runningApps.contains(id)
        case .appFrontmost(let id, _): return c.frontmostApp == id
        case .powerAdapter(let connected): return c.onPowerAdapter == connected
        case .batteryAbove(let p): return (c.batteryPercent ?? 100) > p
        case .externalDisplay(let connected): return (c.externalDisplays > 0) == connected
        case .wifi(let network): return c.wifiNetwork?.caseInsensitiveCompare(network) == .orderedSame
        case .driveMounted(let name): return c.mountedVolumes.contains(name)
        case .cpuAbove(let p): return c.cpuPercent > Double(p)
        case .schedule(let days, let start, let end):
            let parts = c.calendar.dateComponents([.weekday, .hour, .minute], from: c.now)
            let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            let today = parts.weekday ?? 1
            if start <= end {
                return days.contains(today) && minute >= start && minute < end
            }
            // Overnight: the evening part belongs to today, the morning part to yesterday.
            let yesterday = today == 1 ? 7 : today - 1
            return (days.contains(today) && minute >= start) || (days.contains(yesterday) && minute < end)
        }
    }

    var title: String {
        switch self {
        case .appRunning(_, let name): return "\(name) is running"
        case .appFrontmost(_, let name): return "\(name) is in front"
        case .powerAdapter(let on): return on ? "On power adapter" : "On battery"
        case .batteryAbove(let p): return "Battery above \(p)%"
        case .externalDisplay(let on): return on ? "External display connected" : "No external display"
        case .wifi(let n): return "On Wi-Fi “\(n)”"
        case .driveMounted(let n): return "Drive “\(n)” connected"
        case .cpuAbove(let p): return "CPU busier than \(p)%"
        case .schedule(let days, let start, let end):
            return "\(Self.dayList(days)), \(Self.clock(start))–\(Self.clock(end))"
        }
    }

    var symbol: String {
        switch self {
        case .appRunning: return "app"
        case .appFrontmost: return "macwindow"
        case .powerAdapter: return "powerplug"
        case .batteryAbove: return "battery.75percent"
        case .externalDisplay: return "display"
        case .wifi: return "wifi"
        case .schedule: return "calendar"
        case .driveMounted: return "externaldrive"
        case .cpuAbove: return "cpu"
        }
    }

    static func clock(_ minutes: Int) -> String {
        var c = DateComponents(); c.hour = minutes / 60; c.minute = minutes % 60
        let date = Calendar.current.date(from: c) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }

    static func dayList(_ days: Set<Int>) -> String {
        if days.count == 7 { return "Every day" }
        if days == [2, 3, 4, 5, 6] { return "Weekdays" }
        if days == [1, 7] { return "Weekends" }
        let symbols = Calendar.current.shortWeekdaySymbols
        return days.sorted().map { symbols[$0 - 1] }.joined(separator: ", ")
    }
}

/// Keeps the Mac awake while all of its conditions hold.
struct AwakeTrigger: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var enabled = true
    var allowDisplaySleep = false
    var conditions: [AwakeCondition]

    func matches(_ c: AwakeContext) -> Bool {
        enabled && !conditions.isEmpty && conditions.allSatisfy { $0.matches(c) }
    }
}

/// Reads the live state of the Mac for `AwakeContext`.
@MainActor
final class AwakeSampler {
    private var lastCPU: (busy: UInt64, total: UInt64)?

    func sample(needsWiFi: Bool, needsCPU: Bool) -> AwakeContext {
        var c = AwakeContext()
        let apps = NSWorkspace.shared.runningApplications
        c.runningApps = Set(apps.compactMap(\.bundleIdentifier))
        c.frontmostApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let power = Self.power()
        c.onPowerAdapter = power.onAdapter
        c.batteryPercent = power.percent
        c.externalDisplays = Self.externalDisplayCount()
        if needsWiFi { c.wifiNetwork = CWWiFiClient.shared().interface()?.ssid() }
        c.mountedVolumes = Set((FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil,
                                                                      options: [.skipHiddenVolumes]) ?? [])
            .map { FileManager.default.displayName(atPath: $0.path) })
        if needsCPU { c.cpuPercent = cpuPercent() }
        return c
    }

    nonisolated static func power() -> (onAdapter: Bool, percent: Int?) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return (true, nil) }
        let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        let onAdapter = source != kIOPSBatteryPowerValue
        for item in list {
            guard let desc = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any],
                  desc[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = desc[kIOPSCurrentCapacityKey] as? Int,
                  let max = desc[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return (onAdapter, Int((Double(current) / Double(max) * 100).rounded()))
        }
        return (onAdapter, nil)
    }

    nonisolated static func externalDisplayCount() -> Int {
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &ids, &count)
        return ids.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) == 0 && CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }.count
    }

    /// Whole-machine CPU use since the previous sample.
    private func cpuPercent() -> Double {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let user = UInt64(info.cpu_ticks.0), system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2), nice = UInt64(info.cpu_ticks.3)
        let busy = user + system + nice, total = busy + idle
        defer { lastCPU = (busy, total) }
        guard let last = lastCPU, total > last.total else { return 0 }
        return Double(busy - last.busy) / Double(total - last.total) * 100
    }
}
