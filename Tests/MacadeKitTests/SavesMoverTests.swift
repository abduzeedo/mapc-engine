import Foundation
import Testing
@testable import MacadeKit

@Suite struct SavesMoverTests {
    let fm = FileManager.default
    let root: URL
    let paths: Paths
    var documents: URL { root.appendingPathComponent("MacDocuments") }
    var yourGames: URL { Paths.yourGames(in: root.appendingPathComponent("Games")) }

    init() throws {
        root = fm.temporaryDirectory.appendingPathComponent("savesmover-\(UUID().uuidString)", isDirectory: true)
        paths = Paths(home: root.appendingPathComponent("home"))
        for (folder, files) in [
            "My Games/Alpha": ["save1.sav"], "Rockstar Games/Game Beta": ["profile.dat"], "Trackmania": ["config.xml"], "Models": ["mine.blend"],
        ] {
            let dir = documents.appendingPathComponent(folder)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for f in files { try "x".write(to: dir.appendingPathComponent(f), atomically: true, encoding: .utf8) }
        }
        try "hidden".write(to: documents.appendingPathComponent(".hidden"), atomically: true, encoding: .utf8)
        try "pdf".write(to: documents.appendingPathComponent("letter.pdf"), atomically: true, encoding: .utf8)
        for kind in [BottleKind.steam, .epic] {
            let users = Bottle(kind: kind, paths: paths).driveC.appendingPathComponent("users")
            try fm.createDirectory(at: users.appendingPathComponent("me"), withIntermediateDirectories: true)
            try fm.createDirectory(at: users.appendingPathComponent("Public/Documents"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: users.appendingPathComponent("me/Documents").path, withDestinationPath: documents.path)
            try fm.createSymbolicLink(atPath: users.appendingPathComponent("crossover").path, withDestinationPath: "me")
        }
    }

    func cleanup() { try? fm.removeItem(at: root) }

    var games: [Game] {
        [Game(store: .steam, storeID: "1", title: "Game Beta", isInstalled: true, installPath: nil),
         Game(store: .epic, storeID: "2", title: "Trackmania Turbo", isInstalled: true, installPath: nil),
         Game(store: .epic, storeID: "3", title: "Not Installed Thing", isInstalled: false, installPath: nil)]
    }

    @Test func scanSuggestsFoldersOfInstalledGames() throws {
        defer { cleanup() }
        let scan = try #require(SavesMover.scan(paths: paths, games: games, yourGames: yourGames))
        #expect(scan.folders.map(\.name) == ["Models", "My Games", "Rockstar Games", "Trackmania"])   // no files, no hidden items
        #expect(scan.folders.filter(\.suggested).map(\.name) == ["My Games", "Rockstar Games", "Trackmania"])
        #expect(scan.links.count == 2)                                   // crossover isn't counted twice, Public isn't a profile
        #expect(!scan.isDone)
    }

    @Test func movesTheChosenFoldersAndRelinksEveryEnvironment() throws {
        defer { cleanup() }
        let scan = try #require(SavesMover.scan(paths: paths, games: games, yourGames: yourGames))
        let outcome = try SavesMover.move(scan, folders: ["My Games", "Rockstar Games", "Trackmania"])
        #expect(outcome.moved.count == 3 && outcome.relinked == 2 && outcome.leftovers.isEmpty)

        let saves = yourGames.appendingPathComponent("Saves")
        #expect(fm.fileExists(atPath: saves.appendingPathComponent("My Games/Alpha/save1.sav").path))
        #expect(fm.fileExists(atPath: saves.appendingPathComponent("Rockstar Games/Game Beta/profile.dat").path))
        #expect(!fm.fileExists(atPath: documents.appendingPathComponent("Trackmania").path))
        #expect(fm.fileExists(atPath: documents.appendingPathComponent("Models/mine.blend").path))      // not chosen: stays
        #expect(fm.fileExists(atPath: documents.appendingPathComponent("letter.pdf").path))

        // Through either environment's link the games see the saves.
        for kind in [BottleKind.steam, .epic] {
            let seen = Bottle(kind: kind, paths: paths).driveC.appendingPathComponent("users/crossover/Documents/My Games/Alpha/save1.sav")
            #expect(fm.fileExists(atPath: seen.path))
        }
        // A second scan has nothing left to do, and the existing save-finder still resolves Documents.
        #expect(SavesMover.scan(paths: paths, games: games, yourGames: yourGames)?.isDone == true)
        let roots = SaveRoots(bottle: Bottle(kind: .steam, paths: paths), installPath: nil, userName: "me")
        #expect(roots.resolve(SaveSource(root: .documents, path: "Trackmania"))?.path.hasSuffix("Saves/Trackmania") == true)
    }

    @Test func aFailureUndoesEverything() throws {
        defer { cleanup() }
        // YourGames/Saves already has a "Trackmania": the move must stop and put everything back.
        try fm.createDirectory(at: yourGames.appendingPathComponent("Saves/Trackmania"), withIntermediateDirectories: true)
        let scan = try #require(SavesMover.scan(paths: paths, games: games, yourGames: yourGames))
        #expect(throws: GamesMoveError.self) { try SavesMover.move(scan, folders: ["My Games", "Trackmania"]) }

        #expect(fm.fileExists(atPath: documents.appendingPathComponent("My Games/Alpha/save1.sav").path))
        #expect(fm.fileExists(atPath: documents.appendingPathComponent("Trackmania/config.xml").path))
        #expect(!fm.fileExists(atPath: yourGames.appendingPathComponent("Saves/My Games").path))
        for link in SavesMover.links(paths: paths) {
            #expect(EnvironmentMover.canonical(link.target).path == EnvironmentMover.canonical(documents).path)
        }
    }

    @Test func aFolderThatHoldsYourGamesIsNotOffered() throws {
        defer { cleanup() }
        let inside = documents.appendingPathComponent("Games/YourGames")
        let scan = try #require(SavesMover.scan(paths: paths, games: games, yourGames: inside))
        #expect(!scan.folders.map(\.name).contains("Games"))
    }

    @Test func noLinksMeansNothingToMove() {
        defer { cleanup() }
        let empty = Paths(home: root.appendingPathComponent("empty"))
        #expect(SavesMover.scan(paths: empty, games: games, yourGames: yourGames) == nil)
    }
}
