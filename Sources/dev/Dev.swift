import Foundation
import TernCore
import TernTestKit

/// Tern's own tool: builds, tests and releases the app. Everything a shell script would do is here.
@main struct Dev {
    static let help = """
        swift run dev <command>

          build                     builds build/Tern.app
          install [options]         builds, signs and installs Tern.app into /Applications
                                      options: --open, --adhoc, --to <folder>
          uninstall [--to <folder>] removes installed Tern.app
          dmg [version] [--adhoc]   builds a drag-and-drop disk image in dist/
          icon                      regenerates docs/images/icon.png from Sources/Tern/Resources/AppIcon.png
          doctor                    checks toolchain, signing, iCloud Drive and Safari access
          check                     compiles everything and checks how the code is laid out
          format                    lays the code out
          test [suite …]            runs all checks, or only the named suites
          measure                   shows what browsing costs, with heavy pages
          usage <process id> [s]    shows what a running Tern costs over some seconds
          release <version>         makes a signed release in dist/, with checksums and cask
          rehearse                  plays an update from start to finish on this Mac
          notes <version>           prints what CHANGELOG.md says about a version
          new-key <file>            makes the key that signs updates, and prints its public half
          certificate add|remove    sets up signing on a build machine; see docs/releasing.md

        Settings come from release.conf and from TERN_… variables, which docs/releasing.md explains.
        """

    static func main() async {
        // Commands may be called from any folder, but all paths are meant from here.
        FileManager.default.changeCurrentDirectoryPath(URL(filePath: #filePath).appending(path: "../../..").standardized.path)
        do { try await run(Array(CommandLine.arguments.dropFirst())) } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func run(_ arguments: [String]) async throws {
        let rest = Array(arguments.dropFirst())
        switch (arguments.first ?? "help", rest.count) {
        case ("build", 0): print("Built", try await AppBundle(Configuration()).build().relativePath)
        case ("install", _):
            var open = false, adHoc = false, destination: URL?
            var index = 0
            while index < rest.count {
                switch rest[index] {
                case "--open": open = true
                case "--adhoc": adHoc = true
                case "--to":
                    index += 1
                    guard index < rest.count else { throw Failure("Missing folder after --to.") }
                    destination = URL(filePath: rest[index])
                default: throw Failure("Unknown install option: \(rest[index])\n\n\(help)")
                }
                index += 1
            }
            try await Installer.install(open: open, adHoc: adHoc, destination: destination)
        case ("uninstall", _):
            let destination = rest.count == 2 && rest[0] == "--to" ? URL(filePath: rest[1]) : nil
            guard rest.isEmpty || destination != nil else { throw Failure("Unknown uninstall option.\n\n\(help)") }
            try await Installer.uninstall(destination: destination)
        case ("dmg", _):
            let adHoc = rest.contains("--adhoc")
            let version = rest.first { !$0.hasPrefix("--") }
            try await Installer.dmg(version: version, adHoc: adHoc)
        case ("icon", 0):
            let preview = URL(filePath: "docs/images/icon.png")
            try AppIcon.writePreview(to: preview)
            print("Updated \(preview.relativePath)")
        case ("doctor", 0): try await Installer.doctor()
        case ("check", 0): try await Code.check()
        case ("format", 0): try await Code.format()
        case ("test", _): try await SelfTests().run(rest.isEmpty ? SelfTests.all : rest)
        case ("measure", 0): try await SelfTests().run(SelfTests.measuring)
        case ("usage", 1...2):
            guard let process = pid_t(rest[0]), let seconds = Double(rest.count > 1 ? rest[1] : "5") else { throw Failure(help) }
            try await Usage.show(of: process, over: seconds)
        case ("release", 1): try await Publication(Configuration()).make(rest[0], notes: Publication.notes(for: rest[0]))
        case ("rehearse", 0): try await Rehearsal.play()
        case ("notes", 1): print(try Publication.notes(for: rest[0]))
        case ("new-key", 1): print(try UpdateKey.make(at: URL(filePath: rest[0])))
        case ("certificate", 1) where rest[0] == "add": try await Certificate.add()
        case ("certificate", 1) where rest[0] == "remove": await Certificate.remove()
        case ("help", _): print(help)
        // For the tests: a small MCP server, and Tern's own commands without the browser around them.
        case ("server", 1): if let era = StandInServer.Era(rawValue: rest[0]) { await StandInServer(era).serve() }
        default:
            CommandLineTool()?.start()
            throw Failure("Unknown command.\n\n\(help)")
        }
    }
}
