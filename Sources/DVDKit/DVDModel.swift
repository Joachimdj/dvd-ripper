import Foundation

public enum DVDError: LocalizedError {
    case notADVD(String)
    case badIFO(String)
    case copyProtected
    /// macOS does not let this app read the disc's files (the privacy permission for removable volumes was refused or never
    /// answered). Without this case the disc just looks empty: "no VIDEO_TS" or no disc in the list at all.
    case accessDenied(String)
    /// A Blu-ray that cannot be read yet or at all (encrypted, BD+, Ultra HD); the text says why and what to do.
    case discLocked(String)
    /// The drive could not read a part of the disc (damage, dirt, or areas made unreadable on purpose).
    case unreadable(String)
    /// A rip met more unreadable sectors than the Skip setting allows. `places` lists the ones found so far. A rip that had
    /// got far enough keeps what it read (see `RipResult.stoppedEarly`); one that stopped near the start fails with this.
    case tooDamaged(limit: Int, places: String, titleSet: Int)
    case ffmpegMissing
    case ffmpegFailed(String)
    case cancelled
    case message(String)

    public var errorDescription: String? {
        switch self {
        case .notADVD(let why):
            return "Not a DVD or Blu-ray: \(why)"
        case .badIFO(let file):
            return "The DVD structure file \(file) is damaged or unsupported."
        case .copyProtected:
            return "This disc is copy-protected (CSS-scrambled) and could not be unlocked. DVD Ripper unscrambles discs with the libdvdread and libdvdcss libraries; install them with “brew install libdvdread libdvdcss”, or check that the disc is clean and the drive connected."
        case .accessDenied(let name):
            return "macOS is not letting DVD Ripper read “\(name)”: the app has not been given permission to open its files."
        case .discLocked(let message):
            return message
        case .tooDamaged:
            return "\(damageFacts), so it is too damaged to copy cleanly. Wipe the disc, try another drive, or allow more skipped sectors (the Skip setting); each one costs the drive minutes of retrying."
        case .unreadable(let where_):
            return "The drive could not read \(where_). It retried for a long while and gave up, so that part of the disc is unreadable: it may be dirty or scratched, or have a part made unreadable on purpose."
        case .ffmpegMissing:
            return "ffmpeg was not found. Install it with “brew install ffmpeg”, or choose its location in Preferences."
        case .ffmpegFailed(let tail):
            return "ffmpeg failed:\n\(tail)"
        case .cancelled:
            return "Cancelled."
        case .message(let text):
            return text
        }
    }
}

extension DVDError {
    /// For `.tooDamaged`: what was found, without the advice ("The disc has more than 10 unreadable sectors in this title (...)").
    public var damageFacts: String {
        guard case .tooDamaged(let limit, let places, let titleSet) = self else { return errorDescription ?? "" }
        return "The disc has more than \(limit) unreadable sectors in this title (unreadable so far: sectors \(places) of title set \(titleSet))"
    }

    /// What the user can try, in plain words (empty when there is nothing useful to add).
    public var advice: [String] {
        switch self {
        case .tooDamaged:
            return ["Wipe the disc clean with a soft cloth, from the centre outwards, and rip it again.",
                    "If the damage is at the end (the end credits, say), open Edit and set the end of the title before it.",
                    "Raise the limit under Preferences ▸ Damaged DVDs; each unreadable sector costs the drive minutes of retrying.",
                    "Try another drive."]
        case .copyProtected:
            return ["If libdvdread and libdvdcss are not installed, run “brew install libdvdread libdvdcss” in Terminal and press Check again.",
                    "Wipe the disc clean with a soft cloth, from the centre outwards: a dirty disc cannot be unlocked.",
                    "Try another drive."]
        case .unreadable:
            return ["Wipe the disc clean with a soft cloth, from the centre outwards, and try again.",
                    "Try another drive: drives differ a lot in how well they read damaged discs.",
                    "To go on without the unreadable parts, raise “Skip up to … unreadable sectors” in Preferences (or use --skip with dvdtool). The rip then leaves them out and lists where; each one costs the drive minutes of retrying."]
        case .accessDenied:
            return ["Answer “Allow” in the macOS dialog about removable volumes (it can be hidden behind other windows).",
                    "Or open System Settings ▸ Privacy & Security ▸ Files & Folders, and switch on Removable Volumes for DVD Ripper. Then press Check again.",
                    "If DVD Ripper is not in that list, run “tccutil reset SystemPolicyRemovableVolumes local.dvdripper.app” in Terminal and open the app again."]
        case .discLocked:
            return ["The banner at the top of the window says what is missing."]
        case .ffmpegMissing:
            return ["Install ffmpeg with “brew install ffmpeg” (or choose it in Preferences), then try again."]
        case .ffmpegFailed:
            return ["Try another output format, or press “Reset to defaults” in the settings (gear button).",
                    "If it keeps failing, copy the details below: they show what ffmpeg said."]
        case .notADVD:
            return ["Choose a DVD or Blu-ray, a folder that contains VIDEO_TS or BDMV, or an ISO image."]
        case .badIFO:
            return ["The disc's structure files are damaged. Clean the disc and load it again, or try another copy."]
        case .cancelled:
            return []
        case .message(let text):
            if text.contains("unreadable sectors") {
                return ["Raise the limit under Preferences ▸ Damaged DVDs, or clean the disc and try another drive."]
            }
            if text.contains("trim range") { return ["Open Edit and set the start before the end."] }
            if text.contains("Plex") { return ["Fill in the movie title next to “Name for Plex”."] }
            return []
        }
    }

    /// The raw text behind the message, for copying into a bug report (ffmpeg's last lines).
    public var technicalDetail: String? {
        if case .ffmpegFailed(let tail) = self { return tail }
        return nil
    }
}

public struct DVDAudioStream: Identifiable, Hashable {
    public var id: Int { streamID }
    public let index: Int
    /// Stream id as ffmpeg reports it for the program stream (0x80 = first AC-3, 0x1C0 = first MPEG audio ...).
    public let streamID: Int
    public let codec: String
    public let channels: Int
    public let language: String?
    public let purpose: Purpose
    /// Replaces the channel count in labels when the disc only says "stereo" or "surround" (Blu-ray).
    public var layoutLabel: String? = nil

    public enum Purpose: Hashable {
        case normal, commentary, descriptive
    }

    public var languageName: String { DVDLanguage.name(language) }
    public var purposeNote: String {
        switch purpose {
        case .normal: return ""
        case .commentary: return " · Commentary"
        case .descriptive: return " · Audio description"
        }
    }
    public var channelLayout: String {
        if let layoutLabel { return layoutLabel }
        switch channels {
        case 1: return "Mono"
        case 2: return "Stereo"
        case 6: return "5.1"
        case 8: return "7.1"
        default: return "\(channels) ch"
        }
    }
    public var label: String { "\(index + 1). \(languageName) · \(codec) \(channelLayout)\(purposeNote)" }
}

public struct DVDSubtitleStream: Identifiable, Hashable {
    public var id: Int { streamID }
    public let index: Int
    public let streamID: Int
    public let language: String?
    public let kind: Kind

    public enum Kind: Hashable {
        case normal, forced, captions, commentary
    }

    public var languageName: String { DVDLanguage.name(language) }
    public var kindNote: String {
        switch kind {
        case .normal: return ""
        case .forced: return " (forced)"
        case .captions: return " (captions)"
        case .commentary: return " (commentary)"
        }
    }
    public var label: String { "\(index + 1). \(languageName)\(kindNote)" }
}

public enum DVDLanguage {
    /// Matroska and Plex want three-letter codes; DVDs only carry two letters, Blu-rays three (kept when no two-letter form exists).
    public static func alpha3(_ code: String?) -> String? {
        guard let code else { return nil }
        if code.count == 3 { return bibliographic[code] ?? code }
        guard code.count == 2 else { return nil }
        guard let three = Locale.LanguageCode(code).identifier(.alpha3), three.count == 3 else { return nil }
        return three
    }

    /// ISO 639-2 has two three-letter forms for some languages; Blu-rays use either.
    private static let bibliographic: [String: String] = [
        "ger": "deu", "fre": "fra", "dut": "nld", "chi": "zho", "cze": "ces", "gre": "ell", "ice": "isl", "mac": "mkd",
        "may": "msa", "mao": "mri", "per": "fas", "rum": "ron", "slo": "slk", "tib": "bod", "wel": "cym", "arm": "hye",
        "baq": "eus", "bur": "mya", "geo": "kat", "alb": "sqi",
    ]

    /// A disc's language code in the form the app uses everywhere: two letters when the language has them,
    /// else the three letters; nil when the disc does not say ("und", "zxx", blank).
    public static func normalize(_ code: String?) -> String? {
        guard var code = code?.lowercased(), !code.isEmpty else { return nil }
        if code == "und" || code == "zxx" || code == "mis" || code == "mul" { return nil }
        if code.count == 3 {
            code = bibliographic[code] ?? code
            if let two = Locale.LanguageCode(code).identifier(.alpha2), two.count == 2 { return two }
        }
        return code
    }

    public static func name(_ code: String?) -> String {
        guard let code, let name = Locale.current.localizedString(forLanguageCode: code) else { return "Unknown" }
        return name.prefix(1).uppercased() + name.dropFirst()
    }
}

/// A sector the drive could not read and that was left out of a rip.
public struct SkippedSector: Hashable {
    public let titleSet: Int
    public let sector: Int
    /// Where it lies in the finished file, in seconds (an estimate: the cell's time is spread evenly over its sectors).
    public let seconds: TimeInterval
}

/// A rip that ended before the end of the film because the disc had more unreadable sectors than the Skip setting allows. What
/// was read up to then was kept (finished as a proper file), and the file is marked incomplete.
public struct StoppedEarly {
    public let error: DVDError
    /// How far into the film the file reaches, in seconds (an estimate: a cell's time is spread evenly over its sectors).
    public let seconds: TimeInterval
    /// The length the file would have had.
    public let total: TimeInterval
}

/// What a rip produced: the file, and the unreadable sectors that were skipped to get it (none for a clean disc).
public struct RipResult {
    public let url: URL
    public let skipped: [SkippedSector]
    /// Unreadable sectors that lay in gaps between the disc's video blocks and were never read: not part of the film.
    public var passedOver = 0
    /// Set when the rip stopped before the end of the film (too many unreadable sectors) and the file holds only the start.
    public var stoppedEarly: StoppedEarly?

    /// A line for the summary when gaps were passed over (not a warning: nothing is missing from the film).
    public var passedOverNote: String? {
        passedOver > 0 ? "\(passedOver) sectors that the disc's own navigation data marks as not part of the film (between video blocks, or after a cell's last block) were passed over unread." : nil
    }

    /// A plain-language account of the damage, nil when nothing was skipped. Neighbouring sectors are listed as one spot.
    public var warning: String? {
        var parts: [String] = []
        if let early = stoppedEarly {
            parts.append("Incomplete: the rip stopped at about \(formatDuration(early.seconds)) of \(formatDuration(early.total)). \(early.error.damageFacts). The file holds the film up to there; the rest is missing.")
        }
        if stoppedEarly != nil {
            // The places are already told above (and the estimate of a sector's time is cruder than the file's own length).
            if !skipped.isEmpty {
                let n = skipped.count
                parts.append("\(n) unreadable sector\(n == 1 ? "" : "s") (\(n * 2) KB) \(n == 1 ? "was" : "were") left out on the way: expect a short glitch in picture or sound at each; the rest up to the end of the file is intact.")
            }
        } else if let skips = skippedWarning {
            parts.append(skips)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private var skippedWarning: String? {
        guard !skipped.isEmpty else { return nil }
        var spots: [(first: Int, last: Int, seconds: TimeInterval)] = []
        for item in skipped.sorted(by: { $0.seconds < $1.seconds || ($0.seconds == $1.seconds && $0.sector < $1.sector) }) {
            if let last = spots.last, item.sector == last.last + 1 {
                spots[spots.count - 1].last = item.sector
            } else {
                spots.append((item.sector, item.sector, item.seconds))
            }
        }
        let list = spots.prefix(10).map { spot -> String in
            let where_ = spot.first == spot.last ? "sector \(spot.first)" : "sectors \(spot.first) to \(spot.last)"
            return "about \(formatDuration(spot.seconds)) (\(where_))"
        }.joined(separator: "; ") + (spots.count > 10 ? "; and \(spots.count - 10) more" : "")
        return "\(skipped.count) unreadable sector\(skipped.count == 1 ? "" : "s") (\(skipped.count * 2) KB) of the disc \(skipped.count == 1 ? "was" : "were") left out. Places in the file: \(list). Expect a short glitch in picture or sound at each; the rest is intact."
    }
}

public struct DVDChapter: Hashable {
    public let number: Int
    public let start: TimeInterval
}

/// One playable cell of a title. Sectors are relative to the start of the title set's VOB files.
public struct DVDCell: Hashable {
    public let number: Int
    public let firstSector: Int
    public let lastSector: Int
    /// Position of the cell inside the title (angle duplicates are not counted).
    public let start: TimeInterval
    public let duration: TimeInterval
}

public struct DVDTitle: Identifiable, Hashable {
    public let number: Int
    public let vts: Int
    public let ttn: Int
    public let angles: Int
    public let duration: TimeInterval
    public let chapters: [DVDChapter]
    public let cells: [DVDCell]
    public let audio: [DVDAudioStream]
    public let subtitles: [DVDSubtitleStream]
    public let aspect: String
    public let isPAL: Bool
    /// The 16-colour palette (0x00YYCrCb) that subtitles pick their colours from.
    public let palette: [UInt32]
    /// Set when this is a Blu-ray playlist (the DVD-only fields above are then empty or neutral).
    public var bluray: BluRayTitleInfo? = nil

    public var id: Int { number }
    public var name: String { bluray.map { String(format: "Playlist %05d", $0.playlist) } ?? String(format: "Title %02d", number) }
    public var details: String {
        var parts = [formatDuration(duration)]
        if !chapters.isEmpty { parts.append("\(chapters.count) chapters") }
        if let bluray {
            if let video = bluray.video { parts.append(video.label) }
            if bluray.items.count > 1 { parts.append("\(bluray.items.count) clips") }
            return parts.joined(separator: " · ")
        }
        parts.append(aspect)
        parts.append(isPAL ? "PAL" : "NTSC")
        return parts.joined(separator: " · ")
    }
}

public enum DiscKind {
    case dvd, bluray
}

/// Why an encrypted Blu-ray cannot be read yet.
public enum BluRayLock: Equatable {
    /// libaacs is not installed.
    case libraryMissing
    /// libaacs is installed but found no KEYDB.cfg.
    case keyDatabaseMissing
    /// The key file has nothing usable for this disc.
    case keyNotFound(discID: String?)
    case failed(String)
}

/// How the data of a disc can be read.
public enum DiscAccess: Equatable {
    /// The files are readable as they are.
    case direct
    /// The disc is encrypted (CSS on a DVD, AACS on a Blu-ray) and is read through the library that unlocks it.
    case unlocked
    /// DVD: scrambled and can't be read: the libraries are missing, or they could not unlock this disc.
    case locked(libraryInstalled: Bool)
    /// Blu-ray: encrypted with AACS and the library or the keys are missing.
    case needsKeys(BluRayLock)
    /// A protection that is not supported at all (Ultra HD / AACS 2, BD+); the text explains.
    case unsupported(String)
}

public final class DVDDisc {
    public let kind: DiscKind
    public let name: String
    /// The VIDEO_TS folder of a DVD; the BDMV folder of a Blu-ray.
    public let videoTS: URL
    public let titles: [DVDTitle]
    /// Set when the disc came from an ISO that this app mounted; detached again on close().
    public let mountPoint: URL?
    public let access: DiscAccess
    let reader: DVDReader?
    let bluray: BluRayDisc?
    /// The disc's root is a mounted volume (a disc in a drive, or an image mounted by this app), not just a folder.
    public let isVolume: Bool

    public var isProtected: Bool {
        switch access {
        case .direct, .unlocked: return false
        case .locked, .needsKeys, .unsupported: return true
        }
    }

    /// The error to report for a disc that can't be read.
    public var lockedError: DVDError {
        switch access {
        case .needsKeys(let lock): return .discLocked(BluRayKeys.message(for: lock))
        case .unsupported(let text): return .discLocked(text)
        default: return .copyProtected
        }
    }

    /// How long the drive has been answering one request, when it is taking long (a damaged spot it keeps retrying).
    public var driveBusySeconds: TimeInterval? { reader?.secondsBusy }

    /// Blu-ray playlists that were left out of the list, and why.
    public var hiddenPlaylists: [BluRayHiddenPlaylist] { bluray?.hidden ?? [] }
    /// The disc ID that KEYDB.cfg files its keys under (Blu-ray).
    public var discID: String? { bluray?.discID }

    public var root: URL { videoTS.deletingLastPathComponent() }
    public var isPAL: Bool { titles.first?.isPAL ?? false }
    public var mainTitle: DVDTitle? { titles.max(by: { $0.duration < $1.duration }) }

    init(name: String, videoTS: URL, titles: [DVDTitle], mountPoint: URL?, access: DiscAccess, reader: DVDReader?,
         kind: DiscKind = .dvd, bluray: BluRayDisc? = nil, isVolume: Bool = false) {
        self.isVolume = isVolume
        self.kind = kind
        self.name = name
        self.videoTS = videoTS
        self.titles = titles
        self.mountPoint = mountPoint
        self.access = access
        self.reader = reader
        self.bluray = bluray
    }

    func titleReader(for title: DVDTitle) throws -> TitleSource {
        if let bluray { return try BluRayTitleReader(title: title, disc: bluray) }
        return try TitleReader(title: title, videoTS: videoTS, reader: reader)
    }

    /// Lets go of the drive: closes libdvdread / libdvdcss and any open files. macOS will not eject a disc, or unmount an
    /// image, while a program holds it open. Reading after this reopens what is needed (DVD); Blu-ray decryption is not
    /// reopened, so call this only when finished with the disc.
    public func releaseDevice() {
        reader?.release()
        bluray?.release()
    }

    public func close() {
        releaseDevice()
        if let mountPoint { DiscSource.unmount(mountPoint) }
    }

    deinit { close() }
}

public func formatDuration(_ t: TimeInterval) -> String {
    let total = Int(t.rounded())
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}
