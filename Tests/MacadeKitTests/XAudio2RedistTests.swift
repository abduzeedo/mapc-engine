import Foundation
import Testing
@testable import MacadeKit

@Suite struct XAudio2RedistTests {
    let fm = FileManager.default

    func dll(_ body: String, builtin: Bool = false) -> Data {
        Data("MZ".utf8) + Data(count: 0x3E) + (builtin ? Data("Wine builtin DLL".utf8) : Data(count: 16)) + Data(body.utf8)
    }

    /// An engine with Wine's xaudio2_9 and a Witcher 3 install with Microsoft's redistributable beside the exe.
    func fixture(engineBody: String = "wine xaudio2_9") throws -> (home: URL, engine: Engine, game: Game, folder: URL) {
        let home = fm.temporaryDirectory.appendingPathComponent("macade-xaudio-\(UUID().uuidString)")
        let engineDir = home.appendingPathComponent("Engines/2.0.2")
        try fm.createDirectory(at: engineDir.appendingPathComponent("wine/bin"), withIntermediateDirectories: true)
        try #"{"version":"2.0.2","wineVersion":"11.0","backends":["d3dmetal"],"minMacOS":"15.0"}"#
            .write(to: engineDir.appendingPathComponent("ENGINE.json"), atomically: true, encoding: .utf8)
        let lib = engineDir.appendingPathComponent("wine/lib/wine/x86_64-windows")
        try fm.createDirectory(at: lib, withIntermediateDirectories: true)
        try dll(engineBody, builtin: true).write(to: lib.appendingPathComponent("xaudio2_9.dll"))
        let install = home.appendingPathComponent("The Witcher 3")
        let folder = install.appendingPathComponent("bin/x64_dx12")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("exe".utf8).write(to: folder.appendingPathComponent("witcher3.exe"))
        try dll("microsoft redist").write(to: folder.appendingPathComponent("xaudio2_9redist.dll"))
        let game = Game(store: .steam, storeID: "292030", title: "The Witcher 3", isInstalled: true, installPath: install)
        return (home, try #require(Engine(directory: engineDir)), game, folder)
    }

    func read(_ folder: URL, _ name: String) -> Data? { fm.contents(atPath: folder.appendingPathComponent(name).path) }

    @Test func replacesTheRedistAndKeepsTheGamesFile() throws {
        let (home, engine, game, folder) = try fixture()
        defer { try? fm.removeItem(at: home) }
        #expect(XAudio2Redist.apply(to: game, engine: engine) == [folder])
        #expect(read(folder, "xaudio2_9redist.dll") == dll("wine xaudio2_9", builtin: true))
        #expect(read(folder, "xaudio2_9redist.dll.mapc-orig") == dll("microsoft redist"))
        #expect(XAudio2Redist.apply(to: game, engine: engine).isEmpty)   // already done
    }

    @Test func updatePuttingMicrosoftsFileBackIsHandledAgain() throws {
        let (home, engine, game, folder) = try fixture()
        defer { try? fm.removeItem(at: home) }
        XAudio2Redist.apply(to: game, engine: engine)
        try dll("microsoft redist v2").write(to: folder.appendingPathComponent("xaudio2_9redist.dll"))
        #expect(XAudio2Redist.apply(to: game, engine: engine) == [folder])
        #expect(read(folder, "xaudio2_9redist.dll.mapc-orig") == dll("microsoft redist v2"))
    }

    @Test func anotherEngineVersionKeepsTheBackup() throws {
        let (home, engine, game, folder) = try fixture()
        defer { try? fm.removeItem(at: home) }
        try dll("older wine xaudio2_9", builtin: true).write(to: folder.appendingPathComponent("xaudio2_9redist.dll"))
        try dll("microsoft redist").write(to: folder.appendingPathComponent("xaudio2_9redist.dll.mapc-orig"))
        #expect(XAudio2Redist.apply(to: game, engine: engine) == [folder])
        #expect(read(folder, "xaudio2_9redist.dll") == dll("wine xaudio2_9", builtin: true))
        #expect(read(folder, "xaudio2_9redist.dll.mapc-orig") == dll("microsoft redist"))
    }

    @Test func otherGamesAreLeftAlone() throws {
        let (home, engine, _, folder) = try fixture()
        defer { try? fm.removeItem(at: home) }
        try fm.removeItem(at: folder.appendingPathComponent("witcher3.exe"))
        try Data("exe".utf8).write(to: folder.appendingPathComponent("othergame.exe"))
        let other = Game(store: .steam, storeID: "1", title: "Other", isInstalled: true,
                         installPath: folder.deletingLastPathComponent().deletingLastPathComponent())
        #expect(XAudio2Redist.apply(to: other, engine: engine).isEmpty)
        #expect(read(folder, "xaudio2_9redist.dll") == dll("microsoft redist"))
    }

    @Test func restorePutsTheGamesFileBack() throws {
        let (home, engine, game, folder) = try fixture()
        defer { try? fm.removeItem(at: home) }
        XAudio2Redist.apply(to: game, engine: engine)
        #expect(XAudio2Redist.restore(game) == [folder])
        #expect(read(folder, "xaudio2_9redist.dll") == dll("microsoft redist"))
        #expect(read(folder, "xaudio2_9redist.dll.mapc-orig") == nil)
    }
}
