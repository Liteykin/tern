import Foundation
import TernCore

/// Puts Tern.app together. Swift's package manager builds the program, and this adds what makes an app of it.
struct AppBundle {
    private static let resources = URL(filePath: "Sources/Tern/Resources"), oldest = "14.0"
    let configuration: Configuration
    init(_ configuration: Configuration) { self.configuration = configuration }

    private var app: URL { configuration.folder.appending(path: "Tern.app") }
    private var contents: URL { app.appending(path: "Contents") }

    func build() async throws -> URL {
        let files = FileManager.default, program = contents.appending(path: "MacOS/Tern"), extras = contents.appending(path: "Resources")
        for folder in [program.deletingLastPathComponent(), extras] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }

        let compile = ["swift", "build", "--configuration", "release", "--product", "Tern"] + configuration.architectures.flatMap { ["--arch", $0] }
        try await Shell.run(compile)
        let products = URL(filePath: try await Shell.text(compile + ["--show-bin-path"]))
        try? files.removeItem(at: program)
        try files.copyItem(at: products.appending(path: "Tern"), to: program)
        // Names of things inside the program are only of use to a debugger, which finds them in Tern.dSYM.
        try await Shell.text(["strip", "-x", program.path])
        // The package manager notes down the oldest macOS as the one the app was made with, and macOS would then hide everything newer from it.
        let sdk = try await Shell.text(["xcrun", "--show-sdk-version"])
        try await Shell.text(["vtool", "-set-build-version", "macos", Self.oldest, sdk, "-replace", "-output", program.path, program.path])

        try AppIcon.write(to: extras.appending(path: "Tern.icns"))
        try describe()
        do { try await describeActions(products, extras) } catch {
            print("Shortcuts actions were not added, which needs all of Xcode: \(error.localizedDescription)")
        }
        try await sign(app)
        // Bump the bundle root mtime so Finder, Spotlight, and Dock invalidate cached bundle metadata and icons.
        try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: app.path)
        return app
    }

    /// Writes Info.plist with this build's identity and version.
    private func describe() throws {
        let source = try Data(contentsOf: Self.resources.appending(path: "Info.plist"))
        guard var info = try PropertyListSerialization.propertyList(from: source, format: nil) as? [String: Any] else {
            throw Failure("Info.plist cannot be read.")
        }
        info["CFBundleIdentifier"] = configuration.id
        if let version = configuration.version {
            info["CFBundleShortVersionString"] = version
            info["CFBundleVersion"] = version
        }
        if !configuration.repository.isEmpty, !configuration.publicKey.isEmpty {
            info["TernUpdateFeed"] = configuration.feed ?? "https://github.com/\(configuration.repository)/releases/latest/download/update.json"
            info["TernUpdateKey"] = configuration.publicKey
        }
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
    }

    /// Describes Tern's actions to Siri, Spotlight and the Shortcuts app, from what the compiler noted down about them.
    private func describeActions(_ products: URL, _ extras: URL) async throws {
        let arch = configuration.architectures[0], scratch = try Scratch("actions")
        let tool = URL(filePath: try await Shell.text(["xcrun", "--find", "appintentsmetadataprocessor"]))
        async let sdk = Shell.text(["xcrun", "--show-sdk-path"])
        async let xcode = Shell.text(["xcodebuild", "-version"])

        // Beside the products lies a folder with everything that was made on the way to them.
        let made = products.deletingLastPathComponent().deletingLastPathComponent().appending(path: "Intermediates.noindex/Tern.build")
        let notes = made.files.filter {
            $0.pathExtension == "swiftconstvalues" && $0.path.contains("/Tern-p.build/") && $0.path.contains("/\(products.lastPathComponent)/")
                && $0.path.contains("/\(arch)/")
        }
        guard !notes.isEmpty else { throw Failure("the compiler left no notes in \(made.path)") }
        let sources = URL(filePath: "Sources/Tern").files.filter { $0.pathExtension == "swift" }
        for (name, list) in [("sources", sources), ("notes", notes)] {
            try list.map { "\($0.path)\n" }.joined().write(to: scratch(name), atomically: false, encoding: .utf8)
        }

        try await Shell.text([
            tool.path, "--output", extras.path, "--module-name", "Tern", "--platform-family", "macOS", "--deployment-target", Self.oldest, "--target-triple",
            "\(arch)-apple-macosx\(Self.oldest)",
            "--toolchain-dir", tool.appending(path: "../../..").standardized.path, "--sdk-root", sdk, "--xcode-version",
            xcode.split(separator: " ").last.map(String.init) ?? "",
            "--source-file-list", scratch("sources").path, "--swift-const-vals-list", scratch("notes").path, "--force", "--no-app-shortcuts-localization",
        ])
    }

    func sign(_ app: URL) async throws {
        var command = ["codesign", "--force", "--sign", configuration.signer ?? "-"]
        if configuration.signer != nil || configuration.isHardened {
            command += ["--options", "runtime", "--entitlements", Self.resources.appending(path: "Tern.entitlements").path]
        }
        if configuration.signer != nil { command.append("--timestamp") }
        // It reports replacing a signature as if that were trouble.
        try await Shell.text(command + [app.path])
    }
}

extension URL {
    /// Every file in a folder, however deep, in a steady order.
    var files: [URL] {
        let all = FileManager.default.enumerator(at: self, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return all.filter { !$0.hasDirectoryPath }.sorted { $0.path < $1.path }
    }
}
