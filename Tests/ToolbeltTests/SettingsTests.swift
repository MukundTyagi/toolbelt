import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Toolbelt

@MainActor
final class SettingsTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = "toolbelt.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    // MARK: - Key combos

    func testComboStorageAndDisplay() throws {
        let combo = KeyCombo(keyCode: 13, modifiers: [.control, .option, .capsLock])   // W; caps lock ignored
        XCTAssertEqual(combo.modifiers, [.control, .option])
        XCTAssertEqual(KeyCombo(storage: combo.storage), combo)
        XCTAssertNil(KeyCombo(storage: "nonsense"))
        XCTAssertEqual(KeyCombo(keyCode: 49, modifiers: .command).display, "⌘Space")
        XCTAssertEqual(KeyCombo(keyCode: 49, modifiers: [.command, .shift, .control]).keycaps, ["⌃", "⇧", "⌘", "Space"])
        XCTAssertTrue(KeyCombo(keyCode: 122, modifiers: []).isValidGlobal, "F1 alone is fine")
        XCTAssertFalse(KeyCombo(keyCode: 0, modifiers: .shift).isValidGlobal, "⇧A would break typing")
    }

    // MARK: - Shortcuts

    func testDefaultsSetClearAndReset() {
        let s = Shortcuts(defaults: defaults, domain: suite)
        XCTAssertEqual(s.combo("menubar.toggle"), KeyCombo(keyCode: 11, modifiers: [.command, .option]))
        XCTAssertNil(s.combo("launcher.clipboard"))
        XCTAssertTrue(s.isDefault("menubar.toggle"))

        s.set(nil, for: "menubar.toggle")
        XCTAssertNil(s.combo("menubar.toggle"))
        XCTAssertEqual(s.status("menubar.toggle"), .unassigned)
        XCTAssertFalse(s.isDefault("menubar.toggle"))

        s.reset("menubar.toggle")
        XCTAssertNotNil(s.combo("menubar.toggle"))
        XCTAssertEqual(s.status("menubar.toggle"), .inactive, "assigned but nothing bound")
    }

    func testAssigningTakenKeysMovesThem() {
        let s = Shortcuts(defaults: defaults, domain: suite)
        let wheel = s.combo("filewheel.open")!
        let displaced = s.set(wheel, for: "launcher.clipboard")
        XCTAssertEqual(displaced, "Open File Wheel at the Pointer")
        XCTAssertEqual(s.combo("launcher.clipboard"), wheel)
        XCTAssertNil(s.combo("filewheel.open"))
        XCTAssertEqual(s.conflict(for: wheel, excluding: "filewheel.open"), "Clipboard History")

        // Restoring the default can't steal the keys back.
        s.reset("filewheel.open")
        XCTAssertNil(s.combo("filewheel.open"))
        XCTAssertEqual(s.combo("launcher.clipboard"), wheel)

        s.resetAll()
        XCTAssertEqual(s.combo("filewheel.open"), wheel)
        XCTAssertNil(s.combo("launcher.clipboard"))
    }

    func testConflictsIncludeLauncherItems() {
        let s = Shortcuts(defaults: defaults, domain: suite)
        let combo = KeyCombo(keyCode: 17, modifiers: [.control, .option, .command])
        s.externalUses = { [(title: "Safari", combo: combo)] }
        XCTAssertEqual(s.conflict(for: combo, excluding: nil), "Safari")
    }

    func testMigratesOldLauncherAndMenuBarSettings() {
        defaults.set(Int(kVK_ANSI_K), forKey: "launcher.hotkey.code")
        defaults.set(Int(NSEvent.ModifierFlags([.control, .command]).rawValue), forKey: "launcher.hotkey.mods")
        defaults.set(false, forKey: "menubar.hotKeyEnabled")
        let s = Shortcuts(defaults: defaults, domain: suite)
        XCTAssertEqual(s.combo("launcher.open"), KeyCombo(keyCode: UInt32(kVK_ANSI_K), modifiers: [.control, .command]))
        XCTAssertNil(s.combo("menubar.toggle"))

        // Only once: later changes stick.
        s.set(nil, for: "launcher.open")
        XCTAssertNil(Shortcuts(defaults: defaults, domain: suite).combo("launcher.open"))
    }

    func testBindingRegistersAndPauseReleases() {
        let s = Shortcuts(defaults: defaults, domain: suite)
        // An unusual combination nothing else will hold.
        s.set(KeyCombo(keyCode: UInt32(kVK_F19), modifiers: [.control, .option, .shift, .command]), for: "general.settings")
        s.bind("general.settings") {}
        XCTAssertEqual(s.status("general.settings"), .ready)
        s.pause()
        XCTAssertTrue(s.isPaused)
        s.resume()
        XCTAssertEqual(s.status("general.settings"), .ready)
        s.unbind("general.settings")
        XCTAssertEqual(s.status("general.settings"), .inactive)
    }

    // MARK: - Feature switches

    func testFeatureFlagsFilterItems() {
        let flags = FeatureFlags(defaults: defaults)
        XCTAssertTrue(flags.allows(itemID: "cmd:ask-ai"))
        flags.set(.ai, on: false)
        flags.set(.windows, on: false)
        XCTAssertFalse(flags.allows(itemID: "cmd:ask-ai"))
        XCTAssertFalse(flags.allows(itemID: "ai:summarize"))
        XCTAssertFalse(flags.allows(itemID: "fallback:ai"))
        XCTAssertFalse(flags.allows(itemID: "cmd:window-left-half"))
        XCTAssertTrue(flags.allows(itemID: "cmd:lock-screen"))
        XCTAssertTrue(flags.allows(itemID: "app:com.apple.Safari"), "apps are never switched off")
        XCTAssertFalse(FeatureFlags(defaults: defaults).isOn(.ai), "kept across launches")
    }

    func testEveryBuiltInCommandIsKnown() {
        // A command added later should be given a feature on purpose, or left always-on here.
        let alwaysOn: Set<String> = ["search-files", "manage-widgets", "toggle-widgets", "clipboard-history", "search-snippets",
                                     "create-snippet", "import-snippets", "launcher-settings", "toolbelt-settings",
                                     "file-wheel-selection", "undo-file-change", "quit-toolbelt", "themes", "import-theme",
                                     "sync-now", "system-settings"]
        for id in alwaysOn { XCTAssertNil(LauncherFeature.owner(ofItem: "cmd:" + id), id) }
        XCTAssertEqual(LauncherFeature.owner(ofItem: "cmd:empty-trash"), .system)
        XCTAssertEqual(LauncherFeature.owner(ofItem: "cmd:daily-note"), .notes)
    }

    // MARK: - Export, import, reset

    func testExportImportRoundTrip() throws {
        defaults.set("tapFn", forKey: "wheel.trigger")
        defaults.set("1:256", forKey: "shortcut.launcher.files")
        defaults.set(["ai"], forKey: "features.off")
        defaults.set(12345.0, forKey: "launcher.sync.lastSync")       // this Mac's state
        defaults.set("x", forKey: "SomeOtherApp.key")

        let snap = SettingsData.snapshot(defaults, domain: suite)
        XCTAssertEqual(snap["wheel.trigger"] as? String, "tapFn")
        XCTAssertNil(snap["launcher.sync.lastSync"])
        XCTAssertNil(snap["SomeOtherApp.key"])

        let data = try PropertyListSerialization.data(fromPropertyList: snap, format: .xml, options: 0)
        let decoded = try SettingsData.decode(data)

        SettingsData.clear(defaults, domain: suite)
        XCTAssertNil(defaults.string(forKey: "wheel.trigger"))
        XCTAssertEqual(defaults.double(forKey: "launcher.sync.lastSync"), 12345, "reset keeps sync state")

        SettingsData.apply(decoded, to: defaults, domain: suite)
        XCTAssertEqual(defaults.string(forKey: "wheel.trigger"), "tapFn")
        XCTAssertEqual(defaults.string(forKey: "shortcut.launcher.files"), "1:256")
        XCTAssertEqual(defaults.stringArray(forKey: "features.off"), ["ai"])
        XCTAssertNil(defaults.object(forKey: "toolbelt.settingsVersion"), "the marker isn't a setting")
    }

    func testImportRejectsOtherFiles() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: ["wheel.trigger": "tapFn"], format: .xml, options: 0)
        XCTAssertThrowsError(try SettingsData.decode(data))
        XCTAssertThrowsError(try SettingsData.decode(Data("not a plist".utf8)))
    }

    // MARK: - Search

    func testSettingsSearch() {
        XCTAssertTrue(SettingsIndex.search("clipboard").contains { $0.pane == .launcher && $0.tab == .clipboard })
        XCTAssertTrue(SettingsIndex.search("fn").contains { $0.pane == .filewheel })
        XCTAssertTrue(SettingsIndex.search("keybind").contains { $0.pane == .shortcuts })
        XCTAssertTrue(SettingsIndex.search("disable ai").contains { $0.pane == .features })
        XCTAssertTrue(SettingsIndex.search("zzqx").isEmpty)
    }
}
