import InstallerCore
import SwiftUI

/// Full macOS installers Apple offers for this Mac, grouped by release, newest first.
struct MacCatalogView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var expanded: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "apple.logo").font(.system(size: 26)).foregroundStyle(Palette.mac.gradient)
                VStack(alignment: .leading) {
                    Text("Download macOS").font(.title2.weight(.semibold))
                    Text("Full installers from Apple, saved to Applications.").foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.loadCatalog() } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(model.catalogLoading).help("Reload")
            }
            .padding(20)
            Divider()

            Group {
                if model.catalogLoading && model.catalog.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Asking Apple for available versions…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error = model.catalogError, model.catalog.isEmpty {
                    Label(error, systemImage: "wifi.exclamationmark").foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(MacInstaller.families(model.catalog), id: \.title) { family in
                            DisclosureGroup(isExpanded: Binding(
                                get: { expanded.contains(family.title) },
                                set: { if $0 { expanded.insert(family.title) } else { expanded.remove(family.title) } })) {
                                ForEach(family.releases) { r in row(r) }
                            } label: {
                                HStack {
                                    Text(family.title).font(.headline)
                                    Spacer()
                                    Text("\(family.releases.count) versions").foregroundStyle(.secondary)
                                    if let newest = family.releases.first { row(newest, compact: true) }
                                }
                            }
                        }
                    }
                    .listStyle(.inset)
                }
            }
            .frame(minHeight: 340)

            Divider()
            HStack {
                Text("Older systems need a local installer app: add it with Add ISO.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 600, height: 520)
        .onAppear { if model.catalog.isEmpty { model.loadCatalog() } }
    }

    @ViewBuilder
    private func row(_ r: MacRelease, compact: Bool = false) -> some View {
        HStack {
            if !compact {
                Text(r.version).monospacedDigit()
                Text(r.build).foregroundStyle(.secondary).font(.caption)
                Spacer()
                Text(bytes(r.sizeBytes)).foregroundStyle(.secondary).font(.caption)
            }
            if let p = model.downloading[r.version] {
                ProgressView(value: p).frame(width: 90)
                Text("\(Int(p * 100))%").font(.caption).monospacedDigit().frame(width: 34)
            } else {
                Button(compact ? "Get \(r.version)" : "Download") { model.download(r) }
                    .controlSize(.small)
            }
        }
    }
}
