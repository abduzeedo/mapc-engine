import Foundation

public enum GamesMoveError: Error, LocalizedError, Equatable {
    case notLocal
    case readOnly
    case notEnoughSpace(needed: Int64, available: Int64)
    case copyFailed(String)
    case verifyFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notLocal: "Pick a folder on this Mac or on a drive connected to it. Games can't run from a network drive."
        case .readOnly: "MaPC can't write to that drive."
        case .notEnoughSpace(let needed, let available):
            "The games need \(Self.bytes(needed)), and that drive has \(Self.bytes(available)) free."
        case .copyFailed(let detail): "Couldn't copy the game: \(detail)"
        case .verifyFailed(let detail): "The copy didn't match the original (\(detail)). The original was kept."
        }
    }

    static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
}

/// Moves games installed by Epic, GOG, Amazon and Steam into `YourGames` (`Paths.yourGames`), whatever folder they were
/// installed in. Each game is moved on its own, and a game that fails stays exactly where it was and keeps working.
///
/// Order, per game: the files are moved (a rename on the same drive; otherwise copied under a hidden name, checked
/// against the original, then renamed); then the store's own record is pointed at the new folder; only then is the
/// original deleted. A failure at any step undoes the steps before it.
public enum GamesMover {
    /// The stores whose games sit in a folder of their own, and that folder inside `YourGames`. Steam is a library folder
    /// with `steamapps/common` inside it, so it isn't here; see `destination(of:in:)`.
    public static func folderName(for store: StoreKind) -> String? {
        switch store {
        case .epic: "Epic"
        case .gog: "GOG"
        case .amazon: "Amazon"
        case .steam, .ubisoft, .ea: nil
        }
    }

    /// Where `game` belongs in `yourGames`: its store's folder, then its own folder's name. Nil for games MaPC doesn't move.
    public static func destination(of game: Game, in yourGames: URL) -> URL? {
        guard game.isInstalled, let source = game.installPath else { return nil }
        if game.store == .steam {
            return SteamRelocation.libraryFolder(in: yourGames).appendingPathComponent("steamapps/common/\(source.lastPathComponent)", isDirectory: true)
        }
        guard let store = folderName(for: game.store) else { return nil }
        return yourGames.appendingPathComponent(store, isDirectory: true).appendingPathComponent(source.lastPathComponent, isDirectory: true)
    }

    /// An installed game of a store MaPC moves, which isn't in `yourGames` yet.
    public static func needsMoving(_ game: Game, yourGames: URL) -> Bool {
        guard let destination = destination(of: game, in: yourGames), let source = game.installPath else { return false }
        return EnvironmentMover.canonical(source).path != EnvironmentMover.canonical(destination).path
    }

    public struct Item: Sendable, Equatable {
        public let game: Game
        public let source: URL
        public let destination: URL
        public let bytes: Int64
    }

    public struct Skipped: Sendable, Equatable {
        public let title: String
        public let reason: String
    }

    public struct Plan: Sendable, Equatable {
        public let yourGames: URL
        public let items: [Item]
        public let skipped: [Skipped]
        /// Disk space the games take.
        public var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
        public var isEmpty: Bool { items.isEmpty }
    }

    public struct Outcome: Sendable, Equatable {
        public var moved: [Item] = []
        public var failed: [(item: Item, reason: String)] = []
        /// Originals that were copied but couldn't be deleted. The game runs from its new folder.
        public var leftovers: [URL] = []

        public static func == (a: Outcome, b: Outcome) -> Bool {
            a.moved == b.moved && a.leftovers == b.leftovers && a.failed.map(\.item) == b.failed.map(\.item)
                && a.failed.map(\.reason) == b.failed.map(\.reason)
        }
    }

    // MARK: Plan

    /// Lists the installed Epic, GOG, Amazon and Steam games that aren't in `yourGames` yet, and checks the drive.
    public static func plan(games: [Game], yourGames: URL) throws -> Plan {
        let fm = FileManager.default
        let root = EnvironmentMover.canonical(yourGames)
        let target = EnvironmentMover.existingAncestor(of: yourGames)
        let values = try target.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsReadOnlyKey, .volumeIdentifierKey])
        if values.volumeIsLocal == false { throw GamesMoveError.notLocal }
        if values.volumeIsReadOnly == true { throw GamesMoveError.readOnly }

        var items: [Item] = [], skipped: [Skipped] = []
        var taken = Set<String>()
        for game in games where game.isInstalled {
            guard let destination = destination(of: game, in: yourGames), let source = game.installPath else { continue }
            let from = EnvironmentMover.canonical(source), to = EnvironmentMover.canonical(destination)
            if from.path == to.path { continue }                                    // already in YourGames
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: source.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                skipped.append(.init(title: game.title, reason: "Its folder isn't there."))
                continue
            }
            // Never move something that isn't clearly one game's own folder, or a folder that holds YourGames.
            if source.standardizedFileURL.pathComponents.count < 4 || root.path.hasPrefix(from.path + "/") || to.path.hasPrefix(from.path + "/") {
                skipped.append(.init(title: game.title, reason: "Its folder isn't safe to move."))
                continue
            }
            if game.store == .steam {
                if let reason = SteamRelocation.blocker(for: game) { skipped.append(.init(title: game.title, reason: reason)); continue }
                // Wine stores the path as text, and a name with accents or symbols is where Steam games most often fail.
                if !destination.path.unicodeScalars.allSatisfy({ $0.isASCII }) {
                    skipped.append(.init(title: game.title, reason: "Steam games need a folder path with only plain letters, numbers and spaces."))
                    continue
                }
            }
            if fm.fileExists(atPath: destination.path) || !taken.insert(to.path.lowercased()).inserted {
                skipped.append(.init(title: game.title, reason: "YourGames already has a folder named “\(source.lastPathComponent)”."))
                continue
            }
            items.append(Item(game: game, source: source, destination: destination, bytes: EnvironmentMover.allocatedSize(of: source)))
        }

        // Games on another drive are copied, so they need room; games on this drive are renamed.
        let needed = items.filter { !sameVolume($0.source, values.volumeIdentifier as? NSObject) }.reduce(Int64(0)) { $0 + $1.bytes }
        if needed > 0, let available = EnvironmentMover.availableCapacity(at: target), available < needed + 512 * 1024 * 1024 {
            throw GamesMoveError.notEnoughSpace(needed: needed, available: available)
        }
        return Plan(yourGames: yourGames, items: items, skipped: skipped)
    }

    // MARK: Move

    /// Moves each game, one at a time. `relocate` points the store's record at the game's new folder (its files are
    /// already there); when it throws, the move of that game is undone. Throws only when cancelled.
    public static func move(_ plan: Plan,
                            relocate: @Sendable (Item) async throws -> Void,
                            onProgress: (@Sendable (String) -> Void)? = nil) async throws -> Outcome {
        var outcome = Outcome()
        for (index, item) in plan.items.enumerated() {
            try Task.checkCancellation()
            onProgress?("Moving \(item.game.title) (\(index + 1) of \(plan.items.count))…")
            do {
                if let leftover = try await moveOne(item, relocate: relocate) { outcome.leftovers.append(leftover) }
                outcome.moved.append(item)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                outcome.failed.append((item, error.localizedDescription))
            }
        }
        removeEmptyStoreFolders(of: outcome.moved)
        return outcome
    }

    /// Returns the original's folder when it was copied and couldn't be deleted afterwards.
    private static func moveOne(_ item: Item, relocate: @Sendable (Item) async throws -> Void) async throws -> URL? {
        let fm = FileManager.default
        let parent = item.destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let destinationVolume = (try? parent.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject

        if sameVolume(item.source, destinationVolume) {
            do { try fm.moveItem(at: item.source, to: item.destination) } catch { throw GamesMoveError.copyFailed(error.localizedDescription) }
            do { try await relocate(item) } catch {
                try? fm.moveItem(at: item.destination, to: item.source)
                throw error
            }
            return nil
        }

        // Another drive: copy under a hidden name first, so a half-copied game never looks real.
        let temp = parent.appendingPathComponent(".\(item.destination.lastPathComponent).moving", isDirectory: true)
        try? fm.removeItem(at: temp)
        do {
            // ditto keeps symbolic links as links, permissions and extended attributes.
            let r = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/ditto"), [item.source.path, temp.path])
            guard r.succeeded else { throw GamesMoveError.copyFailed(r.output.split(separator: "\n").last.map(String.init) ?? "ditto failed") }
            try verify(copy: temp, of: item.source)
            try fm.moveItem(at: temp, to: item.destination)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
        do { try await relocate(item) } catch {
            try? fm.removeItem(at: item.destination)         // the original is untouched and still the game's folder
            throw error
        }
        do { try fm.removeItem(at: item.source) } catch { return item.source }
        return nil
    }

    // MARK: Helpers

    /// Moves a file or folder: a rename on the same drive; otherwise a checked copy, with the original deleted at `commit`.
    static func transfer(_ source: URL, to target: URL) throws -> (undo: () -> Void, commit: () -> Void) {
        let fm = FileManager.default
        let a = (try? source.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        let b = (try? target.deletingLastPathComponent().resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        if let a, let b, a == b {
            try fm.moveItem(at: source, to: target)
            return ({ try? fm.moveItem(at: target, to: source) }, {})
        }
        let r = try ProcessRunnerSync.run("/usr/bin/ditto", [source.path, target.path])
        guard r else { throw GamesMoveError.copyFailed("couldn't copy \(source.lastPathComponent)") }
        try verify(copy: target, of: source)
        return ({ try? fm.removeItem(at: target) }, { try? fm.removeItem(at: source) })
    }

    private static func sameVolume(_ url: URL, _ other: NSObject?) -> Bool {
        guard let other, let id = (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject else { return false }
        return id == other
    }

    /// The copy has the same files and the same bytes as the original (symbolic links not followed).
    static func verify(copy: URL, of original: URL) throws {
        let a = fingerprint(of: original), b = fingerprint(of: copy)
        guard a == b else { throw GamesMoveError.verifyFailed("\(a.files) files, \(a.bytes) bytes against \(b.files) files, \(b.bytes) bytes") }
    }

    static func fingerprint(of folder: URL) -> (files: Int, bytes: Int64) {
        let keys: [URLResourceKey] = [.fileSizeKey, .isSymbolicLinkKey, .isDirectoryKey]
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return (0, 0) }
        var files = 0, bytes: Int64 = 0
        for case let url as URL in e {
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            files += 1
            if v.isSymbolicLink != true, v.isDirectory != true { bytes += Int64(v.fileSize ?? 0) }
        }
        return (files, bytes)
    }

    /// `Epic`, `GOG` or `Amazon` folders the moved games left empty (only a Finder `.DS_Store` in them) go away.
    /// Anything else in them stays.
    private static func removeEmptyStoreFolders(of moved: [Item]) {
        let fm = FileManager.default
        let names = Set(StoreKind.allCases.compactMap(folderName(for:)))
        for parent in Set(moved.map { $0.source.deletingLastPathComponent() }) where names.contains(parent.lastPathComponent) {
            let rest = ((try? fm.contentsOfDirectory(atPath: parent.path)) ?? []).filter { $0 != ".DS_Store" }
            if rest.isEmpty { try? fm.removeItem(at: parent) }
        }
    }
}

/// A blocking `Process` run, for the few small copies that happen inside a synchronous step.
enum ProcessRunnerSync {
    static func run(_ executable: String, _ arguments: [String]) throws -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}
