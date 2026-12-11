import AppKit
import SwiftUI

struct PermissionsView: View {
    @ObservedObject var permissions: Permissions

    var body: some View {
        Form {
            Section {
                Text("The file wheel reads the Finder item under your pointer and listens for the fn key. macOS asks you to allow both once.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("Required for the file wheel") {
                row(title: "Accessibility",
                    detail: "Find the file under the pointer in Finder and on the Desktop.",
                    granted: permissions.accessibility,
                    action: permissions.requestAccessibility)
                row(title: "Input Monitoring",
                    detail: "Notice when you hold or tap the fn key.",
                    granted: permissions.inputMonitoring,
                    action: permissions.requestInputMonitoring)
            }
            Section("Optional, for launcher widgets") {
                row(title: "Calendar",
                    detail: "Show your next events in the launcher's Schedule and Next Event widgets.",
                    granted: permissions.calendar,
                    action: permissions.requestCalendar)
                row(title: "Location",
                    detail: "Local weather (otherwise your city setting or time zone is used).",
                    granted: permissions.location,
                    action: permissions.requestLocation)
            }
            if Sandbox.isActive {
                Section("Files") {
                    FolderAccessList(caption: "The File Wheel and file search work inside these folders. Your home folder covers everything in it.")
                }
            }
            Section("Tip") {
                HStack(alignment: .top) {
                    Text("If tapping fn opens the emoji picker or dictation, set **Keyboard → Press 🌐 key to → Do Nothing**, or use the hold-fn trigger (default), which leaves a quick tap alone.")
                        .font(.callout)
                    Spacer()
                    Button("Keyboard Settings…") { permissions.openKeyboardSettings() }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { permissions.refresh() }
    }

    private func row(title: String, detail: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(granted ? .green : .red)
                .font(.title3)
            VStack(alignment: .leading) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted {
                Button("Allow…", action: action)
            } else {
                Text("Allowed").foregroundStyle(.secondary)
            }
        }
    }
}
