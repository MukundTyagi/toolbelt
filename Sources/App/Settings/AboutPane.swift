import AppKit
import SwiftUI

struct AboutPane: View {
    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 112, height: 112)
                .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
            Text("Toolbelt")
                .font(.system(size: 28, weight: .bold))
                .padding(.top, 10)
            Text("Version \(AppVersion.display)")
                .font(.callout).foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(.top, 2)
            Text("A menu bar, a launcher, a file wheel and Finder tools: small utilities that make a Mac quicker to use.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 380)
                .padding(.top, 14)

            HStack(spacing: 10) {
                Button { NSWorkspace.shared.open(Links.repository) } label: { Label("GitHub", systemImage: "chevron.left.forwardslash.chevron.right") }
                Button { NSWorkspace.shared.open(Links.issues) } label: { Label("Report a Problem", systemImage: "exclamationmark.bubble") }
                Button { NSWorkspace.shared.open(Links.privacy) } label: { Label("Privacy", systemImage: "hand.raised") }
                Button { NSWorkspace.shared.open(Links.notices) } label: { Label("Acknowledgements", systemImage: "doc.text") }
            }
            .controlSize(.large)
            .padding(.top, 22)

            #if !APP_STORE
            // App Store rule 3.1.1: no links to outside payments (tips included) in the store build.
            Button { NSWorkspace.shared.open(Links.support) } label: {
                Label("Buy Me a Coffee", systemImage: "cup.and.saucer.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.top, 12)
            #endif

            Spacer()
            Text("© 2026 Mukund Tyagi · Open source under the MIT License")
                .font(.caption).foregroundStyle(.tertiary)
                .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 30)
    }
}
