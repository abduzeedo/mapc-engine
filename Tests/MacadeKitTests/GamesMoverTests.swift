import Foundation
import Testing
@testable import MacadeKit

@Suite struct GamesMoverTests {
    let fm = FileManager.default
    let root: URL

    init() throws {
        root = fm.temporaryDirectory.appendingPathComponent("gamesmover-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    var yourGames: URL { Paths.yourGames(in: root.appendingPathComponent("Games")) }
    func cleanup() { try? fm.removeItem(at: root) }

    @discardableResult
    func makeGame(_ store: StoreKind, _ name: String, in base: URL? = nil, files: [String: String] = ["game.exe": "exe", "data/a.pak": "pak"]) throws -> Game {
        let folder = (base ?? root.appendingPathComponent("Games/\(GamesMover.folderName(for: store) ?? "x")"))
            .appendingPathComponent(name, isDirectory: true)
        for (path, text) in files {
            let url = folder.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        return Game(store: store, storeID: name, title: name, isInstalled: true, installPath: folder)
    }

    // MARK: Layout

    @Test func providersInstallIntoYourGames() {
        let paths = Paths(home: root.appendingPathComponent("home"))
        let games = root.appendingPathComponent("Games")
        #expect(EpicProvider(paths: paths, gamesFolder: games).gamesFolder == games.appendingPathComponent("YourGames/Epic", isDirectory: true))
        #expect(GOGProvider(paths: paths, gamesFolder: games).gamesFolder == games.appendingPathComponent("YourGames/GOG", isDirectory: true))
        #expect(AmazonProvider(paths: paths, gamesFolder: games).gamesFolder == games.appendingPathComponent("YourGames/Amazon", isDirectory: true))
        #expect(EpicProvider(paths: paths, gamesFolder: games).legacyGamesFolder == games.appendingPathComponent("Epic", isDirectory: true))
        for store in [StoreKind.epic, .gog, .amazon] {
            #expect(GamesMover.folderName(for: store) != nil)
        }
        #expect(GamesMover.folderName(for: .steam) == nil)
    }

    // MARK: Plan

    @Test func planListsOnlyGamesOutsideYourGames() throws {
        defer { cleanup() }
        let old = try makeGame(.epic, "OldGame")
        let gog = try makeGame(.gog, "GogGame")
        let there = try makeGame(.amazon, "Already", in: yourGames.appendingPathComponent("Amazon"))
        let steam = try makeGame(.steam, "SteamGame", in: root.appendingPathComponent("Steam"))
        var missing = old; missing.installPath = root.appendingPathComponent("Games/Epic/Gone")
        var notInstalled = old; notInstalled.isInstalled = false

        let plan = try GamesMover.plan(games: [old, gog, there, steam, missing, notInstalled], yourGames: yourGames)
        #expect(plan.items.map(\.game.title).sorted() == ["GogGame", "OldGame"])
        #expect(plan.items.first { $0.game.title == "OldGame" }?.destination.path.hasSuffix("YourGames/Epic/OldGame") == true)
        #expect(plan.skipped.map(\.title).sorted() == ["OldGame", "SteamGame"])   // folder gone; no Steam record
        #expect(plan.bytes > 0)
    }

    @Test func planSkipsANameAlreadyTaken() throws {
        defer { cleanup() }
        let a = try makeGame(.epic, "Same", in: root.appendingPathComponent("A"))
        let b = try makeGame(.epic, "Same", in: root.appendingPathComponent("B"))
        let b2 = Game(store: .epic, storeID: "other", title: "Other", isInstalled: true, installPath: b.installPath)
        try fm.createDirectory(at: yourGames.appendingPathComponent("GOG/Taken"), withIntermediateDirectories: true)
        let taken = try makeGame(.gog, "Taken", in: root.appendingPathComponent("C"))
        let plan = try GamesMover.plan(games: [a, b2, taken], yourGames: yourGames)
        #expect(plan.items.count == 1)
        #expect(plan.skipped.count == 2)
    }

    @Test func planRefusesAFolderThatHoldsYourGames() throws {
        defer { cleanup() }
        // A game whose install path is the games folder itself must never be "moved" into its own subfolder.
        let games = root.appendingPathComponent("Games", isDirectory: true)
        try fm.createDirectory(at: games, withIntermediateDirectories: true)
        let game = Game(store: .epic, storeID: "x", title: "X", isInstalled: true, installPath: games)
        let plan = try GamesMover.plan(games: [game], yourGames: yourGames)
        #expect(plan.items.isEmpty)
        #expect(plan.skipped.count == 1)
    }

    // MARK: Move (same drive)

    @Test func moveRenamesAndPointsTheRecordAtTheNewFolder() async throws {
        defer { cleanup() }
        let game = try makeGame(.epic, "OldGame")
        let plan = try GamesMover.plan(games: [game], yourGames: yourGames)
        let recorded = Recorder()
        let outcome = try await GamesMover.move(plan, relocate: { await recorded.add($0.destination) })

        #expect(outcome.moved.count == 1 && outcome.failed.isEmpty && outcome.leftovers.isEmpty)
        let dest = yourGames.appendingPathComponent("Epic/OldGame")
        #expect(try String(contentsOf: dest.appendingPathComponent("data/a.pak"), encoding: .utf8) == "pak")
        #expect(!fm.fileExists(atPath: game.installPath!.path))
        #expect(await recorded.urls == [dest])
        // The now-empty old store folder is removed.
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("Games/Epic").path))
    }

    @Test func moveKeepsAnOldStoreFolderThatHoldsOtherThings() async throws {
        defer { cleanup() }
        let game = try makeGame(.epic, "OldGame")
        let other = try makeGame(.epic, "StillHere")
        let plan = try GamesMover.plan(games: [game], yourGames: yourGames)
        _ = try await GamesMover.move(plan, relocate: { _ in })
        #expect(fm.fileExists(atPath: other.installPath!.path))
    }

    @Test func aFailedRecordUpdateUndoesTheMove() async throws {
        defer { cleanup() }
        let game = try makeGame(.epic, "OldGame")
        let other = try makeGame(.gog, "Fine")
        let plan = try GamesMover.plan(games: [game, other], yourGames: yourGames)
        struct Boom: Error, LocalizedError { var errorDescription: String? { "boom" } }
        let outcome = try await GamesMover.move(plan, relocate: { if $0.game.store == .epic { throw Boom() } })

        #expect(outcome.failed.map(\.item.game.title) == ["OldGame"])
        #expect(outcome.failed.first?.reason == "boom")
        #expect(outcome.moved.map(\.game.title) == ["Fine"])         // the other game still moved
        #expect(try String(contentsOf: game.installPath!.appendingPathComponent("game.exe"), encoding: .utf8) == "exe")
        #expect(!fm.fileExists(atPath: yourGames.appendingPathComponent("Epic/OldGame").path))
    }

    @Test func verifyCatchesAnIncompleteCopy() throws {
        defer { cleanup() }
        let game = try makeGame(.epic, "G")
        let copy = root.appendingPathComponent("copy")
        try fm.copyItem(at: game.installPath!, to: copy)
        try GamesMover.verify(copy: copy, of: game.installPath!)
        try fm.removeItem(at: copy.appendingPathComponent("data/a.pak"))
        #expect(throws: GamesMoveError.self) { try GamesMover.verify(copy: copy, of: game.installPath!) }
    }

    // MARK: Move (another drive)

    /// A real second drive: a small disk image. Skipped when macOS won't make one (no hdiutil, sandbox).
    @Test func movesToAnotherDriveByCopyingThenDeletingTheOriginal() async throws {
        defer { cleanup() }
        let image = root.appendingPathComponent("drive.sparseimage")
        let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")
        let create = try await ProcessRunner.run(hdiutil, ["create", "-size", "2g", "-type", "SPARSE", "-fs", "APFS", "-volname", "MaPCMoverTest", image.path])
        guard create.succeeded else { return }
        let attach = try await ProcessRunner.run(hdiutil, ["attach", "-nobrowse", image.path])
        guard attach.succeeded, let mount = attach.output.split(separator: "\n").compactMap({ line -> String? in
            guard let r = line.range(of: "/Volumes/") else { return nil }
            return String(line[r.lowerBound...]).trimmingCharacters(in: .whitespaces)
        }).first else { return }
        defer { _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/hdiutil"), arguments: ["detach", "-force", mount]) }

        let game = try makeGame(.gog, "Big", files: ["a.bin": String(repeating: "x", count: 100_000), "sub/b.txt": "b"])
        try fm.createSymbolicLink(atPath: game.installPath!.appendingPathComponent("link").path, withDestinationPath: "sub/b.txt")
        let target = URL(fileURLWithPath: mount).appendingPathComponent("Games/YourGames", isDirectory: true)
        let plan = try GamesMover.plan(games: [game], yourGames: target)
        let outcome = try await GamesMover.move(plan, relocate: { _ in })

        #expect(outcome.moved.count == 1 && outcome.failed.isEmpty && outcome.leftovers.isEmpty)
        let dest = target.appendingPathComponent("GOG/Big")
        #expect(try String(contentsOf: dest.appendingPathComponent("sub/b.txt"), encoding: .utf8) == "b")
        #expect(try fm.destinationOfSymbolicLink(atPath: dest.appendingPathComponent("link").path) == "sub/b.txt")
        #expect(!fm.fileExists(atPath: game.installPath!.path))
        // Nothing half-copied is left behind.
        #expect(((try? fm.contentsOfDirectory(atPath: target.appendingPathComponent("GOG").path)) ?? []) == ["Big"])
    }

    // MARK: Store records

    @Test func gogRecordFollowsTheMove() throws {
        defer { cleanup() }
        let gog = GOGProvider(paths: Paths(home: root.appendingPathComponent("home")), gamesFolder: root.appendingPathComponent("Games"))
        let old = root.appendingPathComponent("Games/GOG/Game")
        var installed = GOGInstalled()
        installed.games["42"] = .init(title: "Game", path: old)
        try gog.saveInstalled(installed)
        let game = Game(store: .gog, storeID: "42", title: "Game", isInstalled: true, installPath: old)
        try gog.relocate(game, to: gog.gamesFolder.appendingPathComponent("Game"))
        #expect(gog.loadInstalled().games["42"]?.path.path == gog.gamesFolder.appendingPathComponent("Game").path)
        #expect(throws: GOGError.self) { try gog.relocate(Game(store: .gog, storeID: "nope", title: "N", isInstalled: true), to: old) }
    }

    @Test func amazonRecordChangesOnlyThePath() async throws {
        defer { cleanup() }
        let amazon = AmazonProvider(paths: Paths(home: root.appendingPathComponent("home")), gamesFolder: root.appendingPathComponent("Games"))
        try fm.createDirectory(at: amazon.installedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let json = #"[{"id":"a1","path":"/old/A","version":"7","extra":{"k":[1,2]}},{"id":"b2","path":"/old/B"}]"#
        try json.write(to: amazon.installedFile, atomically: true, encoding: .utf8)
        let game = Game(store: .amazon, storeID: "a1", title: "A", isInstalled: true)
        let dest = amazon.gamesFolder.appendingPathComponent("A")
        try await amazon.relocate(game, to: dest)

        let entries = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: amazon.installedFile)) as? [[String: Any]])
        #expect(entries.count == 2)
        #expect(entries[0]["path"] as? String == dest.path)
        #expect(entries[0]["version"] as? String == "7")
        #expect((entries[0]["extra"] as? [String: Any])?["k"] as? [Int] == [1, 2])
        #expect(entries[1]["path"] as? String == "/old/B")
        await #expect(throws: AmazonError.self) { try await amazon.relocate(Game(store: .amazon, storeID: "zz", title: "Z", isInstalled: true), to: dest) }
    }
}

private actor Recorder {
    var urls: [URL] = []
    func add(_ url: URL) { urls.append(url) }
}
