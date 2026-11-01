import Foundation

// Blu-ray discs are described by playlists (BDMV/PLAYLIST/*.mpls) that play stretches of clips
// (BDMV/STREAM/*.m2ts, described by BDMV/CLIPINF/*.clpi). A playlist is what DVD Ripper lists as a "title".
// These types are what the parser (BluRayParser) finds and the reader (BluRayReader) plays.

/// One play item of a playlist: a stretch of one clip.
public struct BluRayItem: Hashable {
    /// Clip number: "00001" is STREAM/00001.m2ts with CLIPINF/00001.clpi.
    public let clip: String
    /// Start and end of the stretch in the clip's own time, in 45 kHz ticks.
    public let inTime: Int64
    public let outTime: Int64
    /// 1 = a clean break from the previous item; 5 and 6 = a seamless join.
    public let connection: Int
    /// Where the item begins in the playlist, in seconds.
    public let start: TimeInterval

    public var duration: TimeInterval { Double(outTime - inTime) / 45_000 }
}

public struct BluRayVideoInfo: Hashable {
    public let codec: String
    public let height: Int
    public let interlaced: Bool
    public let frameRate: Double

    public var label: String {
        var text = "\(height)\(interlaced ? "i" : "p") \(codec)"
        if frameRate > 0 { text += String(format: " · %g fps", (frameRate * 1000).rounded() / 1000) }
        return text
    }
}

public struct BluRayTitleInfo: Hashable {
    /// The playlist number: 800 is PLAYLIST/00800.mpls.
    public let playlist: Int
    public let items: [BluRayItem]
    public let video: BluRayVideoInfo?
    /// Transport stream id (PID) of the picture, which tells ffmpeg's stream list apart.
    public let videoPID: Int
}

/// What is known about one clip from its CLPI file (internal: the reader needs it, the app does not).
struct BluRayClip {
    struct Entry: Hashable {
        /// Presentation time of a keyframe at 90 kHz, as the clip-info file stores it: the lowest 9 bits are missing,
        /// so the picture's real time lies up to 511 ticks later.
        let pts: Int64
        /// Source packet number (192-byte packets) where the keyframe begins.
        let spn: Int
    }
    struct Stream: Hashable {
        let pid: Int
        let coding: Int
        let language: String?
        let formatCode: Int
        let rateCode: Int
        let aspectCode: Int
    }
    let name: String
    let url: URL
    let packets: Int
    /// Presentation start and end of the clip at 45 kHz.
    let start: Int64
    let end: Int64
    let pmtPID: Int
    let streams: [Stream]
    let entries: [Entry]
}

/// A hidden playlist and why (for `dvdtool scan --all`).
public struct BluRayHiddenPlaylist: Hashable {
    public let playlist: Int
    public let seconds: TimeInterval
    public let reason: String
}
