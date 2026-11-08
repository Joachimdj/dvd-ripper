import Foundation

public struct RipItem {
    public var title: DVDTitle
    public var edit: EditOptions
    /// DVD stream ids of the audio tracks to keep (empty: the first track). The first one is the default track.
    public var audioStreamIDs: [Int]
    /// DVD stream ids of the subtitle tracks to keep (MKV only).
    public var subtitleStreamIDs: [Int]
    public init(title: DVDTitle, edit: EditOptions = EditOptions(), audioStreamIDs: [Int] = [], subtitleStreamIDs: [Int] = []) {
        self.title = title; self.edit = edit; self.audioStreamIDs = audioStreamIDs; self.subtitleStreamIDs = subtitleStreamIDs
    }
}

/// Rips titles of one disc through ffmpeg. All reading happens here; ffmpeg only ever sees a pipe.
public final class Ripper {
    public let disc: DVDDisc
    private let ffmpeg: URL
    private let ffprobe: URL

    public init(disc: DVDDisc) throws {
        guard let ffmpeg = FFmpegTool.locate("ffmpeg"), let ffprobe = FFmpegTool.locate("ffprobe") else {
            throw DVDError.ffmpegMissing
        }
        self.disc = disc
        self.ffmpeg = ffmpeg
        self.ffprobe = ffprobe
    }

    // MARK: Probing and previews

    public func probe(_ title: DVDTitle, at start: TimeInterval = 0) async throws -> StreamProbe {
        let reader = try disc.titleReader(for: title)
        return try await probe(reader, reader.plan(from: start))
    }

    private var isBluRay: Bool { disc.kind == .bluray }

    private func probe(_ reader: TitleSource, _ plan: ReadPlan, cancel: CancelToken = CancelToken()) async throws -> StreamProbe {
        // A Blu-ray's streams run at up to 48 Mbit/s and carry sound formats that need a few seconds to identify.
        let size = isBluRay ? "30M" : "20M"
        let result = try await FFmpegRunner.run(
            ffprobe, ["-v", "error", "-probesize", size, "-analyzeduration", "20M", "-show_streams", "-show_format",
                      "-of", "json"] + CommandBuilder.formatArguments(isBluRay: isBluRay)
                + ["-i", "pipe:0"],
            feed: { try reader.stream(plan, to: $0, maxBytes: self.isBluRay ? 32_000_000 : 12_000_000, tap: nil, cancel: { cancel.isCancelled }) },
            cancel: cancel)
        if cancel.isCancelled { throw DVDError.cancelled }
        guard let root = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any],
              let streams = root["streams"] as? [[String: Any]], !streams.isEmpty else {
            throw DVDError.message("Could not read the video from this title.")
        }
        func ratio(_ text: String?, separator: Character) -> Double? {
            guard let parts = text?.split(separator: separator).compactMap({ Double($0) }), parts.count == 2, parts[1] != 0 else { return nil }
            return parts[0] / parts[1]
        }
        let format = root["format"] as? [String: Any]
        return StreamProbe(streams: streams.map { s in
            let idText = (s["id"] as? String) ?? "0x0"
            return StreamInfo(index: s["index"] as? Int ?? 0,
                              id: Int(idText.dropFirst(2), radix: 16) ?? 0,
                              kind: StreamInfo.Kind(rawValue: s["codec_type"] as? String ?? "") ?? .other,
                              codec: s["codec_name"] as? String ?? "",
                              channels: s["channels"] as? Int ?? 0,
                              width: s["width"] as? Int ?? 0,
                              height: s["height"] as? Int ?? 0,
                              sampleAspect: ratio(s["sample_aspect_ratio"] as? String, separator: ":") ?? 1,
                              frameRate: ratio(s["avg_frame_rate"] as? String, separator: "/").flatMap { $0 > 0 ? $0 : nil }
                                  ?? ratio(s["r_frame_rate"] as? String, separator: "/") ?? 0,
                              startTime: (s["start_time"] as? String).flatMap(Double.init) ?? 0)
        }, formatStart: (format?["start_time"] as? String).flatMap(Double.init) ?? 0)
    }

    /// PNG data for the frame at `time`. `edited` applies crop, rotation, colour and watermark.
    /// `cancel` stops the picture being made: the read of the drive ends after the sector request in progress and the
    /// call throws `DVDError.cancelled`. The drive reads one thing at a time, so a preview that goes on while a rip
    /// starts takes half the drive's speed from it.
    public func previewFrame(title: DVDTitle, at time: TimeInterval, edit: EditOptions, edited: Bool,
                             probe known: StreamProbe? = nil, cancel: CancelToken = CancelToken()) async throws -> Data {
        let reader = try disc.titleReader(for: title)
        let plan = reader.plan(from: max(0, min(time, title.duration - 0.5)))
        let probe: StreamProbe
        if let known { probe = known } else { probe = try await self.probe(reader, plan, cancel: cancel) }
        if cancel.isCancelled { throw DVDError.cancelled }
        let watermark = edited && edit.watermark.isActive ? try WatermarkRenderer.render(edit.watermark) : nil
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("frame-\(UUID().uuidString).png")
        defer {
            try? FileManager.default.removeItem(at: output)
            if let watermark, edit.watermark.kind == .text { try? FileManager.default.removeItem(at: watermark) }
        }
        let args = CommandBuilder.previewArguments(edit: edit, probe: probe, leadIn: plan.leadIn + probe.videoDelay,
                                                   edited: edited, watermark: watermark, output: output, isBluRay: isBluRay)
        let result = try await FFmpegRunner.run(ffmpeg, args, feed: { try reader.stream(plan, to: $0, maxBytes: nil, tap: nil, cancel: { cancel.isCancelled }) },
                                                cancel: cancel)
        if cancel.isCancelled { throw DVDError.cancelled }
        guard let data = try? Data(contentsOf: output), !data.isEmpty else {
            throw DVDError.ffmpegFailed(Self.tail(result.stderr))
        }
        return data
    }

    /// Finds black bars in a few seconds of picture starting at `time` and returns them as crop margins
    /// (in the same square-pixel frame the editor shows).
    public func detectCrop(title: DVDTitle, at time: TimeInterval, probe known: StreamProbe? = nil) async throws -> CropMargins {
        let reader = try disc.titleReader(for: title)
        let plan = reader.plan(from: max(0, min(time, title.duration - 4)))
        let probe: StreamProbe
        if let known { probe = known } else { probe = try await self.probe(reader, plan) }
        let frame = probe.displaySize
        let args = ["-hide_banner", "-y", "-fflags", "+genpts", "-probesize", "20M", "-analyzeduration", "20M"]
            + CommandBuilder.inputArguments(isBluRay: isBluRay) + ["-i", "pipe:0",
                    "-ss", CommandBuilder.seconds(plan.leadIn + probe.videoDelay), "-t", "4", "-an", "-sn",
                    "-vf", "bwdif=mode=send_frame:parity=auto:deint=interlaced,scale=trunc(iw*sar/2)*2:ih,setsar=1,cropdetect=limit=24:round=2:reset=0",
                    "-f", "null", "-"]
        let result = try await FFmpegRunner.run(ffmpeg, args, feed: { try reader.stream(plan, to: $0, maxBytes: nil, tap: nil, cancel: { false }) },
                                                cancel: CancelToken())
        // The last cropdetect line holds the widest picture area seen so far.
        guard let line = result.stderr.split(separator: "\n").last(where: { $0.contains("crop=") }),
              let spec = line.components(separatedBy: "crop=").last?.split(separator: " ").first else { return CropMargins() }
        let n = spec.split(separator: ":").compactMap { Int($0) }
        guard n.count == 4, n[0] > 0, n[1] > 0 else { return CropMargins() }
        let (w, h, x, y) = (n[0], n[1], n[2], n[3])
        return CropMargins(left: x, top: y, right: max(0, frame.width - w - x), bottom: max(0, frame.height - h - y))
    }

    // MARK: Ripping

    /// With `naming`, the file goes where Plex expects a movie: `Movies/Title (Year)/Title (Year).ext`, or, when
    /// `asExtra` is set, `Movies/Title (Year)/Other/<title>.ext`.
    ///
    /// `skipLimit` is how many unreadable sectors of a DVD may be left out (each costs the drive minutes of retrying):
    /// 0 stops at the first; more than the limit stops the rip. `onSkip` is told the running count. What was left out
    /// is in the result.
    public func rip(_ item: RipItem, profile: OutputProfile, settings: EncodeSettings, outputDir: URL,
                    naming: PlexNaming? = nil, asExtra: Bool = false, skipLimit: Int = 0, onSkip: ((Int) -> Void)? = nil,
                    stage: StageReport? = nil, cancel: CancelToken,
                    progress: @escaping (Double) -> Void) async throws -> RipResult {
        try await ripSegments([item], baseName: "\(disc.name) - \(item.title.name)", profile: profile, settings: settings,
                              outputDir: outputDir, naming: naming, asExtra: asExtra, skipLimit: skipLimit, onSkip: onSkip,
                              stage: stage, cancel: cancel, progress: progress)
    }

    /// Joins several titles into one file, in the given order. Trims are ignored; crop, colour and watermark
    /// come from the first item.
    public func ripMerged(_ items: [RipItem], profile: OutputProfile, settings: EncodeSettings, outputDir: URL,
                          naming: PlexNaming? = nil, skipLimit: Int = 0, onSkip: ((Int) -> Void)? = nil,
                          stage: StageReport? = nil, cancel: CancelToken,
                          progress: @escaping (Double) -> Void) async throws -> RipResult {
        try await ripSegments(items, baseName: "\(disc.name) - merged", profile: profile, settings: settings,
                              outputDir: outputDir, naming: naming, asExtra: false, skipLimit: skipLimit, onSkip: onSkip,
                              stage: stage, cancel: cancel, progress: progress)
    }

    private func ripSegments(_ items: [RipItem], baseName: String, profile: OutputProfile, settings: EncodeSettings,
                             outputDir: URL, naming: PlexNaming?, asExtra: Bool, skipLimit: Int, onSkip: ((Int) -> Void)?,
                             stage: StageReport?, cancel: CancelToken,
                             progress: @escaping (Double) -> Void) async throws -> RipResult {
        guard let first = items.first else { throw DVDError.message("Nothing to rip.") }

        // Where the file goes. Plex naming applies to video files only (not audio or disc copies).
        var baseName = baseName
        var destination = outputDir
        var versionSeparator = " "
        if let naming, !profile.container.isAudioOnly, !profile.container.isDiscCopy {
            guard naming.isUsable else { throw DVDError.message("Enter a title for the Plex name.") }
            if asExtra {
                destination = naming.extrasFolder(in: outputDir)
                baseName = PlexNaming.clean(first.title.name)
            } else {
                destination = naming.movieFolder(in: outputDir)
                baseName = naming.movieName
                versionSeparator = " - "   // Plex reads "Title (Year) - 2.mkv" as another version of the same movie
            }
        }
        if disc.isProtected { throw disc.lockedError }
        let merged = items.count > 1

        var segments: [(reader: TitleSource, plan: ReadPlan, from: TimeInterval, length: TimeInterval)] = []
        var total: TimeInterval = 0
        for item in items {
            let reader = try disc.titleReader(for: item.title)
            let from = merged ? 0 : item.edit.trimStart
            let to = merged ? item.title.duration : min(item.edit.trimEnd ?? item.title.duration, item.title.duration)
            guard to - from > 0.5 else { throw DVDError.message("The trim range of \(item.title.name) is empty.") }
            // Copying a Blu-ray picture can only begin on a keyframe: begin on the first one at or after the start.
            let plan = reader.plan(from: from, to: to, snapToKeyframe: isBluRay && settings.videoCodec == .copy && !profile.container.isAudioOnly)
            guard !plan.isEmpty else { throw DVDError.message("\(item.title.name) has no playable data.") }
            var placed = plan
            // Merged Blu-ray titles go one after the other on a single time line (DVD titles are left to ffmpeg).
            if merged, !segments.isEmpty, let anchor = segments.first?.plan.anchor, anchor != 0 || plan.anchor != 0 {
                placed.timelineStart = anchor + Int64((total * 90_000).rounded())
            }
            segments.append((reader, placed, from, to - from - plan.startShift))
            total += to - from - plan.startShift
        }
        let copying = isBluRay && settings.videoCodec == .copy && !profile.container.isAudioOnly

        // From here on the rip may leave out unreadable sectors, the probe included (it reads the start of the title, and
        // damage there must not stop the rip before it begins); previews and thumbnails use other readers and never skip.
        let dvdReaders = segments.compactMap { $0.reader as? TitleReader }
        for reader in dvdReaders {
            reader.maxSkips = skipLimit
            reader.onSkip = onSkip.map { callback in { _ in callback(dvdReaders.reduce(0) { $0 + $1.skippedSectors.count }) } }
        }
        stage?("Analysing the video and sound", "Reads the start of the title to find its streams")
        let probe = try await self.probe(segments[0].reader, segments[0].plan)
        // The output -ss. A copied Blu-ray starts exactly on its first keyframe, so nothing is skipped (ffmpeg judges
        // a picture by its decoding time, which lies before its display time, and would drop that keyframe).
        let skip = copying ? 0 : segments[0].plan.leadIn + probe.videoDelay

        // A merged file has one frame size: the first title's. Titles in other formats are letterboxed into it.
        var settings = settings
        var firstEdit = first.edit
        if merged, settings.videoCodec != .copy, profile.container != .vob {
            firstEdit.crop = CropMargins()
            firstEdit.rotation = .none
            settings.aspect = .auto
            let display = probe.displaySize
            switch settings.resolution {
            case .source:
                settings.resolution = .custom(display.width, display.height)
            case .maxHeight(let limit):
                let height = min(limit, display.height) / 2 * 2
                settings.resolution = .custom((height * display.width / display.height) / 2 * 2, height)
            case .custom:
                break
            }
        }
        // The chosen audio tracks as ffmpeg sees them, in disc order; the container decides how many it can hold.
        var audio: [AudioMapping] = []
        if !profile.container.isDiscCopy {
            let wanted = first.title.audio.filter { first.audioStreamIDs.contains($0.streamID) }
            let limit = profile.container.supportsMultipleAudio ? Int.max : 1
            for stream in wanted where audio.count < limit {
                guard let found = probe.audio.first(where: { $0.id == stream.streamID }) else { continue }
                audio.append(AudioMapping(index: found.index, language: DVDLanguage.alpha3(stream.language),
                                          title: stream.purpose == .commentary ? "Commentary" : nil, isDefault: audio.isEmpty,
                                          codec: found.codec))
            }
            if audio.isEmpty, let any = probe.audio.first {
                audio.append(AudioMapping(index: any.index, language: nil, title: nil, isDefault: true, codec: any.codec))
            }
        }
        // Blu-ray picture subtitles (PGS) are copied by ffmpeg itself (MKV only); a DVD's are collected from the sectors below.
        var copiedSubtitles: [SubtitleMapping] = []
        if isBluRay, profile.container.supportsSubtitles, !merged {
            for stream in first.title.subtitles where first.subtitleStreamIDs.contains(stream.streamID) {
                guard let found = probe.subtitles.first(where: { $0.id == stream.streamID }) else { continue }
                copiedSubtitles.append(SubtitleMapping(index: found.index, language: DVDLanguage.alpha3(stream.language),
                                                       isForced: stream.kind == .forced))
            }
        }

        var temporaryFiles: [URL] = []
        defer { temporaryFiles.forEach { try? FileManager.default.removeItem(at: $0) } }

        var watermarkURL: URL?
        if first.edit.watermark.isActive, !profile.container.isAudioOnly {
            watermarkURL = try WatermarkRenderer.render(first.edit.watermark)
            if first.edit.watermark.kind == .text { temporaryFiles.append(watermarkURL!) }
        }

        var chaptersURL: URL?
        if profile.container.supportsChapters {
            let text: String
            if merged {
                var start: TimeInterval = 0
                var chapters: [DVDChapter] = []
                for (n, item) in items.enumerated() {
                    chapters.append(DVDChapter(number: n + 1, start: start))
                    start += item.title.duration
                }
                text = CommandBuilder.chapterMetadata(chapters: chapters, from: 0, to: total, title: baseName,
                                                      names: items.map(\.title.name))
            } else {
                // ffmpeg shifts imported chapters by the output -ss (the lead-in), not by the trim start.
                let from = first.edit.trimStart + (copying ? segments[0].plan.startShift : 0) - skip
                text = CommandBuilder.chapterMetadata(chapters: first.title.chapters, from: from,
                                                      to: min(first.edit.trimEnd ?? first.title.duration, first.title.duration),
                                                      title: baseName)
            }
            if text.contains("[CHAPTER]") {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("chapters-\(UUID().uuidString).txt")
                try text.write(to: url, atomically: true, encoding: .utf8)
                chaptersURL = url
                temporaryFiles.append(url)
            }
        }

        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let output = Self.uniqueURL(destination, baseName, profile.fileExtension, separator: versionSeparator)

        // Subtitles (MKV only): collected from the sectors on their way to ffmpeg, added in a second quick step.
        let wantedSubtitles = (profile.container.supportsSubtitles && !merged && !isBluRay)
            ? first.title.subtitles.filter { first.subtitleStreamIDs.contains($0.streamID) } : []
        var tap: SubtitleTap?
        let subtitleDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("subtitles-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: subtitleDirectory) }
        if !wantedSubtitles.isEmpty {
            tap = try SubtitleTap(streams: wantedSubtitles, directory: subtitleDirectory,
                                  clocks: segments[0].reader.clocks(for: segments[0].plan), trimStart: first.edit.trimStart)
        }
        // With subtitles ffmpeg first writes a hidden partial file next to the final one.
        let videoOutput = tap == nil ? output : destination.appendingPathComponent(".\(output.lastPathComponent).part")
        let share = tap == nil ? 1.0 : 0.97

        let input = BuildInput(profile: profile, settings: settings, edit: firstEdit, probe: probe, audio: audio,
                               leadIn: skip, duration: total, watermark: watermarkURL, chapters: chaptersURL,
                               metadataTitle: baseName, isPAL: first.title.isPAL, discAspect: first.title.aspect, output: videoOutput,
                               subtitles: copiedSubtitles, isBluRay: isBluRay, fillAudioGaps: skipLimit > 0 && !isBluRay)
        let args = CommandBuilder.ripArguments(input)
        // Subtitle tracks copied in this pass are sparse and stall ffmpeg's own time report: count frames instead.
        let progressFrameRate: Double? = copiedSubtitles.isEmpty || profile.container.isAudioOnly ? nil
            : (settings.videoCodec == .copy ? nil : settings.frameRate) ?? probe.video.map(\.frameRate).flatMap { $0 > 0 ? $0 : nil }

        if profile.container.isAudioOnly {
            stage?("Reading the disc and converting the sound", "Both happen at the same time")
        } else if settings.videoCodec == .copy {
            stage?("Copying from the disc", "The picture is not encoded again, so this goes as fast as the disc reads")
        } else {
            stage?("Reading the disc and encoding", "Both happen at the same time; the disc is usually the slower of the two")
        }
        // Too many unreadable sectors: reading stops there, but ffmpeg gets the end of its input as if the film were over, so it
        // finishes a proper file from what it has (a rip that fails at 98 % is worth far more as a file than as nothing).
        let early = EarlyStop()
        let result: RunResult
        do {
            result = try await FFmpegRunner.run(
                ffmpeg, args,
                feed: { handle in
                    for (index, segment) in segments.enumerated() {
                        do {
                            try segment.reader.stream(segment.plan, to: handle, maxBytes: nil, tap: tap, cancel: { cancel.isCancelled })
                        } catch let error as DVDError {
                            guard case .tooDamaged = error else { throw error }
                            early.set(error, segment: index)
                            return
                        }
                    }
                },
                onProgress: { progress(min(1, $0 / max(total, 1)) * share) },
                frameRate: progressFrameRate,
                cancel: cancel)
        } catch {
            try? FileManager.default.removeItem(at: videoOutput)
            throw cancel.isCancelled ? DVDError.cancelled : error
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: videoOutput.path)[.size]) as? Int ?? 0
        if cancel.isCancelled {
            try? FileManager.default.removeItem(at: videoOutput)
            throw DVDError.cancelled
        }
        guard result.status == 0, size > 0 else {
            try? FileManager.default.removeItem(at: videoOutput)
            throw DVDError.ffmpegFailed(Self.tail(result.stderr))
        }

        var stopped: StoppedEarly?
        if let (error, index) = early.value {
            // How far into the film it got: the title position of the last sector the reader gave up on.
            var at: TimeInterval = 0
            for (n, segment) in segments.enumerated() {
                if n < index { at += segment.length; continue }
                if let dvd = segment.reader as? TitleReader, let last = dvd.skippedSectors.map(\.seconds).max() {
                    at += min(max(0, last - segment.from), segment.length)
                }
                break
            }
            // A stretch too short to be worth keeping (the disc gave up near the start) is a failure, as it always was.
            guard at >= 30, at >= total * 0.05 else {
                try? FileManager.default.removeItem(at: videoOutput)
                throw error
            }
            stopped = StoppedEarly(error: error, seconds: at, total: total)
        }

        if let tap {
            let found = tap.finish()
            stage?("Adding subtitles", "A quick copy; the video is not encoded again")
            try await addSubtitles(found, to: videoOutput, as: output, title: first.title, probe: probe,
                                   directory: subtitleDirectory, cancel: cancel)
        }
        // An incomplete file says so in its name, so it is not taken for the whole film ("Title - incomplete.mkv"; with Plex
        // naming it reads as another version of the movie).
        var finalURL = output
        if stopped != nil {
            let renamed = Self.uniqueURL(destination, baseName + " - incomplete", profile.fileExtension, separator: versionSeparator)
            do {
                try FileManager.default.moveItem(at: output, to: renamed)
                finalURL = renamed
            } catch {}
            // The place the rip stopped at is an estimate (a cell's time is spread evenly over its sectors, and a stretch of
            // credits holds far fewer sectors per second than a battle); the file's own length is what the user will go by.
            if let early = stopped, let real = await fileDuration(finalURL), real > 0, real <= early.total + 1 {
                stopped = StoppedEarly(error: early.error, seconds: real, total: early.total)
            }
        }
        progress(1)

        // Where the skipped sectors fall in the finished file.
        var skipped: [SkippedSector] = []
        var base: TimeInterval = 0
        for segment in segments {
            if let dvd = segment.reader as? TitleReader {
                skipped += dvd.skippedSectors.map {
                    SkippedSector(titleSet: $0.titleSet, sector: $0.sector, seconds: base + max(0, $0.seconds - segment.from))
                }
            }
            base += segment.length
        }
        return RipResult(url: finalURL, skipped: skipped, passedOver: dvdReaders.reduce(0) { $0 + $1.gapSectorsPassed },
                         stoppedEarly: stopped)
    }

    /// Muxes the collected VobSub tracks into the finished video (a quick copy, no re-encoding).
    private func addSubtitles(_ tracks: [SubtitleTap.Track], to partial: URL, as output: URL, title: DVDTitle,
                              probe: StreamProbe, directory: URL, cancel: CancelToken) async throws {
        guard !tracks.isEmpty else {
            try FileManager.default.moveItem(at: partial, to: output)
            return
        }
        let width = probe.video?.width ?? 720, height = probe.video?.height ?? 480
        if ProcessInfo.processInfo.environment["DVDRIPPER_DEBUG"] != nil {
            for track in tracks {
                let times = track.entries.prefix(4).map { String(format: "%.2f", Double($0.ms) / 1000) }.joined(separator: ", ")
                try? FileHandle.standardError.write(contentsOf: Data("[subtitles] \(track.stream.label): \(track.entries.count) subtitles, first at \(times) s, \(track.written) bytes\n".utf8))
            }
        }
        var args = ["-hide_banner", "-loglevel", "error", "-y", "-i", partial.path]
        for (n, track) in tracks.enumerated() {
            let idx = directory.appendingPathComponent("subtitle-\(n).idx")
            let text = VobSub.idx(width: width, height: height, palette: title.palette,
                                  language: track.stream.language, index: track.stream.streamID & 0x1F,
                                  entries: track.entries)
            try text.write(to: idx, atomically: true, encoding: .utf8)
            args += ["-i", idx.path]
        }
        args += ["-map", "0"]
        for n in tracks.indices { args += ["-map", "\(n + 1)"] }
        args += ["-c", "copy"]
        for (n, track) in tracks.enumerated() {
            if let language = DVDLanguage.alpha3(track.stream.language) { args += ["-metadata:s:s:\(n)", "language=\(language)"] }
            args += ["-disposition:s:\(n)", track.stream.kind == .forced ? "forced" : "0"]
        }
        args += ["-f", "matroska", output.path]

        let result: RunResult
        do {
            result = try await FFmpegRunner.run(ffmpeg, args, cancel: cancel)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            try? FileManager.default.removeItem(at: output)
            throw cancel.isCancelled ? DVDError.cancelled : error
        }
        if cancel.isCancelled {
            try? FileManager.default.removeItem(at: partial)
            try? FileManager.default.removeItem(at: output)
            throw DVDError.cancelled
        }
        guard result.status == 0 else {
            // Keep the finished video; say that the subtitles are missing.
            try? FileManager.default.removeItem(at: output)
            try? FileManager.default.moveItem(at: partial, to: output)
            throw DVDError.message("The video was saved, but its subtitles could not be added:\n\(Self.tail(result.stderr))")
        }
        try? FileManager.default.removeItem(at: partial)
    }

    // MARK: Helpers

    /// The length of a finished file in seconds, nil when ffprobe cannot tell.
    private func fileDuration(_ url: URL) async -> TimeInterval? {
        guard let result = try? await FFmpegRunner.run(
                ffprobe, ["-v", "error", "-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1", url.path],
                cancel: CancelToken()),
              result.status == 0 else { return nil }
        return Double(String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func uniqueURL(_ directory: URL, _ base: String, _ ext: String, separator: String = " ") -> URL {
        let clean = base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        func candidate(_ n: Int) -> URL {
            let name = n == 1 ? clean : "\(clean)\(separator)\(n)"
            return directory.appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)")
        }
        var n = 1
        while FileManager.default.fileExists(atPath: candidate(n).path) { n += 1 }
        return candidate(n)
    }

    static func tail(_ text: String) -> String {
        let lines = text.split(separator: "\n").suffix(6)
        return lines.isEmpty ? "ffmpeg stopped without a message." : lines.joined(separator: "\n")
    }
}

/// Set by the thread that feeds ffmpeg when the disc has more unreadable sectors than the Skip setting allows; read by the rip
/// once ffmpeg has finished.
private final class EarlyStop: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (error: DVDError, segment: Int)?

    func set(_ error: DVDError, segment: Int) {
        lock.lock()
        stored = (error, segment)
        lock.unlock()
    }

    var value: (error: DVDError, segment: Int)? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}
