import AppKit
import SwiftUI
import InstallerCore

@main
enum EntryPoint {
    @MainActor static func main() {
        let args = CommandLine.arguments
        if args.dropFirst().first == "--write-plan" {
            guard args.count == 3 else { exit(1) }
            exit(Writer.runPlan(at: args[2]))
        }
        USBInstallerApp.main()
    }
}

struct USBInstallerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()
    @StateObject private var updater = Updater()

    var body: some Scene {
        WindowGroup("USB Installer") {
            ContentView()
                .environmentObject(model)
                .environmentObject(updater)
                .frame(minWidth: 860, minHeight: 560)
                .onAppear {
                    model.rescan()
                    model.watchDrives()
                    updater.start()
                }
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.check(userInitiated: true) }
            }
        }

        Settings {
            SettingsView().environmentObject(updater)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // `swift run` starts a bare executable; make it a regular foreground app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct SettingsView: View {
    @EnvironmentObject var updater: Updater
    @AppStorage(Updater.autoCheckKey) private var autoCheck = true

    var body: some View {
        Form {
            Toggle("Check for updates automatically", isOn: $autoCheck)
            LabeledContent("Version", value: Updater.currentVersion)
            LabeledContent("Updates from", value: "github.com/\(Updater.repository)")
            HStack {
                Button("Check Now") { updater.check(userInitiated: true) }
                UpdateStatus()
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

struct UpdateStatus: View {
    @EnvironmentObject var updater: Updater

    var body: some View {
        switch updater.state {
        case .idle: EmptyView()
        case .checking: ProgressView().controlSize(.small)
        case .upToDate: Label("Up to date", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        case .available(let r):
            Button("Update to \(r.version)") { updater.prompt(r) }.buttonStyle(.borderedProminent)
        case .downloading(_, let p): ProgressView(value: p).frame(width: 120)
        case .installing: Text("Restarting…")
        case .failed(let m): Label(m, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).lineLimit(2)
        }
    }
}
