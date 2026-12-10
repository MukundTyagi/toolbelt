import AppKit
import IOKit.ps
import SwiftUI

/// What's playing in Music or Spotify (from their public "player info"
/// notifications, so no permission prompt), with system media-key controls
/// that work for any player.
final class NowPlayingWidget: LauncherWidget {
    private var info: WMedia?
    private var observers: [NSObjectProtocol] = []

    init() {
        super.init(id: "now-playing", title: "Now Playing", symbol: "music.note")
        let dnc = DistributedNotificationCenter.default()
        let players: [(String, String, String)] = [
            ("com.apple.Music.playerInfo", "Music", "com.apple.Music"),
            ("com.spotify.client.PlaybackStateChanged", "Spotify", "com.spotify.client"),
        ]
        for (name, app, bundle) in players {
            observers.append(dnc.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] note in
                let u = note.userInfo ?? [:]
                let state = u["Player State"] as? String ?? ""
                let title = u["Name"] as? String ?? ""
                let artist = u["Artist"] as? String ?? (u["Album"] as? String ?? "")
                let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)?.path
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if state == "Stopped" || title.isEmpty {
                        self.info = nil
                    } else {
                        self.info = WMedia(title: title, artist: artist, app: app, appPath: path, isPlaying: state == "Playing")
                    }
                    self.render()
                }
            })
        }
    }

    override var refreshInterval: TimeInterval { 5 }
    override var primaryTitle: String { info?.isPlaying == true ? "Pause" : "Play" }

    override func refresh() async { render() }

    private func render() {
        if let info { template = .media(info) }
        else { template = .empty(symbol: "music.note", message: "Nothing playing", hint: "Press Space or ↵ to play") }
    }

    override func primary(_ c: LauncherController) {
        c.stayOpen()
        MediaKeys.post(.playPause)
        if var i = info { i.isPlaying.toggle(); info = i; render() }
    }

    override func space(_ c: LauncherController) -> Bool { primary(c); return true }

    override func actions(_ c: LauncherController) -> [LauncherAction] {
        var list = [
            LauncherAction("Next Track", symbol: "forward.fill", shortcut: KeyShortcut(key: .right, modifiers: .command)) { c in c.stayOpen(); MediaKeys.post(.next) },
            LauncherAction("Previous Track", symbol: "backward.fill", shortcut: KeyShortcut(key: .left, modifiers: .command)) { c in c.stayOpen(); MediaKeys.post(.previous) },
        ]
        if let path = info?.appPath {
            list.append(LauncherAction("Open \(info?.app ?? "Player")", symbol: "arrow.up.forward.app", shortcut: .cmd("o")) { _ in
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration())
            })
        }
        return list
    }
}

enum MediaKeys {
    enum Key: Int32 { case playPause = 16, next = 17, previous = 18 }

    /// Posts the hardware media key (NX_KEYTYPE_*), the same as pressing F8/F9/F7.
    static func post(_ key: Key) {
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data1 = Int((key.rawValue << 16) | ((down ? 0xA : 0xB) << 8))
            let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0,
                                           windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}

/// CPU, memory, battery and disk at a glance.
final class SystemWidget: LauncherWidget {
    private var lastTicks: (used: UInt64, total: UInt64)?

    init() { super.init(id: "system", title: "System", symbol: "cpu") }
    override var refreshInterval: TimeInterval { 3 }
    override var primaryTitle: String { "Open Activity Monitor" }

    override func refresh() async {
        var stats: [WStat] = []
        if let cpu = cpuUsage() {
            stats.append(WStat(id: "cpu", label: "CPU", value: "\(Int(cpu * 100))%", fraction: cpu, color: cpu > 0.8 ? .red : .blue))
        }
        if let mem = memoryUsage() {
            stats.append(WStat(id: "mem", label: "Memory", value: "\(Int(mem * 100))%", fraction: mem, color: mem > 0.85 ? .orange : .purple))
        }
        if let battery = Self.battery() {
            let label = battery.charging ? "Charging" : "Battery"
            stats.append(WStat(id: "bat", label: label, value: "\(battery.percent)%", fraction: Double(battery.percent) / 100,
                               color: battery.percent < 20 && !battery.charging ? .red : .green))
        }
        if let disk = Self.diskFree() {
            stats.append(WStat(id: "disk", label: "Disk free", value: disk.text, fraction: 1 - disk.usedFraction,
                               color: disk.usedFraction > 0.9 ? .red : .teal))
        }
        template = .stats(stats)
    }

    private func cpuUsage() -> Double? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard r == KERN_SUCCESS else { return nil }
        let user = UInt64(info.cpu_ticks.0), sys = UInt64(info.cpu_ticks.1), idle = UInt64(info.cpu_ticks.2), nice = UInt64(info.cpu_ticks.3)
        let used = user + sys + nice, total = used + idle
        defer { lastTicks = (used, total) }
        guard let last = lastTicks, total > last.total else { return Double(used) / Double(max(total, 1)) }
        return Double(used - last.used) / Double(total - last.total)
    }

    private func memoryUsage() -> Double? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard r == KERN_SUCCESS else { return nil }
        let page = Double(vm_kernel_page_size)
        let used = Double(UInt64(stats.active_count) + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * page
        return min(1, used / Double(ProcessInfo.processInfo.physicalMemory))
    }

    static func battery() -> (percent: Int, charging: Bool)? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let cap = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            let charging = (d[kIOPSIsChargingKey] as? Bool) ?? false
            return (cap * 100 / max, charging)
        }
        return nil
    }

    static func diskFree() -> (text: String, usedFraction: Double)? {
        let url = URL(fileURLWithPath: "/")
        guard let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
              let free = v.volumeAvailableCapacityForImportantUsage, let total = v.volumeTotalCapacity, total > 0 else { return nil }
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useGB, .useTB]
        return (f.string(fromByteCount: free).replacingOccurrences(of: " ", with: ""), 1 - Double(free) / Double(total))
    }

    override func primary(_ c: LauncherController) {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }
}

