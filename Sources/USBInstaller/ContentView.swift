import InstallerCore
import SwiftUI
import UniformTypeIdentifiers

/// Colors used for partitions in the layout bar and for image rows.
enum Palette {
    static let iso = Color(red: 0.20, green: 0.52, blue: 0.98)
    static let mac = Color(red: 0.62, green: 0.36, blue: 0.96)
    static let efi = Color(red: 0.98, green: 0.62, blue: 0.18)
    static let free = Color.secondary.opacity(0.18)
}

func bytes(_ n: UInt64) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var updater: Updater
    @State private var importing = false
    @State private var showCatalog = false
    @State private var confirm = false
    @State private var dropTargeted = false

    var body: some View {
        HSplitView {
            imagesPane
                .frame(minWidth: 420, idealWidth: 480)
            drivePane
                .frame(minWidth: 360, idealWidth: 380)
        }
        .toolbar {
            ToolbarItemGroup {
                Button { importing = true } label: { Label("Add ISO", systemImage: "plus.circle") }
                    .help("Add ISO files or macOS installer apps")
                Button { showCatalog = true } label: { Label("Download macOS", systemImage: "icloud.and.arrow.down") }
                    .help("Download a full macOS installer from Apple")
            }
            ToolbarItem(placement: .status) {
                if case .available(let r) = updater.state {
                    Button { updater.prompt(r) } label: { Label("Update \(r.version)", systemImage: "arrow.down.app.fill") }
                        .tint(.green)
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "iso") ?? .diskImage, .applicationBundle],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.add(urls) }
        }
        .sheet(isPresented: $showCatalog) { MacCatalogView().environmentObject(model) }
        .sheet(isPresented: Binding(get: { model.phase != .idle }, set: { if !$0 { model.phase = .idle } })) {
            ProgressSheet().environmentObject(model)
        }
        .alert("Something went wrong", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        } message: { Text(model.message ?? "") }
        .confirmationDialog(confirmTitle, isPresented: $confirm, titleVisibility: .visible) {
            Button("Erase and Write", role: .destructive) { model.write() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every partition and file on this drive will be erased. Back up your files first.")
        }
    }

    private var confirmTitle: String {
        guard let d = model.drive else { return "" }
        return "Erase \(d.mediaName) (\(d.identifier), \(bytes(d.totalSize)))?"
    }

    // MARK: Images

    private var imagesPane: some View {
        VStack(spacing: 0) {
            List {
                Section {
                    if model.images.isEmpty {
                        EmptyImages()
                    }
                    ForEach(model.images) { image in
                        ImageRow(image: image) { model.remove(image) }
                    }
                } header: {
                    SectionHeader(title: "On the USB drive", systemImage: "square.stack.3d.up.fill")
                }

                let suggestions = model.found.filter { url in !model.images.contains { $0.path == url.resolvingSymlinksInPath().path } }
                if !suggestions.isEmpty {
                    Section {
                        ForEach(suggestions, id: \.self) { url in
                            SuggestionRow(url: url) { model.add([url]) }
                        }
                    } header: {
                        SectionHeader(title: "Found on this Mac", systemImage: "magnifyingglass")
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        }
        .background(dropTargeted ? Palette.iso.opacity(0.08) : Color.clear)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in model.add([url]) } }
                }
            }
            return true
        }
    }

    // MARK: Drive and plan

    private var drivePane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SectionHeader(title: "USB drive", systemImage: "externaldrive.fill.badge.plus")
                if model.drives.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "cable.connector").font(.title).foregroundStyle(.secondary)
                        Text("Connect a USB drive. Only removable USB drives up to 2 TB are shown.")
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                } else {
                    ForEach(model.drives) { d in DriveCard(drive: d, selected: model.selectedDrive == d.id) { model.selectedDrive = d.id } }
                }

                SectionHeader(title: "Layout", systemImage: "chart.bar.doc.horizontal")
                PlanView(plan: model.plan, isos: model.isos, apps: model.apps)

                Button { confirm = true } label: {
                    Label("Create Bootable USB", systemImage: "bolt.fill")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!model.canWrite)

                Text("ISO files boot through Ventoy \(Ventoy.version). Each macOS installer gets its own partition made by Apple's createinstallmedia.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
        }
        .background(.background.secondary)
    }
}

struct SectionHeader: View {
    let title: String
    let systemImage: String
    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.headline)
            .foregroundStyle(.primary)
    }
}

struct EmptyImages: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "opticaldisc").font(.system(size: 40)).foregroundStyle(Palette.iso.gradient)
            Text("Drop ISO files or macOS installers here").font(.title3.weight(.medium))
            Text("Windows, Linux and other bootable ISOs go to Ventoy. macOS installers get their own partition.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
    }
}

struct ImageIcon: View {
    let kind: ImageKind
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill((kind == .iso ? Palette.iso : Palette.mac).gradient)
            Image(systemName: kind == .iso ? "opticaldisc.fill" : "apple.logo")
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
        }
        .frame(width: 32, height: 32)
    }
}

struct ImageRow: View {
    let image: SourceImage
    let remove: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            ImageIcon(kind: image.kind)
            VStack(alignment: .leading, spacing: 2) {
                Text(image.kind == .macOS ? URL(fileURLWithPath: image.path).deletingPathExtension().lastPathComponent : image.name)
                    .font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text("\(image.kind == .iso ? "ISO · Ventoy" : "macOS installer · own partition") · \(bytes(image.size))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: remove) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.plain).help("Remove")
        }
        .padding(.vertical, 4)
    }
}

struct SuggestionRow: View {
    let url: URL
    let add: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            ImageIcon(kind: url.pathExtension.lowercased() == "app" ? .macOS : .iso).opacity(0.6)
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button("Add", action: add).controlSize(.small)
        }
    }
}

struct DriveCard: View {
    let drive: Drive
    let selected: Bool
    let select: () -> Void
    var body: some View {
        Button(action: select) {
            HStack(spacing: 12) {
                Image(systemName: "externaldrive.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(selected ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(drive.mediaName).font(.body.weight(.semibold))
                    Text("\(drive.identifier) · \(bytes(drive.totalSize))\(drive.volumes.isEmpty ? "" : " · " + drive.volumes.joined(separator: ", "))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(.background))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Color.accentColor : .secondary.opacity(0.25), lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
    }
}

struct PlanView: View {
    let plan: AppModel.PlanSummary
    let isos: [SourceImage]
    let apps: [SourceImage]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let layout = plan.layout {
                let total = Double(layout.gpt.totalSectors * sectorSize)
                let isoBytes = Double(isos.reduce(0) { $0 + $1.size })
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        segment(Palette.iso, max(isoBytes, total * 0.01) / total, geo.size.width)
                        segment(Palette.free, max(Double(layout.ventoy.sizeBytes) - isoBytes, 0) / total, geo.size.width)
                        segment(Palette.efi, max(Double(layout.efi.sizeBytes) / total, 0.008), geo.size.width)
                        ForEach(Array(layout.macPartitions.enumerated()), id: \.offset) { _, p in
                            segment(Palette.mac, Double(p.sizeBytes) / total, geo.size.width)
                        }
                    }
                }
                .frame(height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 6))

                legend(Palette.iso, "Ventoy (exFAT)", "\(isos.count) ISO · \(bytes(layout.ventoy.sizeBytes))")
                legend(Palette.efi, "VTOYEFI", "boot · \(bytes(layout.efi.sizeBytes))")
                ForEach(Array(zip(apps, layout.macPartitions)), id: \.0.id) { app, p in
                    legend(Palette.mac, URL(fileURLWithPath: app.path).deletingPathExtension().lastPathComponent, bytes(p.sizeBytes))
                }
                if let free = plan.free {
                    Text("Free space for more ISO files later: \(bytes(free))").font(.caption).foregroundStyle(.secondary)
                }
            } else if let error = plan.error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else {
                Text("Choose a drive to see the layout.").foregroundStyle(.secondary)
            }
        }
    }

    private func segment(_ color: Color, _ fraction: Double, _ width: CGFloat) -> some View {
        Rectangle().fill(color.gradient).frame(width: max(3, width * fraction))
    }

    private func legend(_ color: Color, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(title).lineLimit(1)
            Spacer()
            Text(detail).foregroundStyle(.secondary).monospacedDigit()
        }
        .font(.callout)
    }
}

struct ProgressSheet: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 18) {
            switch model.phase {
            case .working(let title, let detail, let fraction):
                Image(systemName: "externaldrive.fill.badge.timemachine")
                    .font(.system(size: 44)).foregroundStyle(Palette.iso.gradient)
                    .symbolEffect(.pulse)
                Text(title).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                if let fraction { ProgressView(value: fraction) } else { ProgressView().progressViewStyle(.linear) }
                Text(detail.isEmpty ? " " : detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Text("Do not unplug the drive.").font(.callout).foregroundStyle(.secondary)
            case .finished(let text):
                Image(systemName: "checkmark.circle.fill").font(.system(size: 52)).foregroundStyle(.green)
                Text(text).font(.title3.weight(.semibold))
                Button("Done") { model.phase = .idle }.keyboardShortcut(.defaultAction)
            case .failed(let text):
                Image(systemName: "xmark.octagon.fill").font(.system(size: 52)).foregroundStyle(.red)
                Text(text).multilineTextAlignment(.center).textSelection(.enabled)
                Button("Close") { model.phase = .idle }.keyboardShortcut(.defaultAction)
            case .idle:
                EmptyView()
            }
            if !model.log.isEmpty {
                ScrollView {
                    Text(model.log.joined(separator: "\n"))
                        .font(.caption.monospaced()).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
                .frame(height: 90)
                .padding(8)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(28)
        .frame(width: 460)
        .interactiveDismissDisabled(model.busy)
    }
}
