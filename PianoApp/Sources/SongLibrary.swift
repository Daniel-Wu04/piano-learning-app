import Foundation
import PianoCore

/// One song file found in the app bundle: either loaded, or the reason it could not be.
struct LibraryEntry: Identifiable, Sendable {
    /// The file name without `.json`.
    let id: String
    let title: String
    let artist: String
    /// Nil when the file failed to load; `errorText` then says why.
    let song: Song?
    let errorText: String?
    /// The sheet music files next to the song file, when both `<name>.musicxml` and
    /// `<name>.sheet.json` exist.
    let sheet: SheetFiles?

    var isPlayable: Bool { song != nil }
    var hasSheet: Bool { sheet != nil }
}

enum SongLibrary {
    /// Files ending like this belong to sheet music, not to the song list.
    static let sheetFileSuffix = ".sheet.json"

    /// Every `*.json` song in the bundle: the `songs` folder and the bundle's top level
    /// (where the demo lives). Sorted by title. A `*.sheet.json` file is sheet-music data that
    /// sits next to a song, not a song, so it is skipped.
    static func loadBundled(bundle: Bundle = .main) -> [LibraryEntry] {
        let urls = (bundle.urls(forResourcesWithExtension: "json", subdirectory: "songs") ?? [])
            + (bundle.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? [])
        var seen = Set<String>()
        var entries: [LibraryEntry] = []
        for url in urls {
            guard !url.lastPathComponent.hasSuffix(sheetFileSuffix) else { continue }
            let id = url.deletingPathExtension().lastPathComponent
            guard seen.insert(id).inserted else { continue }
            let sheet = sheetFiles(besideSongAt: url)
            do {
                entries.append(entry(id: id, data: try Data(contentsOf: url), sheet: sheet))
            } catch {
                entries.append(failure(id: id, error: error, sheet: sheet))
            }
        }
        return entries.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// The sheet files of the song file at `url` (`<name>.json`): `<name>.musicxml` and
    /// `<name>.sheet.json` in the same folder. Nil unless both exist.
    static func sheetFiles(besideSongAt url: URL) -> SheetFiles? {
        let folder = url.deletingLastPathComponent()
        let id = url.deletingPathExtension().lastPathComponent
        let musicXML = folder.appendingPathComponent("\(id).musicxml")
        let sheetJSON = folder.appendingPathComponent("\(id)\(sheetFileSuffix)")
        let files = FileManager.default
        guard files.fileExists(atPath: musicXML.path), files.fileExists(atPath: sheetJSON.path) else { return nil }
        return SheetFiles(songJSON: url, musicXML: musicXML, sheetJSON: sheetJSON)
    }

    /// The sheet files of a bundled song by its id (file name without `.json`), looked up where
    /// `loadBundled` finds songs: the `songs` folder first, then the bundle's top level.
    static func sheetFiles(forSongID id: String, bundle: Bundle = .main) -> SheetFiles? {
        guard let url = bundle.url(forResource: id, withExtension: "json", subdirectory: "songs")
            ?? bundle.url(forResource: id, withExtension: "json", subdirectory: nil) else { return nil }
        return sheetFiles(besideSongAt: url)
    }

    /// The entry for one file's contents; a file that does not load becomes a failed entry.
    static func entry(id: String, data: Data, sheet: SheetFiles? = nil) -> LibraryEntry {
        do {
            let song = try Song.load(from: data)
            return LibraryEntry(
                id: id,
                title: song.title.isEmpty ? id : song.title,
                artist: song.artist,
                song: song,
                errorText: nil,
                sheet: sheet
            )
        } catch {
            return failure(id: id, error: error, sheet: sheet)
        }
    }

    private static func failure(id: String, error: Error, sheet: SheetFiles? = nil) -> LibraryEntry {
        LibraryEntry(id: id, title: id, artist: "", song: nil, errorText: describe(error), sheet: sheet)
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case let error as SongError:
            return error.description
        case let DecodingError.dataCorrupted(context):
            return "Not valid JSON: \(context.debugDescription)"
        case let DecodingError.keyNotFound(key, _):
            return "Missing \"\(key.stringValue)\"."
        case let DecodingError.typeMismatch(_, context), let DecodingError.valueNotFound(_, context):
            return "Wrong value at \(path(context.codingPath)): \(context.debugDescription)"
        default:
            return error.localizedDescription
        }
    }

    private static func path(_ keys: [CodingKey]) -> String {
        keys.isEmpty ? "the top level" : keys.map(\.stringValue).joined(separator: " > ")
    }
}
