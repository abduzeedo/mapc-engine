import Foundation

/// Moves the folders games keep in Windows' "Documents" out of the Mac's own Documents folder, into `YourGames/Saves`.
///
/// Wine links `Documents` in every environment to the Mac's `~/Documents`, so games write their saves and settings
/// there, mixed with the user's own files. Moving them means two things: the chosen folders move, and each
/// environment's `Documents` link is pointed at the new folder. A folder left behind is no longer seen by the games
/// (a game would start with a fresh profile), so the user picks the folders, and the suggestion is every folder that
/// belongs to an installed game.
public enum SavesMover {
    public static let folderName = "Saves"

    public static func folder(in yourGames: URL) -> URL { yourGames.appendingPathComponent(folderName, isDirectory: true) }

    /// One environment's `Documents` link.
    public struct Link: Sendable, Equatable {
        public let bottle: BottleKind
        public let link: URL
        /// Where it points, as a full path.
        public let target: URL
    }

    /// A folder in the Documents folder the environments use.
    public struct Folder: Sendable, Equatable, Identifiable {
        public let name: String
        public let url: URL
        /// Known only for folders that belong to an installed game.
        public let bytes: Int64?
        /// It is named like an installed game, or holds a folder that is.
        public let suggested: Bool
        public var id: String { name }
    }

    public struct Scan: Sendable, Equatable {
        /// The folder the environments' `Documents` links point at now.
        public let source: URL
        public let destination: URL
        public let folders: [Folder]
        /// The links that still point at `source`.
        public let links: [Link]
        /// Nothing to do: the environments already use `destination`.
        public var isDone: Bool { links.isEmpty }
    }

    public struct Outcome: Sendable, Equatable {
        public var moved: [String] = []
        public var relinked = 0
        /// Originals that were copied but couldn't be deleted afterwards.
        public var leftovers: [URL] = []
    }

    // MARK: Scan

    /// Every environment's `Documents` link (a profile that is itself a link, like `crossover`, is not counted twice).
    public static func links(paths: Paths) -> [Link] {
        let fm = FileManager.default
        var result: [Link] = []
        for kind in BottleKind.allCases {
            let users = Bottle(kind: kind, paths: paths).driveC.appendingPathComponent("users", isDirectory: true)
            for name in ((try? fm.contentsOfDirectory(atPath: users.path)) ?? []).sorted() where name != "Public" {
                let profile = users.appendingPathComponent(name, isDirectory: true)
                guard !FileScan.isSymlink(profile) else { continue }
                let link = profile.appendingPathComponent("Documents")
                guard FileScan.isSymlink(link), let raw = try? fm.destinationOfSymbolicLink(atPath: link.path) else { continue }
                let target = URL(fileURLWithPath: raw, relativeTo: link.deletingLastPathComponent()).standardizedFileURL
                result.append(Link(bottle: kind, link: link, target: target))
            }
        }
        return result
    }

    /// Where the environments' `Documents` links point other than `YourGames/Saves`. Nil when no environment has such a link.
    public static func foldersInUse(paths: Paths, yourGames: URL) -> [URL]? {
        let all = links(paths: paths)
        guard !all.isEmpty else { return nil }
        let here = EnvironmentMover.canonical(folder(in: yourGames)).path
        var seen = Set<String>()
        return all.map(\.target).filter { EnvironmentMover.canonical($0).path != here && seen.insert(EnvironmentMover.canonical($0).path).inserted }
    }

    /// What can move. Nil when no environment links its `Documents` out of the bottle.
    public static func scan(paths: Paths, games: [Game], yourGames: URL) -> Scan? {
        let all = links(paths: paths)
        guard !all.isEmpty else { return nil }
        // Where most environments point: normally the Mac's own Documents folder.
        let counts = Dictionary(grouping: all, by: { EnvironmentMover.canonical($0.target).path })
        guard let source = counts.max(by: { $0.value.count < $1.value.count })?.value.first?.target else { return nil }
        let destination = folder(in: yourGames)
        if EnvironmentMover.canonical(source).path == EnvironmentMover.canonical(destination).path {
            return Scan(source: source, destination: destination, folders: [], links: [])
        }

        let fm = FileManager.default
        let keys = games.filter(\.isInstalled).map { SaveLocator.nameKeys($0.title) }.filter { !$0.isEmpty }
        let root = EnvironmentMover.canonical(destination)
        var folders: [Folder] = []
        for name in ((try? fm.contentsOfDirectory(atPath: source.path)) ?? []).sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }) {
            let url = source.appendingPathComponent(name, isDirectory: true)
            guard !name.hasPrefix("."), FileScan.isDirectory(url), !FileScan.isSymlink(url) else { continue }
            // Never offer a folder that holds YourGames itself.
            if root.path.hasPrefix(EnvironmentMover.canonical(url).path + "/") { continue }
            let suggested = belongsToAGame(name, url: url, keys: keys)
            folders.append(Folder(name: name, url: url, bytes: suggested ? EnvironmentMover.allocatedSize(of: url) : nil, suggested: suggested))
        }
        let here = EnvironmentMover.canonical(source).path
        return Scan(source: source, destination: destination, folders: folders,
                    links: all.filter { EnvironmentMover.canonical($0.target).path == here })
    }

    /// The folder is named like an installed game, or a folder inside it is ("Rockstar Games/Red Dead Redemption 2"),
    /// or it is the conventional "My Games".
    static func belongsToAGame(_ name: String, url: URL, keys: [[String]]) -> Bool {
        if name.lowercased() == "my games" { return true }
        if keys.contains(where: { SaveLocator.matches(name, keys: $0) }) { return true }
        let inside = ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).prefix(200)
        return inside.contains { child in !child.hasPrefix(".") && keys.contains { SaveLocator.matches(child, keys: $0) } }
    }

    // MARK: Move

    /// Moves the chosen folders and points every environment at `scan.destination`. All or nothing: when anything
    /// fails, what was done is undone and the error is thrown. Nothing may be running in the environments.
    public static func move(_ scan: Scan, folders chosen: Set<String>) throws -> Outcome {
        let fm = FileManager.default
        let selected = scan.folders.filter { chosen.contains($0.name) }
        var undo: [() -> Void] = [], commit: [() -> Void] = []
        var outcome = Outcome()
        func rollback() { for step in undo.reversed() { step() } }

        do {
            try fm.createDirectory(at: scan.destination, withIntermediateDirectories: true)
            for folder in selected {
                let target = scan.destination.appendingPathComponent(folder.name, isDirectory: true)
                guard !fm.fileExists(atPath: target.path) else {
                    throw GamesMoveError.copyFailed("YourGames/Saves already has a folder named “\(folder.name)”")
                }
                let steps = try GamesMover.transfer(folder.url, to: target)
                undo.append(steps.undo); commit.append(steps.commit)
                outcome.moved.append(folder.name)
            }
            for link in scan.links {
                let old = try fm.destinationOfSymbolicLink(atPath: link.link.path)
                try replaceLink(link.link, pointingAt: scan.destination)
                undo.append { try? replaceLink(link.link, pointingAtPath: old) }
                outcome.relinked += 1
            }
        } catch {
            rollback()
            throw error
        }
        for step in commit { step() }
        // A copy whose original couldn't be deleted leaves it behind; say so.
        for folder in selected where fm.fileExists(atPath: folder.url.path) { outcome.leftovers.append(folder.url) }
        return outcome
    }

    static func replaceLink(_ link: URL, pointingAt target: URL) throws { try replaceLink(link, pointingAtPath: target.path) }

    /// Replaces the link in one step, so a game never sees a missing `Documents`.
    static func replaceLink(_ link: URL, pointingAtPath target: String) throws {
        let fm = FileManager.default
        let temp = link.deletingLastPathComponent().appendingPathComponent(".\(link.lastPathComponent).mapc-new")
        try? fm.removeItem(at: temp)
        try fm.createSymbolicLink(atPath: temp.path, withDestinationPath: target)
        guard rename(temp.path, link.path) == 0 else {
            try? fm.removeItem(at: temp)
            throw GamesMoveError.copyFailed("couldn't point Documents at the new folder (\(String(cString: strerror(errno))))")
        }
    }
}
