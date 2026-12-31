// swift-tools-version: 6.0
import PackageDescription

// No third-party dependencies: only Apple frameworks and tools shipped with macOS.
let package = Package(
    name: "USBInstaller",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "USBInstaller", targets: ["USBInstaller"]),
        .executable(name: "usb-installer", targets: ["usb-installer"]),
        .library(name: "InstallerCore", targets: ["InstallerCore"]),
    ],
    targets: [
        // Disk layout, Ventoy, macOS installers, drive discovery and the privileged writer.
        .target(name: "InstallerCore"),
        // Command line: --list, --check, and the root-only `write` job the app launches.
        .executableTarget(name: "usb-installer", dependencies: ["InstallerCore"]),
        // SwiftUI app.
        .executableTarget(name: "USBInstaller", dependencies: ["InstallerCore"]),
        .testTarget(name: "InstallerCoreTests", dependencies: ["InstallerCore"]),
    ],
    swiftLanguageModes: [.v5]
)
