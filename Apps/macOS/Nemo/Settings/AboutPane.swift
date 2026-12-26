import AppKit
import SwiftUI
import NemoCore

struct AboutSettingsView: View {
    @State private var showsAcknowledgements = false

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Version \(short) (\(build))"
    }

    private var copyright: String {
        Bundle.main.infoDictionary?["NSHumanReadableCopyright"] as? String ?? ""
    }

    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 112, height: 112)
                .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
            Text(AppIdentity.name).font(.largeTitle.weight(.semibold))
            Text(version).foregroundStyle(.secondary).textSelection(.enabled)
            Text("A fast, private, native assistant for your Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            Button("Built by \(AppIdentity.companyName)") { NSWorkspace.shared.open(AppIdentity.nemoPageURL) }
                .buttonStyle(.plain)
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("Website") { NSWorkspace.shared.open(AppIdentity.websiteURL) }
                Button("Acknowledgements…") { showsAcknowledgements = true }
            }
            .padding(.top, 8)
            Spacer()
            Text(copyright).font(.caption).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .sheet(isPresented: $showsAcknowledgements) { AcknowledgementsView() }
    }
}

private struct AcknowledgementsView: View {
    @Environment(\.dismiss) private var dismiss

    private var notices: AttributedString {
        guard let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return AttributedString("Acknowledgements are unavailable.")
        }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Acknowledgements").font(.title2.weight(.semibold))
            ScrollView {
                Text(notices)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 600, height: 480)
    }
}
