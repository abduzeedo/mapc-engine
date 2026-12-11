import Foundation
import Testing
@testable import MacadeKit

@Suite struct SteamRelocationTests {
    let fm = FileManager.default
    let root: URL
    let paths: Paths
    var bottle: Bottle { Bottle(kind: .steam, paths: paths) }
    var steamapps: URL { bottle.steamDirectory.appendingPathComponent("steamapps") }
    var yourGames: URL { Paths.yourGames(in: root.appendingPathComponent("Games")) }

    init() throws {
        root = fm.temporaryDirectory.appendingPathComponent("steamreloc-\(UUID().uuidString)", isDirectory: true)
        paths = Paths(home: root.appendingPathComponent("home"))
        try fm.createDirectory(at: bottle.steamDirectory.appendingPathComponent("steamapps/common"), withIntermediateDirectories: true)
        try fm.createDirectory(at: bottle.url.appendingPathComponent("dosdevices"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: bottle.url.appendingPathComponent("dosdevices/z:").path, withDestinationPath: "/")
        try fm.createSymbolicLink(atPath: bottle.url.appendingPathComponent("dosdevices/c:").path, withDestinationPath: "../drive_c")
    }

    func cleanup() { try? fm.removeItem(at: root) }

    static let libraryfolders = """
    "libraryfolders"
    {
    \t"0"
    \t{
    \t\t"path"\t\t"C:\\\\Program Files (x86)\\\\Steam"
    \t\t"label"\t\t""
    \t\t"contentid"\t\t"111"
    \t\t"apps"
    \t\t{
    \t\t\t"10"\t\t"500"
    \t\t\t"20"\t\t"900"
    \t\t}
    \t}
    }

    """

    /// An installed game in the bottle's own library, with Steam's record of it and a registry entry that names its folder.
    @discardableResult
    func makeGame(_ id: String, _ folder: String, flags: String = "4") throws -> Game {
        let dir = steamapps.appendingPathComponent("common/\(folder)")
        try fm.createDirectory(at: dir.appendingPathComponent("data"), withIntermediateDirectories: true)
        try "exe".write(to: dir.appendingPathComponent("game.exe"), atomically: true, encoding: .utf8)
        try "pak".write(to: dir.appendingPathComponent("data/a.pak"), atomically: true, encoding: .utf8)
        try "\"AppState\"\n{\n\t\"appid\"\t\t\"\(id)\"\n\t\"name\"\t\t\"\(folder)\"\n\t\"StateFlags\"\t\t\"\(flags)\"\n\t\"installdir\"\t\t\"\(folder)\"\n\t\"SizeOnDisk\"\t\t\"900\"\n}\n"
            .write(to: steamapps.appendingPathComponent("appmanifest_\(id).acf"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: steamapps.appendingPathComponent("shadercache/\(id)"), withIntermediateDirectories: true)
        try "cache".write(to: steamapps.appendingPathComponent("shadercache/\(id)/c.bin"), atomically: true, encoding: .utf8)
        try Self.libraryfolders.write(to: steamapps.appendingPathComponent("libraryfolders.vdf"), atomically: true, encoding: .utf8)
        return Game(store: .steam, storeID: id, title: folder, isInstalled: true, installPath: dir)
    }

    func writeRegistry(_ name: String, _ text: String) throws {
        try text.write(to: bottle.url.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    // MARK: Pieces

    @Test func writerReproducesSteamsFormat() throws {
        let parsed = try VDFParser.parse(Self.libraryfolders)
        #expect(VDFWriter.serialize(parsed) == Self.libraryfolders)
    }

    @Test func libraryFoldersMovesTheAppToANewLibrary() throws {
        let out = try SteamRelocation.libraryFolders(Self.libraryfolders, moving: "20", size: "1",
                                                      toLibrary: "Z:\\Users\\me\\Games\\YourGames\\Steam", contentID: "999")
        let root = try VDFParser.parse(out)
        #expect(root.value(at: "libraryfolders", "0", "apps", "10")?.string == "500")
        #expect(root.value(at: "libraryfolders", "0", "apps", "20") == nil)
        #expect(root.value(at: "libraryfolders", "1", "path")?.string == "Z:\\Users\\me\\Games\\YourGames\\Steam")
        #expect(root.value(at: "libraryfolders", "1", "contentid")?.string == "999")
        #expect(root.value(at: "libraryfolders", "1", "apps", "20")?.string == "900")      // Steam's own number is kept
        // A second game goes in the same library, not a third.
        let again = try SteamRelocation.libraryFolders(out, moving: "10", size: nil, toLibrary: "z:\\users\\me\\games\\yourgames\\steam", contentID: "x")
        let two = try VDFParser.parse(again)
        #expect(two.value(at: "libraryfolders", "1", "apps", "10")?.string == "500")
        #expect(two.value(at: "libraryfolders", "2") == nil)
    }

    @Test func registryRewriteMatchesWholeFolderNamesOnly() {
        let from = ["C:\\Program Files (x86)\\Steam\\steamapps\\common\\Game"]
        let to = "Z:\\Users\\me\\YourGames\\Steam\\steamapps\\common\\Game"
        let text = """
        "A"="C:\\\\Program Files (x86)\\\\Steam\\\\steamapps\\\\common\\\\Game"
        "B"="c:\\\\program files (x86)\\\\steam\\\\steamapps\\\\common\\\\game\\\\Sub\\\\x.exe"
        "C"="C:\\\\Program Files (x86)\\\\Steam\\\\steamapps\\\\common\\\\Game 2"
        "D"="n;2;c:\\\\program files (x86)\\\\steam\\\\steamapps\\\\common\\\\game\\\\"
        """
        let out = SteamRelocation.rewriting(registry: text, from: from, to: to)
        let new = "Z:\\\\Users\\\\me\\\\YourGames\\\\Steam\\\\steamapps\\\\common\\\\Game"
        #expect(out.contains("\"A\"=\"\(new)\""))
        #expect(out.contains("\"B\"=\"\(new)\\\\Sub\\\\x.exe\""))
        #expect(out.contains("common\\\\Game 2\""))                      // another game, untouched
        #expect(out.contains("\"D\"=\"n;2;\(new)\\\\\""))
    }

    @Test func blockerOnlyAllowsFullyInstalledGames() throws {
        defer { cleanup() }
        let ready = try makeGame("1", "Ready"), updating = try makeGame("2", "Updating", flags: "1026")
        #expect(SteamRelocation.blocker(for: ready) == nil)
        #expect(SteamRelocation.blocker(for: updating) != nil)
        var notSteam = ready; notSteam.installPath = root.appendingPathComponent("Elsewhere/Ready")
        #expect(SteamRelocation.blocker(for: notSteam) != nil)
    }

    // MARK: Moving

    @Test func movesAGameAndPointsSteamAtIt() async throws {
        defer { cleanup() }
        let game = try makeGame("20", "Red Dead")
        try writeRegistry("system.reg", "[Software\\\\Rockstar]\n\"InstallFolderSteam\"=\"C:\\\\Program Files (x86)\\\\Steam\\\\steamapps\\\\common\\\\Red Dead\\\\Red Dead\"\n")
        try writeRegistry("user.reg", "[Software\\\\Other]\n\"x\"=\"1\"\n")
        let relocation = SteamRelocation(bottle: bottle)

        let plan = try GamesMover.plan(games: [game], yourGames: yourGames)
        #expect(plan.items.count == 1)
        let outcome = try await GamesMover.move(plan) { item in
            try relocation.relocate(appID: item.game.storeID, from: item.source, to: item.destination)
        }
        #expect(outcome.moved.count == 1 && outcome.failed.isEmpty)

        let library = yourGames.appendingPathComponent("Steam/steamapps")
        #expect(fm.fileExists(atPath: library.appendingPathComponent("common/Red Dead/data/a.pak").path))
        #expect(fm.fileExists(atPath: library.appendingPathComponent("appmanifest_20.acf").path))
        #expect(fm.fileExists(atPath: library.appendingPathComponent("shadercache/20/c.bin").path))
        #expect(fm.fileExists(atPath: library.appendingPathComponent("libraryfolder.vdf").path))
        #expect(!fm.fileExists(atPath: steamapps.appendingPathComponent("common/Red Dead").path))
        #expect(!fm.fileExists(atPath: steamapps.appendingPathComponent("appmanifest_20.acf").path))
        #expect(!fm.fileExists(atPath: steamapps.appendingPathComponent("shadercache/20").path))

        // Steam's list now has the library, and the library scan finds the game there.
        let list = try VDFParser.parse(String(contentsOf: steamapps.appendingPathComponent("libraryfolders.vdf"), encoding: .utf8))
        #expect(list.value(at: "libraryfolders", "1", "apps", "20")?.string == "900")
        #expect(list.value(at: "libraryfolders", "0", "apps", "10")?.string == "500")
        let found = SteamLibrary.scan(bottle: bottle)
        #expect(found.map(\.storeID) == ["20"])
        #expect(EnvironmentMover.canonical(found[0].installPath!).path == EnvironmentMover.canonical(library.appendingPathComponent("common/Red Dead")).path)

        // The registry names the new folder, the originals are backed up, and the unrelated file is untouched.
        let reg = try String(contentsOf: bottle.url.appendingPathComponent("system.reg"), encoding: .utf8)
        #expect(reg.hasPrefix("[Software\\\\Rockstar]\n\"InstallFolderSteam\"=\"Z:\\\\"))
        #expect(reg.contains("YourGames\\\\Steam\\\\steamapps\\\\common\\\\Red Dead\\\\Red Dead\""))
        #expect(fm.fileExists(atPath: bottle.url.appendingPathComponent("system.reg.mapc-backup-yourgames").path))
        #expect(!fm.fileExists(atPath: bottle.url.appendingPathComponent("user.reg.mapc-backup-yourgames").path))
    }

    @Test func aFailedMoveLeavesEverythingAsItWas() async throws {
        defer { cleanup() }
        let game = try makeGame("20", "Red Dead")
        // A registry that isn't text makes the relocation fail before it changes anything.
        try Data([0xFF, 0xFE, 0x00, 0xD8, 0x41]).write(to: bottle.url.appendingPathComponent("system.reg"))
        let before = try String(contentsOf: steamapps.appendingPathComponent("libraryfolders.vdf"), encoding: .utf8)
        let relocation = SteamRelocation(bottle: bottle)

        let plan = try GamesMover.plan(games: [game], yourGames: yourGames)
        let outcome = try await GamesMover.move(plan) { item in
            try relocation.relocate(appID: item.game.storeID, from: item.source, to: item.destination)
        }
        #expect(outcome.moved.isEmpty && outcome.failed.count == 1)
        #expect(fm.fileExists(atPath: steamapps.appendingPathComponent("common/Red Dead/data/a.pak").path))
        #expect(fm.fileExists(atPath: steamapps.appendingPathComponent("appmanifest_20.acf").path))
        #expect(!fm.fileExists(atPath: yourGames.appendingPathComponent("Steam/steamapps/common/Red Dead").path))
        #expect(try String(contentsOf: steamapps.appendingPathComponent("libraryfolders.vdf"), encoding: .utf8) == before)
    }

    @Test func gamesThatAreStillInstallingAreSkipped() throws {
        defer { cleanup() }
        let busy = try makeGame("2", "Busy", flags: "1026")
        let plan = try GamesMover.plan(games: [busy], yourGames: yourGames)
        #expect(plan.items.isEmpty)
        #expect(plan.skipped.map(\.title) == ["Busy"])
    }
}
