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
            Text("A launcher, a menu bar manager, a file wheel, Finder tools and Keep Awake: small utilities that make a Mac quicker to use.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 380)
                .padding(.top, 14)

            HStack(spacing: 10) {
                Button { NSWorkspace.shared.open(Links.support) } label: { Label("Support", systemImage: "questionmark.circle") }
                Button { NSWorkspace.shared.open(Links.issues) } label: { Label("Report a Problem", systemImage: "exclamationmark.bubble") }
                Button { NSWorkspace.shared.open(Links.repository) } label: { Label("Source Code", systemImage: "chevron.left.forwardslash.chevron.right") }
            }
            .controlSize(.large)
            .padding(.top, 22)

            CoffeeButton()
                .padding(.top, 12)

            Spacer()
            HStack(spacing: 14) {
                Link("Privacy Policy", destination: Links.privacy)
                Link("Terms of Use", destination: Links.terms)
                Link("Acknowledgements", destination: Links.notices)
            }
            .font(.caption)
            .padding(.bottom, 6)
            Text("© 2026 PULSE-GRID · Made by Mukund Tyagi · Open source under the MIT License")
                .font(.caption).foregroundStyle(.tertiary)
                .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 30)
    }
}

/// “Buy Me a Coffee”: an Apple in-app purchase in the App Store build
/// (App Store rule 3.1.1 forbids outside payment links there), a web link otherwise.
private struct CoffeeButton: View {
    #if APP_STORE
    @ObservedObject private var tips = TipJar.shared

    var body: some View {
        VStack(spacing: 6) {
            switch tips.state {
            case .unavailable:
                EmptyView()
            case .thanks:
                Label("Thank you for the coffee!", systemImage: "heart.fill")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            default:
                Button { Task { await tips.buy() } } label: {
                    HStack(spacing: 6) {
                        if tips.state == .purchasing { ProgressView().controlSize(.small) }
                        Label(tips.product.map { "Buy Me a Coffee · \($0.displayPrice)" } ?? "Buy Me a Coffee",
                              systemImage: "cup.and.saucer.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(tips.product == nil || tips.state == .purchasing)
                Text("An optional tip. It unlocks nothing, and it keeps Toolbelt going.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if case .failed(let message) = tips.state {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { tips.start() }
    }
    #else
    var body: some View {
        Button { NSWorkspace.shared.open(Links.tip) } label: {
            Label("Buy Me a Coffee", systemImage: "cup.and.saucer.fill")
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }
    #endif
}

