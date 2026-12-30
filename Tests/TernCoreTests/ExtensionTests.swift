import Foundation
import TernCore
import TernTestKit
import Testing

struct ExtensionTests {
    private static let samples = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Fixtures/Extensions")
    private func zip(_ folder: URL, _ to: URL, _ more: String...) async throws -> Data {
        _ = try await Child.run(URL(filePath: "/usr/bin/ditto"), ["-c", "-k", "--norsrc"] + more + [folder.path, to.path])
        return try Data(contentsOf: to)
    }

    // MARK: Signatures

    @Test func aSignedPackageOpensAndKnowsItsMaker() throws {
        let zip = Data("the archive".utf8), maker = try ExtensionMaker(), package = try CRX(maker.sign(zip))
        #expect(package.archive == zip && package.id == maker.id && CRX.isID(package.id))
        let old = ExtensionMaker.signOldStyle(zip), oldPackage = try CRX(old.package)
        #expect(oldPackage.archive == zip && oldPackage.id == old.id)
    }

    @Test func aPackageThatWasTouchedDoesNot() throws {
        let good = try ExtensionMaker().sign(Data("the archive".utf8))
        // Any single byte, whether it is in the header or in the archive.
        for at in stride(from: 0, to: good.count, by: 3) {
            var bad = good
            bad[at] ^= 0x10
            #expect(throws: (any Error).self, "byte \(at)") { _ = try CRX(bad) }
        }
        for length in stride(from: 0, to: good.count, by: 7) { #expect(throws: (any Error).self) { _ = try CRX(good.prefix(length)) } }
        #expect(throws: (any Error).self) { _ = try CRX(Data("Cr24".utf8) + Data(repeating: 0xFF, count: 40)) }
    }

    /// Chrome's own example: an ID is made from the key in the manifest.
    @Test func anIDComesFromTheKey() {
        let key = Data(base64Encoded: "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE")!
        #expect(CRX.id(for: key).count == 32)
        #expect(CRX.isID("cjpalhdlnbpafiamejdnhcphjbkeiagm") && !CRX.isID("cjpalhdlnbpafiamejdnhcphjbkeiagz") && !CRX.isID("abc"))
    }

    // MARK: Unpacking

    @Test func anySortOfPackageUnpacks() async throws {
        let t = try TemporaryFolder(), sample = Self.samples.appending(path: "everything")
        let plain = try await zip(sample, t.file("a.zip"))
        try ExtensionMaker().sign(plain).write(to: t.file("a.crx"))
        _ = try await zip(sample, t.file("wrapped.xpi"), "--keepParent")
        for (n, (file, id)) in [(t.file("a.zip"), nil), (t.file("a.crx"), try ExtensionMaker().id), (t.file("wrapped.xpi"), nil), (sample, nil)].enumerated() {
            let to = t.file("out\(n)")
            #expect(try await ExtensionPackage.unpack(file, into: to) == id)
            #expect(try ExtensionManifest(in: to).name == "Tern test extension", "\(file.lastPathComponent)")
        }
        try Data("no zip".utf8).write(to: t.file("bad.zip"))
        await #expect(throws: (any Error).self) { try await ExtensionPackage.unpack(t.file("bad.zip"), into: t.file("bad")) }
    }

    @Test func linksOutOfThePackageGo() async throws {
        let t = try TemporaryFolder(), from = t.file("from")
        try FileManager.default.copyItem(at: Self.samples.appending(path: "module"), to: from)
        try FileManager.default.createSymbolicLink(atPath: from.appending(path: "secrets").path, withDestinationPath: "/etc")
        _ = try await zip(from, t.file("a.zip"))
        for (n, file) in [from, t.file("a.zip")].enumerated() {
            _ = try await ExtensionPackage.unpack(file, into: t.file("out\(n)"))
            #expect(!FileManager.default.fileExists(atPath: t.file("out\(n)/secrets/hosts").path))
        }
    }

    // MARK: Making them at home

    @Test func theBridgeComesFirstEverywhere() async throws {
        let t = try TemporaryFolder(), to = t.file("a")
        _ = try await ExtensionPackage.unpack(Self.samples.appending(path: "everything"), into: to)
        try ExtensionPackage.adapt(to, bridge: "(()=>{})")
        func text(_ name: String) throws -> String { try String(contentsOf: to.appending(path: name), encoding: .utf8) }
        #expect(try text("sw.js").hasPrefix("\"use strict\";importScripts(\"/tern/bridge.js\");\n'use strict';"))
        #expect(try text("popup.html").contains("<head><script src=\"/tern/bridge.js\"></script><title>"))
        #expect(try text("options.html").hasPrefix("<!doctype html><script src=\"/tern/bridge.js\"></script>"))
        #expect(try text("bench.html").hasPrefix("<script src=\"/tern/bridge.js\"></script><title>"))
        let raw = try JSON(parsing: Data(contentsOf: to.appending(path: "manifest.json")))
        #expect(raw.commands[ExtensionPackage.wake].isNull == false && raw.commands.hello.isNull == false)
        #expect(raw.content_scripts.array?.last?.world == "MAIN")
        // To everyone who asks, the manifest is still the one its maker wrote.
        let manifest = try ExtensionManifest(in: to)
        #expect(manifest.json.commands[ExtensionPackage.wake].isNull && manifest.keyword == "zz" && manifest.panel == "panel.html")
        // A newer version of Tern brings a newer bridge and leaves the rest alone.
        let worker = try text("sw.js")
        try ExtensionPackage.refresh(to, bridge: "(()=>1)")
        #expect(try text("tern/bridge.js").hasPrefix("(()=>1)({") && text("sw.js") == worker)
    }

    @Test func modulesAndOldBackgroundsGetItToo() async throws {
        let t = try TemporaryFolder()
        for name in ["module", "firefox"] {
            _ = try await ExtensionPackage.unpack(Self.samples.appending(path: name), into: t.file(name))
            try ExtensionPackage.adapt(t.file(name), bridge: "x")
        }
        #expect(try String(contentsOf: t.file("module/bg/worker.js"), encoding: .utf8).hasPrefix("import \"/tern/bridge.js\";\nimport"))
        let raw = try JSON(parsing: Data(contentsOf: t.file("firefox/manifest.json")))
        #expect(raw.background.scripts == ["tern/bridge.js", "back.js"])
        #expect(try ExtensionManifest(in: t.file("firefox")).firefoxID == "test@tern.example")
    }

    @Test func aWorkerOutsideThePackageIsLeftAlone() throws {
        let t = try TemporaryFolder(), outside = t.file("outside.js"), inside = t.file("in")
        try Data("1".utf8).write(to: outside)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        try Data(#"{"name":"x","version":"1","manifest_version":3,"background":{"service_worker":"../outside.js"}}"#.utf8).write(
            to: inside.appending(path: "manifest.json"))
        try ExtensionPackage.adapt(inside, bridge: "x")
        #expect(try String(contentsOf: outside, encoding: .utf8) == "1")
    }

    // MARK: Manifests

    @Test func powersReadLikeWords() {
        let wide = ExtensionManifest(["permissions": ["tabs", "history", "storage"], "host_permissions": ["<all_urls>"]])
        #expect(wide.powers == ["Read and change everything on every site you visit", "Read and change your history"])
        let narrow = ExtensionManifest(["permissions": ["cookies", "https://*.github.com/*"], "content_scripts": [["matches": ["https://gitlab.com/*"]]]])
        #expect(narrow.powers.first == "Read and change everything on github.com and gitlab.com" && narrow.permissions == ["cookies"])
        #expect(ExtensionManifest(["permissions": ["storage", "alarms"]]).powers.isEmpty)
    }

    @Test func whatCannotWorkIsSaid() {
        #expect(ExtensionManifest(["permissions": ["webRequest", "webRequestBlocking", "debugger"]]).limits.count == 2)
        #expect(ExtensionManifest(["permissions": ["webRequest", "declarativeNetRequest", "storage"]]).limits.isEmpty)
    }

    @Test func onlyNewPowersNeedANewYes() {
        let new = ExtensionManifest(["permissions": ["storage", "history"], "host_permissions": ["https://a.example/*"]])
        #expect(!new.wantsMore(than: (["history"], ["https://a.example/*"])))
        #expect(!new.wantsMore(than: (["history"], ["<all_urls>"])))
        #expect(new.wantsMore(than: ([], ["<all_urls>"])))
        #expect(new.wantsMore(than: (["history"], ["https://b.example/*"])))
    }

    @Test(arguments: [("1.10", "1.9", true), ("1.0", "1.0.0", false), ("2", "10", false), ("1.0.0.1", "1.0", true), ("1.2", "1.2", false)])
    func versionsCompareByNumber(_ a: String, _ b: String, _ isNewer: Bool) { #expect(ExtensionShop.isNewer(a, than: b) == isNewer) }

    // MARK: Shops

    @Test func pagesOfShopsAreKnown() {
        func listing(_ address: String) -> ExtensionShop.Listing? { .init(page: URL(string: address)!) }
        let id = "ddkjiahejlhfcafbddmgiahcphecmpfh"
        #expect(listing("https://chromewebstore.google.com/detail/ublock-origin-lite/\(id)?hl=en") == .init(.chrome, id))
        #expect(listing("https://chromewebstore.google.com/detail/\(id)/reviews") == .init(.chrome, id))
        #expect(listing("https://chrome.google.com/webstore/detail/x/\(id)") == .init(.chrome, id))
        #expect(listing("https://microsoftedge.microsoft.com/addons/detail/x/\(id)") == .init(.edge, id))
        #expect(listing("https://addons.mozilla.org/en-US/firefox/addon/ublock-origin/reviews/") == .init(.firefox, "ublock-origin"))
        #expect(listing("https://chromewebstore.google.com/category/extensions") == nil && listing("https://example.com/detail/x/\(id)") == nil)
    }

    @Test func answersOfShopsAreRead() {
        let xml = """
            <?xml version="1.0"?><gupdate xmlns="http://www.google.com/update2/response"><daystart elapsed_days="1"/>
            <app appid="aaaa" status="ok"><updatecheck codebase="https://x.example/a.crx" hash_sha256="AB" size="1" status="ok" version="1.2"/></app>
            <app appid="bbbb" status="ok"><updatecheck status="noupdate"/></app></gupdate>
            """
        #expect(
            ExtensionShop.chrome.offers(in: Data(xml.utf8)) == ["aaaa": .init(version: "1.2", package: URL(string: "https://x.example/a.crx")!, sha256: "ab")])
        let json = #"{"slug":"u","guid":"u@x","current_version":{"version":"3","file":{"url":"https://x.example/u.xpi","hash":"sha256:cd"}}}"#
        #expect(ExtensionShop.firefox.offers(in: Data(json.utf8)) == ["u": .init(version: "3", package: URL(string: "https://x.example/u.xpi")!, sha256: "cd")])
        #expect(ExtensionShop.firefox.offers(in: Data("oops".utf8)).isEmpty && ExtensionShop.chrome.offers(in: Data("oops".utf8)).isEmpty)
        let ask = ExtensionShop.question([.init(.chrome, "aaaa"), .init(.chrome, "bbbb")])?.absoluteString ?? ""
        #expect(ask.hasSuffix("&x=id%3Daaaa%26v%3D0%26uc&x=id%3Dbbbb%26v%3D0%26uc") && ask.hasPrefix("https://clients2.google.com/"))
    }

    // MARK: Apps on this Mac

    @Test func appsOnlyHearFromExtensionsTheyInvited() async throws {
        let t = try TemporaryFolder(), id = String(repeating: "a", count: 32)
        // `tee` says back what it hears.
        let about: JSON = ["name": "com.example.echo", "type": "stdio", "path": "/usr/bin/tee", "allowed_origins": [.string("chrome-extension://\(id)/")]]
        try about.encoded.write(to: t.file("com.example.echo.json"))
        func host(_ name: String, _ id: String) throws -> NativeHost { try NativeHost(name, for: id, firefoxID: nil, in: [t.url]) }
        let message: JSON = ["tide": "high", "long": .string(String(repeating: "å", count: 90_000))]
        #expect(try await host("com.example.echo", id).ask(message) == message)
        #expect(throws: NativeHost.Refusal.forbidden) { _ = try host("com.example.echo", String(repeating: "b", count: 32)) }
        #expect(throws: NativeHost.Refusal.missing) { _ = try host("com.example.other", id) }
        #expect(throws: NativeHost.Refusal.missing) { _ = try host("../com.example.echo", id) }

        let talk = try host("com.example.echo", id).start()
        for n in 1...3 { await talk.say(.int(n)) }
        var heard: [JSON] = []
        for await answer in talk.answers {
            heard.append(answer)
            if heard.count == 3 { break }
        }
        #expect(heard == [1, 2, 3])
        talk.end()
    }

    // MARK: Tabs in order

    @Test func pagesComeInTheOrderOfTheSidebar() {
        var s = Sample(tabs: 4)
        let folder = s.state.newFolder("F", in: s.space)!
        s.state.move(s.tabs[0], to: .folder(folder), at: 0)
        s.state.move(s.tabs[1], to: .favorites(profile: s.state.spaces[0].profile), at: 0)
        _ = s.state.split(s.tabs[2], with: s.tabs[3])
        _ = s.state.newNote(in: s.space)
        #expect(s.state.pagesInOrder == [s.tabs[1], s.tabs[0], s.tabs[2], s.tabs[3]])
    }
}
