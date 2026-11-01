import Foundation

/// What ffprobe found in the first megabytes of a title.
public struct StreamInfo: Hashable {
    public enum Kind: String { case video, audio, subtitle, other }
    public let index: Int
    public let id: Int
    public let kind: Kind
    public let codec: String
    public let channels: Int
    public let width: Int
    public let height: Int
    public let sampleAspect: Double
    public let frameRate: Double
    public let startTime: Double
}

public struct StreamProbe: Hashable {
    public var streams: [StreamInfo]
    /// Start of the earliest stream: ffmpeg's output clock reads zero here.
    public var formatStart: Double = 0
    public var video: StreamInfo? { streams.first { $0.kind == .video } }
    /// How long after ffmpeg's zero the first picture appears. A trim has to skip this much extra, because
    /// audio packets usually reach the pipe before the first picture does.
    public var videoDelay: Double { max(0, (video?.startTime ?? formatStart) - formatStart) }
    public var audio: [StreamInfo] { streams.filter { $0.kind == .audio } }
    public var subtitles: [StreamInfo] { streams.filter { $0.kind == .subtitle } }
    /// Picture size with square pixels, as it would be displayed.
    public var displaySize: (width: Int, height: Int) {
        guard let v = video, v.width > 0 else { return (720, 480) }
        return (Int((Double(v.width) * v.sampleAspect / 2).rounded()) * 2, v.height)
    }
}

/// One audio track going into the output.
struct AudioMapping {
    var index: Int            // ffmpeg's stream index in the input
    var language: String?     // three-letter code
    var title: String?
    var isDefault: Bool
    var codec = ""            // what the stream is in the source (ffmpeg's name)
}

/// A picture subtitle track that ffmpeg copies as it is (Blu-ray PGS; DVD subtitles go another way).
struct SubtitleMapping {
    var index: Int
    var language: String?
    var isForced: Bool
}

struct BuildInput {
    var profile: OutputProfile
    var settings: EncodeSettings
    var edit: EditOptions
    var probe: StreamProbe
    var audio: [AudioMapping]
    var leadIn: TimeInterval
    var duration: TimeInterval
    var watermark: URL?
    var chapters: URL?
    var metadataTitle: String
    var isPAL: Bool
    var discAspect: String
    var output: URL
    var subtitles: [SubtitleMapping] = []
    var isBluRay = false
    /// Fill a hole in the sound (a skipped, unreadable sector) with silence: without it a re-encoded track simply closes
    /// the gap and everything after it plays early.
    var fillAudioGaps = false
}

enum CommandBuilder {
    // MARK: Full rip

    /// Options that go in front of `-i pipe:0`. A Blu-ray's data is always a transport stream; saying so skips format
    /// guessing. (The clips' time stamps are joined into one time line before ffmpeg sees them: see TransportTimeline.)
    static func inputArguments(isBluRay: Bool) -> [String] { formatArguments(isBluRay: isBluRay) }

    /// Just the input format, which ffprobe understands too.
    static func formatArguments(isBluRay: Bool) -> [String] { isBluRay ? ["-f", "mpegts"] : [] }

    static func ripArguments(_ b: BuildInput) -> [String] {
        let container = b.profile.container
        var a = ["-hide_banner", "-loglevel", "error", "-nostats", "-progress", "pipe:1", "-y",
                 "-fflags", "+genpts", "-probesize", "50M", "-analyzeduration", "50M"] + inputArguments(isBluRay: b.isBluRay)
            + ["-i", "pipe:0"]
        var next = 1
        var watermarkInput: Int?
        if let wm = b.watermark, !container.isAudioOnly, b.settings.videoCodec != .copy {
            a += ["-i", wm.path]
            watermarkInput = next
            next += 1
        }
        var chapterInput: Int?
        if let chapters = b.chapters, container.supportsChapters {
            a += ["-f", "ffmetadata", "-i", chapters.path]
            chapterInput = next
        }
        if b.leadIn > 0.02 { a += ["-ss", seconds(b.leadIn)] }
        a += ["-t", seconds(b.duration)]

        let videoIndex = b.probe.video?.index ?? 0
        if container.isAudioOnly {
            a += ["-vn"]
        } else if b.settings.videoCodec == .copy {
            a += ["-map", "0:\(videoIndex)", "-c:v", "copy"]
        } else {
            a += ["-filter_complex", videoGraph(b, watermarkInput: watermarkInput), "-map", "[vout]"]
            a += videoEncoderArguments(b)
        }
        if b.audio.isEmpty {
            a += ["-an"]
        } else {
            for track in b.audio { a += ["-map", "0:\(track.index)"] }
            a += audioEncoderArguments(b.settings, container: container)
            if b.fillAudioGaps, b.settings.audioCodec != .copy { a += ["-af", "aresample=async=1"] }
            // Matroska has no tag for Blu-ray LPCM; keep it lossless as FLAC.
            if b.settings.audioCodec == .copy {
                for (n, track) in b.audio.enumerated() where track.codec == "pcm_bluray" { a += ["-c:a:\(n)", "flac"] }
            }
            for (n, track) in b.audio.enumerated() {
                if let language = track.language { a += ["-metadata:s:a:\(n)", "language=\(language)"] }
                if let title = track.title { a += ["-metadata:s:a:\(n)", "title=\(title)"] }
                a += ["-disposition:a:\(n)", track.isDefault ? "default" : "0"]
            }
        }
        if b.subtitles.isEmpty {
            a += ["-sn"]
        } else {
            for track in b.subtitles { a += ["-map", "0:\(track.index)"] }
            a += ["-c:s", "copy"]
            for (n, track) in b.subtitles.enumerated() {
                if let language = track.language { a += ["-metadata:s:s:\(n)", "language=\(language)"] }
                a += ["-disposition:s:\(n)", track.isForced ? "forced" : "0"]
            }
        }
        a += ["-dn", "-metadata", "title=\(b.metadataTitle)"]
        if let chapterInput { a += ["-map_chapters", "\(chapterInput)"] } else { a += ["-map_chapters", "-1"] }
        if [.mp4, .mov, .m4a].contains(container) { a += ["-movflags", "+faststart"] }
        if container == .vob { a += ["-target", b.isPAL ? "pal-dvd" : "ntsc-dvd"] }
        a += ["-f", container.muxer, b.output.path]
        return a
    }

    // MARK: Single-frame preview

    /// One PNG frame. `edited == false` shows the plain picture (de-interlaced, square pixels);
    /// `true` applies crop, rotation, colour and watermark but not the output size.
    static func previewArguments(edit: EditOptions, probe: StreamProbe, leadIn: TimeInterval, edited: Bool,
                                 watermark: URL?, output: URL, isBluRay: Bool = false) -> [String] {
        var a = ["-hide_banner", "-loglevel", "error", "-y", "-fflags", "+genpts",
                 "-probesize", "20M", "-analyzeduration", "20M"] + inputArguments(isBluRay: isBluRay) + ["-i", "pipe:0"]
        var wmInput: Int?
        if edited, let watermark { a += ["-i", watermark.path]; wmInput = 1 }
        if leadIn > 0.02 { a += ["-ss", seconds(leadIn)] }
        var plain = edit
        if !edited { plain = EditOptions(); plain.deinterlace = edit.deinterlace }
        var settings = EncodeSettings()
        settings.resolution = .source
        let input = BuildInput(profile: OutputProfile.all[0], settings: settings, edit: plain, probe: probe, audio: [],
                               leadIn: 0, duration: 0, watermark: nil, chapters: nil, metadataTitle: "", isPAL: false,
                               discAspect: "4:3", output: output)
        a += ["-filter_complex", videoGraph(input, watermarkInput: wmInput, forPreview: true), "-map", "[vout]",
              "-frames:v", "1", "-c:v", "png", "-f", "image2", output.path]
        return a
    }

    // MARK: Filter graph

    static func videoGraph(_ b: BuildInput, watermarkInput: Int?, forPreview: Bool = false) -> String {
        let edit = b.edit
        let source = "[0:\(b.probe.video?.index ?? 0)]"
        let isDVD = b.profile.container == .vob && !forPreview

        var first: [String] = []
        if edit.deinterlace { first.append("bwdif=mode=send_frame:parity=auto:deint=interlaced") }
        if isDVD {
            first.append("scale=720:\(b.isPAL ? 576 : 480)")
            first.append("setdar=\(b.settings.aspect.expression ?? b.discAspect.replacingOccurrences(of: ":", with: "/"))")
        } else {
            if let ratio = b.settings.aspect.expression {
                first.append("scale=trunc(ih*\(ratio)/2)*2:ih")
            } else {
                first.append("scale=trunc(iw*sar/2)*2:ih")
            }
            first.append("setsar=1")
        }
        let c = edit.crop
        if !c.isEmpty { first.append("crop=iw-\(c.left + c.right):ih-\(c.top + c.bottom):\(c.left):\(c.top)") }
        switch edit.rotation {
        case .none: break
        case .cw90: first.append("transpose=1")
        case .ccw90: first.append("transpose=2")
        case .r180: first.append("hflip,vflip")
        }
        if edit.hasColorChange {
            first.append("eq=brightness=\(num(edit.brightness)):contrast=\(num(edit.contrast)):saturation=\(num(edit.saturation))")
        }
        if edit.hue != 0 { first.append("hue=h=\(num(edit.hue))") }

        var graph = "\(source)\(first.joined(separator: ","))[a]"
        var current = "[a]"
        if let input = watermarkInput {
            let w = edit.watermark
            var mark = ["format=rgba"]
            if w.kind == .image, w.imageScale != 100 { mark.append("scale=iw*\(w.imageScale)/100:-1") }
            if w.opacity < 1 { mark.append("colorchannelmixer=aa=\(num(w.opacity))") }
            let x = w.position.overlayX.replacingOccurrences(of: "M", with: "\(w.margin)")
            let y = w.position.overlayY.replacingOccurrences(of: "M", with: "\(w.margin)")
            graph += ";[\(input):v]\(mark.joined(separator: ","))[wm];[a][wm]overlay=x=\(x):y=\(y):format=auto[b]"
            current = "[b]"
        }

        var last: [String] = []
        if forPreview {
            last.append("format=rgb24")
        } else {
            if !isDVD {
                switch b.settings.resolution {
                case .source:
                    last.append("scale=trunc(iw/2)*2:trunc(ih/2)*2")
                case .maxHeight(let h):
                    last.append("scale=-2:'min(\(h),ih)'")
                case .custom(let w, let h):
                    last.append("scale=\(w):\(h):force_original_aspect_ratio=decrease")
                    last.append("pad=\(w):\(h):(ow-iw)/2:(oh-ih)/2")
                }
            }
            if let fps = b.settings.frameRate { last.append("fps=\(frameRate(fps))") }
            last.append("format=yuv420p")
        }
        return graph + ";\(current)\(last.joined(separator: ","))[vout]"
    }

    // MARK: Encoders

    static func videoEncoderArguments(_ b: BuildInput) -> [String] {
        let s = b.settings
        var args: [String]
        let bitrate = "\(s.videoBitrate)k"
        switch s.videoCodec {
        case .h264:
            if s.hardwareAcceleration {
                args = ["-c:v", "h264_videotoolbox", "-b:v", s.useBitrate ? bitrate : "\(hardwareBitrate(.h264, height: outputHeight(b)))k"]
            } else {
                args = ["-c:v", "libx264", "-preset", "medium"] + (s.useBitrate ? ["-b:v", bitrate] : ["-crf", "\(s.crf)"])
            }
        case .hevc:
            if s.hardwareAcceleration {
                args = ["-c:v", "hevc_videotoolbox", "-b:v", s.useBitrate ? bitrate : "\(hardwareBitrate(.hevc, height: outputHeight(b)))k",
                        "-tag:v", "hvc1"]
            } else {
                args = ["-c:v", "libx265", "-preset", "medium", "-tag:v", "hvc1", "-x265-params", "log-level=error"]
                    + (s.useBitrate ? ["-b:v", bitrate] : ["-crf", "\(s.crf + 5)"])
            }
        case .vp9:
            args = ["-c:v", "libvpx-vp9", "-row-mt", "1", "-deadline", "good", "-cpu-used", "2"]
                + (s.useBitrate ? ["-b:v", bitrate] : ["-crf", "\(s.crf + 10)", "-b:v", "0"])
        case .mpeg4:
            args = ["-c:v", "mpeg4"] + (s.useBitrate ? ["-b:v", bitrate] : ["-q:v", "\(min(31, max(2, (s.crf - 12) / 2)))"])
        case .mpeg2:
            args = ["-c:v", "mpeg2video", "-b:v", bitrate, "-maxrate", "9000k", "-bufsize", "1835k"]
        case .wmv2:
            args = ["-c:v", "wmv2", "-b:v", bitrate]
        case .copy:
            args = ["-c:v", "copy"]
        }
        // Profile/level (devices) only make sense for libx264; the fourcc tag (AVI/DivX) only for MPEG-4.
        switch s.videoCodec {
        case .h264 where !s.hardwareAcceleration, .mpeg4: args += b.profile.extraVideoArgs
        default: break
        }
        return args
    }

    /// VideoToolbox has no quality setting that matches CRF here, so it gets a bitrate that fits the picture size:
    /// 3.5 Mbit/s H.264 is fine for a DVD but far too little for 1080p.
    static func hardwareBitrate(_ codec: VideoCodec, height: Int) -> Int {
        switch (codec, height) {
        case (.hevc, ...576): return 2500
        case (.hevc, ...720): return 4500
        case (.hevc, ...1080): return 7500
        case (.hevc, _): return 16000
        case (_, ...576): return 3500
        case (_, ...720): return 6500
        case (_, ...1080): return 11000
        default: return 24000
        }
    }

    /// Height of the picture that will be written, for choosing a bitrate.
    static func outputHeight(_ b: BuildInput) -> Int {
        let source = b.probe.displaySize.height
        switch b.settings.resolution {
        case .source: return source
        case .maxHeight(let limit): return min(limit, source)
        case .custom(_, let height): return height
        }
    }

    static func audioEncoderArguments(_ s: EncodeSettings, container: Container) -> [String] {
        var args: [String]
        switch s.audioCodec {
        case .aac: args = ["-c:a", "aac"]
        case .mp3: args = ["-c:a", "libmp3lame"]
        case .ac3: args = ["-c:a", "ac3"]
        case .vorbis: args = ["-c:a", "vorbis", "-strict", "-2"]
        case .opus: args = ["-c:a", "libopus"]
        case .wma: args = ["-c:a", "wmav2"]
        case .pcm: args = ["-c:a", "pcm_s16le"]
        case .flac: args = ["-c:a", "flac"]
        case .mp2: args = ["-c:a", "mp2"]
        case .copy: return ["-c:a", "copy"]
        }
        if !s.audioCodec.isLossless { args += ["-b:a", "\(s.audioBitrate)k"] }
        if let rate = s.sampleRate { args += ["-ar", "\(rate)"] }
        if let channels = s.channels { args += ["-ac", "\(channels)"] }
        return args
    }

    // MARK: Chapters

    /// ffmetadata with one chapter per DVD chapter, clipped to the part of the title that is ripped.
    static func chapterMetadata(chapters: [DVDChapter], from start: TimeInterval, to end: TimeInterval,
                                title: String, names: [String]? = nil) -> String {
        var text = ";FFMETADATA1\n"
        for (i, chapter) in chapters.enumerated() {
            let begin = max(chapter.start, start)
            let finish = i + 1 < chapters.count ? min(chapters[i + 1].start, end) : end
            guard finish - begin > 0.5 else { continue }
            let name = names?[i] ?? "Chapter \(chapter.number)"
            text += "[CHAPTER]\nTIMEBASE=1/1000\nSTART=\(Int((begin - start) * 1000))\nEND=\(Int((finish - start) * 1000))\ntitle=\(name)\n"
        }
        return text
    }

    // MARK: Formatting

    static func seconds(_ t: TimeInterval) -> String { String(format: "%.3f", t) }
    static func num(_ v: Double) -> String { String(format: "%.3f", v) }
    static func frameRate(_ fps: Double) -> String {
        switch fps {
        case 23.9..<24: return "24000/1001"
        case 29.9..<30: return "30000/1001"
        case 59.9..<60: return "60000/1001"
        default: return "\(Int(fps.rounded()))"
        }
    }
}
