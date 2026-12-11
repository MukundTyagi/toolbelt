import AppKit
import ApplicationServices
import Combine
import CoreLocation
import EventKit

/// Live view of the TCC permissions Toolbelt needs.
///
/// - Accessibility: reading the Finder item under the pointer (AXUIElement)
///   and the global key tap used for the fn / modifier trigger.
/// - Input Monitoring: some macOS versions gate listen-only key taps on this
///   instead of (or as well as) Accessibility.
@MainActor
final class Permissions: ObservableObject {
    static let shared = Permissions()

    @Published private(set) var accessibility = false
    @Published private(set) var inputMonitoring = false
    @Published private(set) var calendar = false
    @Published private(set) var location = false

    /// Required permissions (Accessibility, Input Monitoring) not yet granted.
    var missingRequired: Int { (accessibility ? 0 : 1) + (inputMonitoring ? 0 : 1) }

    private var timer: Timer?

    private init() {
        refresh()
        // TCC changes don't post notifications; poll cheaply while the app runs.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    var allGranted: Bool { accessibility && inputMonitoring }

    func refresh() {
        let ax = AXIsProcessTrusted()
        let im = CGPreflightListenEventAccess()
        if ax != accessibility { accessibility = ax }
        if im != inputMonitoring { inputMonitoring = im }
        let cal = EKEventStore.authorizationStatus(for: .event) == .fullAccess
        if cal != calendar { calendar = cal }
        let loc = locationManager.authorizationStatus
        let locOK = loc == .authorized || loc == .authorizedAlways
        if locOK != location { location = locOK }
    }

    func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        openSettings(pane: "Privacy_Accessibility")
    }

    private let locationManager = CLLocationManager()

    func requestCalendar() {
        CalendarService.shared.requestAccess { [weak self] _ in self?.refresh() }
    }

    func requestLocation() {
        LocationProvider.shared.requestAuthorization { [weak self] _ in self?.refresh() }
    }

    func requestInputMonitoring() {
        _ = CGRequestListenEventAccess()
        openSettings(pane: "Privacy_ListenEvent")
    }

    func openSettings(pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    func openKeyboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
