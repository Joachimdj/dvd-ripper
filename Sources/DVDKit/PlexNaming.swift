import Foundation

/// Plex's movie layout: `Movies/Title (Year)/Title (Year).mkv`. Further titles ripped from the same disc go in an
/// `Other` subfolder of that movie folder, one of the extras folders Plex recognises.
public struct PlexNaming: Equatable {
    public var title: String
    public var year: Int?

    public init(title: String, year: Int? = nil) {
        self.title = title
        self.year = year
    }

    public static let libraryFolderName = "Movies"
    public static let extrasFolderName = "Other"

    /// "Title (Year)", or just the title when no year is known.
    public var movieName: String {
        let name = Self.clean(title)
        guard let year else { return name }
        return "\(name) (\(year))"
    }

    public var isUsable: Bool { !Self.clean(title).isEmpty }

    /// The library folder: the chosen folder itself if it is already called "Movies", otherwise a "Movies" folder inside it.
    public static func libraryFolder(in root: URL) -> URL {
        root.lastPathComponent.caseInsensitiveCompare(libraryFolderName) == .orderedSame
            ? root : root.appendingPathComponent(libraryFolderName, isDirectory: true)
    }

    public func movieFolder(in root: URL) -> URL {
        Self.libraryFolder(in: root).appendingPathComponent(movieName, isDirectory: true)
    }

    public func extrasFolder(in root: URL) -> URL {
        movieFolder(in: root).appendingPathComponent(Self.extrasFolderName, isDirectory: true)
    }

    /// The path as shown to the user, relative to the folder that contains "Movies".
    public func examplePath(fileExtension: String) -> String {
        "\(Self.libraryFolderName)/\(movieName)/\(movieName).\(fileExtension)"
    }

    // MARK: Year

    public enum YearEntry: Equatable {
        case none
        case year(Int)
        case invalid
    }

    /// An empty field is fine; otherwise four digits within the range of films.
    public static func parseYear(_ text: String) -> YearEntry {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return .none }
        let latest = Calendar.current.component(.year, from: Date()) + 2
        guard trimmed.count == 4, let year = Int(trimmed), (1888...latest).contains(year) else { return .invalid }
        return .year(year)
    }

    // MARK: Names

    /// Makes text safe as a file or folder name the way Plex users usually do: a colon becomes a dash
    /// ("Star Wars: A New Hope" is "Star Wars - A New Hope"), slashes become dashes, characters that
    /// file systems or Plex dislike are dropped, and spacing is tidied.
    public static func clean(_ text: String) -> String {
        var s = text.replacingOccurrences(of: ":", with: " -")
        s = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-")
        s.removeAll { "*?\"<>|".contains($0) }
        s = String(String.UnicodeScalarView(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
        s = s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        let edge = CharacterSet(charactersIn: ". ")
        s = s.trimmingCharacters(in: edge)
        if s.count > 120 { s = String(s.prefix(120)).trimmingCharacters(in: edge) }
        return s
    }

    /// A starting point for the title field from a volume name: "MR_AND_MRS_SMITH" becomes "Mr And Mrs Smith".
    public static func suggestedTitle(fromDiscName name: String) -> String {
        var s = name.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: " ")
        s = s.components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
        let letters = s.filter(\.isLetter)
        if !letters.isEmpty, letters == letters.uppercased() { s = s.capitalized }
        return clean(s)
    }
}
