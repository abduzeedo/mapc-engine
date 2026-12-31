import Foundation
import Testing
@testable import MacadeKit

/// A fake toolkit tree laid out like Apple's disk image (`redist/lib/...`).
private struct FakeToolkit {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("macade-gptk-\(UUID().uuidString)")
    var lib: URL { root.appendingPathComponent("redist/lib") }

    init(modules: [String] = ["d3d11", "d3d12", "dxgi", "nvapi64"]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: lib.appendingPathComponent("external/D3DMetal.framework"), withIntermediateDirectories: true)
        try fm.createDirectory(at: lib.appendingPathComponent("wine/x86_64-windows"), withIntermediateDirectories: true)
        try Data("not apple".utf8).write(to: lib.appendingPathComponent("external/libd3dshared.dylib"))
        for m in modules { try Data("MZ".utf8).write(to: lib.appendingPathComponent("wine/x86_64-windows/\(m).dll")) }
    }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

@Suite struct D3DMetalTests {
    @Test func findsTheEvaluationImageInsideApplesDownload() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macade-gptk3-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        #expect(D3DMetalStore.nestedImage(in: dir) == nil)
        // Game Porting Toolkit 3.0's disk, as Apple ships it.
        for name in ["Metal Shader Converter 3.0.pkg", "Another Tool.dmg", "Evaluation environment for Windows games 3.0.dmg"] {
            try Data().write(to: dir.appendingPathComponent(name))
        }
        #expect(D3DMetalStore.nestedImage(in: dir)?.lastPathComponent == "Evaluation environment for Windows games 3.0.dmg")
    }

    @Test func locatesLibFolderAtAnyReasonableDepth() throws {
        let kit = try FakeToolkit()
        defer { kit.cleanup() }
        #expect(D3DMetalStore.locate(in: kit.root)?.standardizedFileURL == kit.lib.standardizedFileURL)
        #expect(D3DMetalStore.locate(in: kit.lib)?.standardizedFileURL == kit.lib.standardizedFileURL)
        #expect(D3DMetalStore.locate(in: kit.root.appendingPathComponent("redist"))?.standardizedFileURL == kit.lib.standardizedFileURL)
    }

    @Test func rejectsFoldersWithoutD3DMetal() throws {
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("macade-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        #expect(D3DMetalStore.locate(in: empty) == nil)
    }

    @Test func appleSignatureCheck() throws {
        #expect(D3DMetalStore.isSignedByApple(URL(fileURLWithPath: "/usr/bin/true")))
        let kit = try FakeToolkit()
        defer { kit.cleanup() }
        #expect(!D3DMetalStore.isSignedByApple(kit.lib.appendingPathComponent("external/libd3dshared.dylib")))
    }

    @Test func refusesUnsignedD3DMetalAndLeavesNothingBehind() async throws {
        let kit = try FakeToolkit()
        defer { kit.cleanup() }
        let home = kit.root.appendingPathComponent("home")
        let store = D3DMetalStore(paths: Paths(home: home))
        await #expect(throws: D3DMetalError.notSignedByApple("D3DMetal.framework")) { try await store.stage(from: kit.root) }
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        #expect(leftovers.isEmpty)
        #expect(store.installed == nil)
    }

    @Test func requiresTheCoreModules() async throws {
        let kit = try FakeToolkit(modules: ["d3d11", "dxgi"])
        defer { kit.cleanup() }
        let store = D3DMetalStore(paths: Paths(home: kit.root.appendingPathComponent("home")))
        await #expect(throws: D3DMetalError.missingModule("d3d12.dll")) { try await store.stage(from: kit.root) }
    }

    @Test func onlyCrossOverEnginesUseIt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macade-e-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, backends) in [("dx12", #"["d3dMetal"]"#), ("dxvk", #"["dxvk"]"#)] {
            let e = dir.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: e, withIntermediateDirectories: true)
            try #"{"version":"\#(name)","wineVersion":"x","backends":\#(backends),"minMacOS":"15.0"}"#
                .write(to: e.appendingPathComponent("ENGINE.json"), atomically: true, encoding: .utf8)
        }
        #expect(D3DMetalStore.canUse(try #require(Engine(directory: dir.appendingPathComponent("dx12")))))
        #expect(!D3DMetalStore.canUse(try #require(Engine(directory: dir.appendingPathComponent("dxvk")))))
    }

    @Test func installsTheDLSSStandInAsNvngx() {
        let gptk: Set = ["d3d11", "d3d12", "dxgi", "nvapi64", "nvngx-on-metalfx"]
        let names = D3DMetalStore.installNames(has: gptk.contains)
        #expect(names.contains { $0 == (source: "nvngx-on-metalfx", target: "nvngx-on-metalfx") })
        #expect(names.contains { $0 == (source: "nvngx-on-metalfx", target: "nvngx") })
        #expect(names.filter { $0.target == "nvngx" }.count == 1)
    }

    @Test func keepsAToolkitsOwnNvngx() {
        let names = D3DMetalStore.installNames(has: ["d3d12", "nvngx", "nvngx-on-metalfx"].contains)
        #expect(names.filter { $0.target == "nvngx" }.map(\.source) == ["nvngx"])
        #expect(D3DMetalStore.installNames(has: ["d3d12"].contains).allSatisfy { !$0.target.hasPrefix("nvngx") })
    }

    @Test func linkPutsNvngxBesideTheShimAndRelinksOlderEngines() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("macade-link-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: home) }
        let paths = Paths(home: home)
        // An imported D3DMetal, as `commit` leaves it.
        let windowsDLLs = paths.d3dMetal.appendingPathComponent("x86_64-windows")
        try fm.createDirectory(at: windowsDLLs, withIntermediateDirectories: true)
        try fm.createDirectory(at: paths.d3dMetal.appendingPathComponent("external"), withIntermediateDirectories: true)
        try Data("bridge".utf8).write(to: paths.d3dMetal.appendingPathComponent("external/libd3dshared.dylib"))
        try #"{"version":"4.0b4","importedAt":"2026-12-30T00:00:00Z"}"#
            .write(to: paths.d3dMetal.appendingPathComponent("D3DMETAL.json"), atomically: true, encoding: .utf8)
        for m in ["d3d11", "d3d12", "dxgi", "nvngx-on-metalfx"] { try Data("MZ \(m)".utf8).write(to: windowsDLLs.appendingPathComponent("\(m).dll")) }
        // A CrossOver-based engine.
        let dir = paths.engines.appendingPathComponent("2.0.3")
        let wineLib = dir.appendingPathComponent("wine/lib")
        for sub in ["wine/x86_64-windows", "wine/x86_64-unix", "external"] {
            try fm.createDirectory(at: wineLib.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        try #"{"version":"2.0.3","wineVersion":"x","backends":["d3dMetal"],"minMacOS":"14.0"}"#
            .write(to: dir.appendingPathComponent("ENGINE.json"), atomically: true, encoding: .utf8)
        let engine = try #require(Engine(directory: dir))
        let store = D3DMetalStore(paths: paths)
        let nvngx = wineLib.appendingPathComponent("wine/x86_64-windows/nvngx.dll")
        let so = wineLib.appendingPathComponent("wine/x86_64-unix/nvngx.so")
        func expectLinked() throws {
            #expect(fm.contents(atPath: nvngx.path) == Data("MZ nvngx-on-metalfx".utf8))
            #expect(try fm.destinationOfSymbolicLink(atPath: so.path) == "../../external/libd3dshared.dylib")
        }

        try store.link(into: engine)
        try expectLinked()

        // An engine linked before this fix: same D3DMetal version, marker without a revision, no nvngx.
        try fm.removeItem(at: nvngx)
        try fm.removeItem(at: so)
        try "4.0b4".write(to: wineLib.appendingPathComponent("external/\(D3DMetalStore.marker)"), atomically: true, encoding: .utf8)
        try store.link(into: engine)
        try expectLinked()
    }

    @Test func replacesOnlyWinesPlaceholderNvngxInTheBottle() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("macade-ngx-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: home) }
        let paths = Paths(home: home)
        let dir = paths.engines.appendingPathComponent("2.0.3")
        let builtins = dir.appendingPathComponent("wine/lib/wine/x86_64-windows")
        try fm.createDirectory(at: builtins, withIntermediateDirectories: true)
        try #"{"version":"2.0.3","wineVersion":"x","backends":["d3dMetal"],"minMacOS":"14.0"}"#
            .write(to: dir.appendingPathComponent("ENGINE.json"), atomically: true, encoding: .utf8)
        let engine = try #require(Engine(directory: dir))
        let bottle = Bottle(kind: .steam, paths: paths)
        let system32 = bottle.driveC.appendingPathComponent("windows/system32")
        try fm.createDirectory(at: system32, withIntermediateDirectories: true)
        let target = system32.appendingPathComponent("nvngx.dll")
        func pe(_ stub: String) -> Data { Data("MZ".utf8) + Data(count: 0x3e) + Data(stub.utf8) + Data(count: 32) }
        let placeholder = pe("Wine placeholder DLL"), standIn = pe("Wine builtin DLL") + Data("signed by Apple".utf8)

        try placeholder.write(to: target)
        D3DMetalStore.placeDLSSStandIn(engine: engine, bottle: bottle)
        #expect(fm.contents(atPath: target.path) == placeholder)   // engine without nvngx: nothing to put there

        try standIn.write(to: builtins.appendingPathComponent("nvngx.dll"))
        D3DMetalStore.placeDLSSStandIn(engine: engine, bottle: bottle)
        #expect(fm.contents(atPath: target.path) == standIn)

        let someoneElses = pe("Some other DLL")
        try someoneElses.write(to: target)
        D3DMetalStore.placeDLSSStandIn(engine: engine, bottle: bottle)
        #expect(fm.contents(atPath: target.path) == someoneElses)

        try fm.removeItem(at: target)
        D3DMetalStore.placeDLSSStandIn(engine: engine, bottle: bottle)
        #expect(fm.contents(atPath: target.path) == standIn)
    }

    /// Opt-in: imports real D3DMetal from a Game Porting Toolkit disk image or folder and links it into a copy
    /// of an installed engine. `MACADE_GPTK=/path/to/toolkit.dmg MACADE_GPTK_ENGINE=/path/to/engine swift test`
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MACADE_GPTK"] != nil))
    func importsRealToolkit() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("macade-gptk-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = Paths(home: home)
        let store = D3DMetalStore(paths: paths)
        let staged = try await store.stage(from: URL(fileURLWithPath: try #require(env["MACADE_GPTK"])))
        #expect(staged.info.version != "unknown")

        var engines: [Engine] = []
        if let source = env["MACADE_GPTK_ENGINE"] {
            let copy = paths.engines.appendingPathComponent("test")
            try FileManager.default.createDirectory(at: paths.engines, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: copy)
            try? FileManager.default.removeItem(at: copy.appendingPathComponent("wine/lib/external"))
            engines = [try #require(Engine(directory: copy))]
            #expect(!engines[0].supports(.d3dMetal))
        }
        try store.commit(staged, engines: engines)
        #expect(store.installed?.version == staged.info.version)
        for engine in engines {
            #expect(engine.supports(.d3dMetal))
            #expect(D3DMetalStore.isSignedByApple(engine.wineRoot.appendingPathComponent("lib/external/D3DMetal.framework")))
            let so = engine.wineRoot.appendingPathComponent("lib/wine/x86_64-unix/d3d12.so").path
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: so) == "../../external/libd3dshared.dylib")
        }
    }
}
