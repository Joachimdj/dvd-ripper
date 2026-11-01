import Foundation

public enum VideoCodec: String, CaseIterable, Identifiable, Hashable {
    case h264 = "H.264"
    case hevc = "H.265 (HEVC)"
    case vp9 = "VP9"
    case mpeg4 = "MPEG-4"
    case mpeg2 = "MPEG-2"
    case wmv2 = "WMV 8"
    case copy = "Copy original"
    public var id: String { rawValue }
}

public enum AudioCodec: String, CaseIterable, Identifiable, Hashable {
    case aac = "AAC"
    case mp3 = "MP3"
    case ac3 = "AC-3"
    case vorbis = "Vorbis"
    case opus = "Opus"
    case wma = "WMA"
    case pcm = "PCM (WAV)"
    case flac = "FLAC"
    case mp2 = "MP2"
    case copy = "Copy original"
    public var id: String { rawValue }
    public var isLossless: Bool { self == .pcm || self == .flac || self == .copy }
}

public enum Resolution: Hashable, Identifiable {
    case source
    case maxHeight(Int)
    case custom(Int, Int)

    public static let choices: [Resolution] = [.source, .maxHeight(1080), .maxHeight(720), .maxHeight(576),
                                               .maxHeight(480), .maxHeight(360), .maxHeight(240)]
    public var id: String { title }
    public var title: String {
        switch self {
        case .source: return "Same as source"
        case .maxHeight(let h): return "Up to \(h)p"
        case .custom(let w, let h): return "\(w)×\(h)"
        }
    }
}

public enum AspectChoice: String, CaseIterable, Identifiable, Hashable {
    case auto = "Same as source"
    case r4x3 = "4:3"
    case r16x9 = "16:9"
    case r16x10 = "16:10"
    public var id: String { rawValue }
    var expression: String? {
        switch self {
        case .auto: return nil
        case .r4x3: return "4/3"
        case .r16x9: return "16/9"
        case .r16x10: return "16/10"
        }
    }
}

public struct EncodeSettings: Hashable {
    public var videoCodec: VideoCodec = .h264
    /// Constant bitrate mode when true, constant quality otherwise.
    public var useBitrate = false
    public var videoBitrate = 2500
    /// Quality on the H.264 CRF scale (lower is better); mapped for the other encoders.
    public var crf = 21
    public var hardwareAcceleration = false
    public var resolution: Resolution = .source
    public var frameRate: Double?
    public var aspect: AspectChoice = .auto
    public var audioCodec: AudioCodec = .aac
    public var audioBitrate = 192
    public var sampleRate: Int?
    public var channels: Int? = 2

    public init() {}
}

public enum Container: String, Hashable {
    case mp4, mkv, mov, avi, webm, flv, mpeg, asf, wmv, threeGP, vob
    case mp3, wav, m4a, ogg, wma, ac3, flac
    case iso, folder

    public var fileExtension: String {
        switch self {
        case .threeGP: return "3gp"
        case .mpeg: return "mpg"
        case .folder: return ""
        default: return rawValue
        }
    }
    var muxer: String {
        switch self {
        case .mkv: return "matroska"
        case .asf, .wmv, .wma: return "asf"
        case .threeGP: return "3gp"
        case .vob: return "dvd"
        case .m4a: return "ipod"
        case .iso, .folder: return ""
        default: return rawValue
        }
    }
    public var isAudioOnly: Bool { [.mp3, .wav, .m4a, .ogg, .wma, .ac3, .flac].contains(self) }
    public var isDiscCopy: Bool { self == .iso || self == .folder }
    var supportsChapters: Bool { [.mp4, .mkv, .mov, .webm, .m4a].contains(self) }
    /// More than one audio track (different languages, commentary).
    public var supportsMultipleAudio: Bool { [.mp4, .mkv, .mov, .webm, .avi].contains(self) }
    /// DVD and Blu-ray subtitles are bitmaps; of the containers here only Matroska stores them (VobSub, PGS).
    public var supportsSubtitles: Bool { self == .mkv }
}

public enum ProfileGroup: String, CaseIterable, Identifiable {
    case video = "Video"
    case audio = "Audio"
    case device = "Devices"
    case disc = "DVD copy"
    case bluray = "Blu-ray"
    public var id: String { rawValue }

    /// Which groups make sense for a loaded disc, in menu order: Blu-ray formats keep 1080p and surround sound and come
    /// first for a Blu-ray; the DVD copy formats only apply to DVDs. With no disc loaded, everything is listed.
    public static func shown(for kind: DiscKind?) -> [ProfileGroup] {
        switch kind {
        case .bluray: return [.bluray, .video, .audio, .device]
        case .dvd: return [.video, .audio, .device, .disc]
        case nil: return [.video, .audio, .device, .disc, .bluray]
        }
    }
}

public struct OutputProfile: Identifiable, Hashable {
    public let id: String
    public let name: String
    public let group: ProfileGroup
    public let container: Container
    public var settings: EncodeSettings
    /// Extra encoder arguments such as H.264 profile/level or a fourcc tag.
    var extraVideoArgs: [String] = []

    public var fileExtension: String { container.fileExtension }
}

// MARK: Editing

public struct CropMargins: Hashable {
    public var left = 0, top = 0, right = 0, bottom = 0
    public init(left: Int = 0, top: Int = 0, right: Int = 0, bottom: Int = 0) {
        self.left = left; self.top = top; self.right = right; self.bottom = bottom
    }
    public var isEmpty: Bool { left == 0 && top == 0 && right == 0 && bottom == 0 }
}

public enum Rotation: Int, CaseIterable, Identifiable, Hashable {
    case none = 0, cw90 = 90, r180 = 180, ccw90 = 270
    public var id: Int { rawValue }
    public var title: String {
        switch self {
        case .none: return "None"
        case .cw90: return "90° clockwise"
        case .r180: return "180°"
        case .ccw90: return "90° counter-clockwise"
        }
    }
}

public enum WatermarkPosition: Int, CaseIterable, Identifiable, Hashable {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight
    public var id: Int { rawValue }
    var overlayX: String {
        switch rawValue % 3 { case 0: return "M"; case 1: return "(W-w)/2"; default: return "W-w-M" }
    }
    var overlayY: String {
        switch rawValue / 3 { case 0: return "M"; case 1: return "(H-h)/2"; default: return "H-h-M" }
    }
}

public struct Watermark: Hashable {
    public enum Kind: Hashable { case text, image }
    public var kind: Kind = .text
    public var text = ""
    public var fontSize = 36
    public var colorHex = "FFFFFF"
    public var imageURL: URL?
    /// Image width as a percentage of its original size.
    public var imageScale = 100
    public var opacity = 0.7
    public var position: WatermarkPosition = .bottomRight
    public var margin = 16
    public init() {}

    public var isActive: Bool {
        switch kind {
        case .text: return !text.trimmingCharacters(in: .whitespaces).isEmpty
        case .image: return imageURL != nil
        }
    }
}

public struct EditOptions: Hashable {
    public var trimStart: TimeInterval = 0
    public var trimEnd: TimeInterval?
    public var crop = CropMargins()
    public var rotation: Rotation = .none
    public var brightness = 0.0   // -1 … 1
    public var contrast = 1.0     // 0 … 2
    public var saturation = 1.0   // 0 … 3
    public var hue = 0.0          // degrees, -180 … 180
    public var deinterlace = true
    public var watermark = Watermark()
    public init() {}

    var hasColorChange: Bool { brightness != 0 || contrast != 1 || saturation != 1 }
    public var hasVideoChanges: Bool {
        !crop.isEmpty || rotation != .none || hasColorChange || hue != 0 || watermark.isActive
    }
}
