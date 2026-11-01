import Foundation

extension OutputProfile {
    public static let all: [OutputProfile] = video + audio + devices + disc + bluray

    public static func named(_ id: String) -> OutputProfile? { all.first { $0.id == id } }
    public static func inGroup(_ group: ProfileGroup) -> [OutputProfile] { all.filter { $0.group == group } }

    private static func make(_ id: String, _ name: String, _ group: ProfileGroup, _ container: Container,
                             extra: [String] = [], _ configure: (inout EncodeSettings) -> Void = { _ in }) -> OutputProfile {
        var settings = EncodeSettings()
        configure(&settings)
        return OutputProfile(id: id, name: name, group: group, container: container, settings: settings, extraVideoArgs: extra)
    }

    private static let video: [OutputProfile] = [
        make("mp4-h264", "MP4 · H.264", .video, .mp4) { _ in },
        make("mp4-hevc", "MP4 · H.265 (HEVC)", .video, .mp4) { $0.videoCodec = .hevc },
        make("mkv-h264", "MKV · H.264", .video, .mkv) { _ in },
        make("mkv-hevc", "MKV · H.265 (HEVC)", .video, .mkv) { $0.videoCodec = .hevc },
        make("mkv-copy", "MKV · Original quality (fast, no re-encode)", .video, .mkv) {
            $0.videoCodec = .copy; $0.audioCodec = .copy
        },
        make("mov-h264", "MOV · H.264", .video, .mov) { _ in },
        make("avi-mpeg4", "AVI · MPEG-4 + MP3", .video, .avi, extra: ["-vtag", "XVID"]) {
            $0.videoCodec = .mpeg4; $0.audioCodec = .mp3
        },
        make("divx", "DivX · AVI", .video, .avi, extra: ["-vtag", "DX50"]) {
            $0.videoCodec = .mpeg4; $0.audioCodec = .mp3
        },
        make("webm-vp9", "WebM · VP9 + Opus", .video, .webm) { $0.videoCodec = .vp9; $0.audioCodec = .opus; $0.audioBitrate = 128 },
        make("flv-h264", "FLV · H.264", .video, .flv) { _ in },
        make("mpeg-mpeg2", "MPEG · MPEG-2", .video, .mpeg) {
            $0.videoCodec = .mpeg2; $0.useBitrate = true; $0.videoBitrate = 5000; $0.audioCodec = .mp2; $0.audioBitrate = 224
        },
        make("wmv", "WMV", .video, .wmv) {
            $0.videoCodec = .wmv2; $0.useBitrate = true; $0.videoBitrate = 2000; $0.audioCodec = .wma
        },
        make("asf", "ASF", .video, .asf) {
            $0.videoCodec = .wmv2; $0.useBitrate = true; $0.videoBitrate = 2000; $0.audioCodec = .wma
        },
        make("3gp", "3GP", .video, .threeGP) {
            $0.videoCodec = .mpeg4; $0.resolution = .custom(320, 240); $0.audioBitrate = 96; $0.sampleRate = 44100
        },
        make("vob-dvd", "VOB · DVD-compliant MPEG-2", .video, .vob) {
            $0.videoCodec = .mpeg2; $0.audioCodec = .ac3; $0.audioBitrate = 384; $0.useBitrate = true; $0.videoBitrate = 6000
        },
    ]

    private static let audio: [OutputProfile] = [
        make("mp3", "MP3", .audio, .mp3) { $0.audioCodec = .mp3 },
        make("m4a", "M4A (AAC)", .audio, .m4a) { _ in },
        make("wav", "WAV (lossless)", .audio, .wav) { $0.audioCodec = .pcm },
        make("ogg", "OGG (Vorbis)", .audio, .ogg) { $0.audioCodec = .vorbis; $0.audioBitrate = 160 },
        make("wma", "WMA", .audio, .wma) { $0.audioCodec = .wma },
        make("ac3", "AC-3", .audio, .ac3) { $0.audioCodec = .ac3; $0.audioBitrate = 384; $0.channels = nil },
        make("flac", "FLAC (lossless)", .audio, .flac) { $0.audioCodec = .flac },
    ]

    private static func device(_ id: String, _ name: String, height: Int, profile: String = "high", level: String = "4.1",
                               audioBitrate: Int = 160) -> OutputProfile {
        make(id, name, .device, .mp4, extra: ["-profile:v", profile, "-level", level]) {
            $0.resolution = .maxHeight(height)
            $0.audioBitrate = audioBitrate
        }
    }

    private static let devices: [OutputProfile] = [
        device("iphone", "iPhone", height: 1080),
        device("ipad", "iPad", height: 1080),
        device("ipod", "iPod", height: 480, profile: "baseline", level: "3.0", audioBitrate: 128),
        device("appletv", "Apple TV", height: 1080),
        device("galaxy-tab", "Samsung Galaxy Tab", height: 720, level: "4.0"),
        device("android", "Android phone", height: 720, level: "4.0"),
        device("nexus", "Google Nexus", height: 720, level: "4.0"),
        device("htc", "HTC", height: 720, level: "4.0"),
        device("lumia", "Nokia Lumia", height: 720, level: "4.0"),
        device("xoom", "Motorola Xoom", height: 720, level: "4.0"),
        device("surface", "Microsoft Surface", height: 1080),
        device("windows-phone", "Windows Phone", height: 480, profile: "main", level: "3.1"),
    ]

    private static let disc: [OutputProfile] = [
        make("dvd-iso", "DVD ISO image", .disc, .iso),
        make("dvd-folder", "DVD folder (VIDEO_TS)", .disc, .folder),
    ]

    /// Blu-ray sources are 1080p with surround sound, so these keep the picture size and the channel layout, and the
    /// lossless "Original" format comes first. Encoding 1080p takes many times longer than a DVD: hardware encoding
    /// (VideoToolbox) is several times faster than software, for somewhat larger files.
    private static let bluray: [OutputProfile] = [
        make("bd-mkv-copy", "MKV · Original, no re-encode (fastest, biggest)", .bluray, .mkv) {
            $0.videoCodec = .copy; $0.audioCodec = .copy
        },
        make("bd-mkv-h264", "MKV · H.264 1080p, AC-3 surround", .bluray, .mkv) {
            $0.crf = 19; $0.audioCodec = .ac3; $0.audioBitrate = 640; $0.channels = nil
        },
        make("bd-mkv-h264-hw", "MKV · H.264 1080p, hardware (fast)", .bluray, .mkv) {
            $0.crf = 19; $0.hardwareAcceleration = true; $0.audioCodec = .ac3; $0.audioBitrate = 640; $0.channels = nil
        },
        make("bd-mkv-hevc", "MKV · H.265 1080p, AC-3 surround (slow, smaller)", .bluray, .mkv) {
            $0.videoCodec = .hevc; $0.crf = 19; $0.audioCodec = .ac3; $0.audioBitrate = 640; $0.channels = nil
        },
        make("bd-mkv-hevc-hw", "MKV · H.265 1080p, hardware (fast)", .bluray, .mkv) {
            $0.videoCodec = .hevc; $0.hardwareAcceleration = true; $0.audioCodec = .ac3; $0.audioBitrate = 640; $0.channels = nil
        },
        make("bd-mp4-h264", "MP4 · H.264 1080p, AAC surround", .bluray, .mp4) {
            $0.crf = 19; $0.audioBitrate = 384; $0.channels = nil
        },
        make("bd-iso", "Blu-ray ISO image (unprotected discs)", .bluray, .iso),
        make("bd-folder", "Blu-ray folder (BDMV, unprotected discs)", .bluray, .folder),
    ]
}
