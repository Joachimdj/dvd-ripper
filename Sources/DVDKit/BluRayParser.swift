import Foundation

/// Reads a Blu-ray's playlists (MPLS) and clip information (CLPI) into `DVDTitle`s, the way IFOParser does for DVDs.
/// Layouts follow libbluray's parsers and the public file-format notes; all numbers are big-endian.
/// Neither kind of file is encrypted, so this works on copy-protected discs too.
enum BluRayParser {
    struct Result {
        var titles: [DVDTitle]
        var hidden: [BluRayHiddenPlaylist]
        var clips: [String: BluRayClip]
    }

    /// Playlists shorter than this are menu transitions and the like.
    static let minimumSeconds: TimeInterval = 1

    // MARK: Whole disc

    static func parse(bdmv: URL) throws -> Result {
        let playlists = listing(bdmv, ["PLAYLIST"], ["BACKUP", "PLAYLIST"], ext: "mpls")
        let clipInfo = listing(bdmv, ["CLIPINF"], ["BACKUP", "CLIPINF"], ext: "clpi")
        let streams = listing(bdmv, ["STREAM"], [], ext: "m2ts")
        guard !playlists.isEmpty else { throw DVDError.notADVD("no playlists in the BDMV folder") }

        var clips: [String: BluRayClip] = [:]
        var broken = Set<String>()
        func clip(_ name: String) -> BluRayClip? {
            if let known = clips[name] { return known }
            if broken.contains(name) { return nil }
            if let info = clipInfo[name], let media = streams[name], let data = try? Data(contentsOf: info),
               let parsed = BluRayClipParser.parse(data, name: name, media: media) {
                clips[name] = parsed
                return parsed
            }
            broken.insert(name)
            return nil
        }

        var titles: [DVDTitle] = []
        var hidden: [BluRayHiddenPlaylist] = []
        var seen: [[String]: Int] = [:]          // the clip/in/out list of a kept playlist -> its number
        for (name, url) in playlists.sorted(by: { $0.key < $1.key }) {
            guard let number = Int(name) else { continue }
            guard let data = try? Data(contentsOf: url), let list = PlaylistParser.parse(data) else {
                hidden.append(BluRayHiddenPlaylist(playlist: number, seconds: 0, reason: "damaged playlist file"))
                continue
            }
            let items = list.items.filter { $0.outTime > $0.inTime }
            let seconds = items.reduce(0) { $0 + Double($1.outTime - $1.inTime) / 45_000 }
            if let missing = items.first(where: { clip($0.clip) == nil }) {
                hidden.append(BluRayHiddenPlaylist(playlist: number, seconds: seconds, reason: "clip \(missing.clip) is missing or unreadable"))
                continue
            }
            if seconds < minimumSeconds {
                hidden.append(BluRayHiddenPlaylist(playlist: number, seconds: seconds, reason: "shorter than \(Int(minimumSeconds)) second"))
                continue
            }
            let key = items.map { "\($0.clip):\($0.inTime):\($0.outTime)" }
            if let first = seen[key] {
                hidden.append(BluRayHiddenPlaylist(playlist: number, seconds: seconds, reason: "same as playlist \(String(format: "%05d", first))"))
                continue
            }
            if Set(key).count != key.count {
                hidden.append(BluRayHiddenPlaylist(playlist: number, seconds: seconds, reason: "plays the same stretch of a clip more than once (a loop)"))
                continue
            }
            seen[key] = number
            titles.append(makeTitle(number: number, list: list, items: items, clip: { clip($0)! }))
        }
        guard !titles.isEmpty else { throw DVDError.notADVD("no playable playlists found on this Blu-ray") }
        return Result(titles: titles, hidden: hidden, clips: clips)
    }

    /// Files of a folder by number ("00001"), looking in the main place first and the BACKUP copy when that is empty.
    private static func listing(_ bdmv: URL, _ path: [String], _ backup: [String], ext: String) -> [String: URL] {
        func list(_ components: [String]) -> [String: URL] {
            var folder = bdmv
            for part in components {
                guard let next = DVDFiles.find(folder, part) else { return [:] }
                folder = next
            }
            var found: [String: URL] = [:]
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            where (name as NSString).pathExtension.lowercased() == ext && !name.hasPrefix(".") {
                found[(name as NSString).deletingPathExtension] = folder.appendingPathComponent(name)
            }
            return found
        }
        let main = list(path)
        return main.isEmpty && !backup.isEmpty ? list(backup) : main
    }

    private static func makeTitle(number: Int, list: PlaylistParser.Playlist, items rawItems: [PlaylistParser.Item],
                                  clip: (String) -> BluRayClip) -> DVDTitle {
        var items: [BluRayItem] = []
        var elapsed: TimeInterval = 0
        for raw in rawItems {
            let item = BluRayItem(clip: raw.clip, inTime: raw.inTime, outTime: raw.outTime, connection: raw.connection, start: elapsed)
            items.append(item)
            elapsed += item.duration
        }

        // Chapters are entry marks (type 1); a mark belongs to the item it names, if it lies inside that item.
        var chapters: [DVDChapter] = []
        for mark in list.marks where mark.type == 1 {
            guard let index = rawItems.firstIndex(where: { $0.index == mark.item }) else { continue }
            let item = items[index]
            guard mark.time >= item.inTime, mark.time <= item.outTime else { continue }
            chapters.append(DVDChapter(number: 0, start: item.start + Double(mark.time - item.inTime) / 45_000))
        }
        chapters.sort { $0.start < $1.start }
        chapters = chapters.enumerated().map { DVDChapter(number: $0.offset + 1, start: $0.element.start) }

        // The stream lists come from the first item (later items of a normal disc carry the same streams).
        let first = clip(items[0].clip)
        var audio: [DVDAudioStream] = []
        var subtitles: [DVDSubtitleStream] = []
        for stream in rawItems[0].streams {
            switch stream.kind {
            case .audio:
                audio.append(DVDAudioStream(index: audio.count, streamID: stream.pid, codec: audioCodecName(stream.coding),
                                            channels: stream.formatCode == 1 ? 1 : stream.formatCode == 3 ? 2 : 6,
                                            language: DVDLanguage.normalize(stream.language), purpose: .normal,
                                            layoutLabel: audioLayoutName(stream.formatCode)))
            case .subtitle:
                subtitles.append(DVDSubtitleStream(index: subtitles.count, streamID: stream.pid,
                                                   language: DVDLanguage.normalize(stream.language), kind: .normal))
            case .video:
                break
            }
        }

        var video: BluRayVideoInfo?
        var aspect = "16:9"
        let videoStream = rawItems[0].streams.first { $0.kind == .video }
        if let videoStream {
            let attributes = first.streams.first { $0.pid == videoStream.pid }
            let format = attributes?.formatCode ?? videoStream.formatCode
            let rate = attributes?.rateCode ?? videoStream.rateCode
            let size = videoFormat(format)
            video = BluRayVideoInfo(codec: videoCodecName(videoStream.coding), height: size.height, interlaced: size.interlaced,
                                    frameRate: frameRate(rate))
            if let code = attributes?.aspectCode, code == 2 { aspect = "4:3" }
        }

        let info = BluRayTitleInfo(playlist: number, items: items, video: video, videoPID: videoStream?.pid ?? 0x1011)
        return DVDTitle(number: number, vts: 0, ttn: 0, angles: 1, duration: elapsed, chapters: chapters, cells: [],
                        audio: audio, subtitles: subtitles, aspect: aspect, isPAL: false, palette: [], bluray: info)
    }

    // MARK: Names and codes

    static func audioCodecName(_ coding: Int) -> String {
        switch coding {
        case 0x03, 0x04: return "MPEG"
        case 0x80: return "LPCM"
        case 0x81: return "AC-3"
        case 0x82: return "DTS"
        case 0x83: return "TrueHD"
        case 0x84, 0xA1: return "E-AC-3"
        case 0x85: return "DTS-HD HRA"
        case 0x86: return "DTS-HD MA"
        case 0xA2: return "DTS-HD"
        default: return "Audio"
        }
    }

    static func audioLayoutName(_ format: Int) -> String {
        switch format {
        case 1: return "Mono"
        case 3: return "Stereo"
        case 6: return "Surround"
        case 12: return "Stereo + surround"
        default: return "Audio"
        }
    }

    static func videoCodecName(_ coding: Int) -> String {
        switch coding {
        case 0x01: return "MPEG-1"
        case 0x02: return "MPEG-2"
        case 0x1B, 0x20: return "H.264"
        case 0x24: return "HEVC"
        case 0xEA: return "VC-1"
        default: return "Video"
        }
    }

    static func videoFormat(_ code: Int) -> (height: Int, interlaced: Bool) {
        switch code {
        case 1: return (480, true)
        case 2: return (576, true)
        case 3: return (480, false)
        case 4: return (1080, true)
        case 5: return (720, false)
        case 6: return (1080, false)
        case 7: return (576, false)
        case 8: return (2160, false)
        default: return (1080, false)
        }
    }

    static func frameRate(_ code: Int) -> Double {
        switch code {
        case 1: return 24_000.0 / 1001
        case 2: return 24
        case 3: return 25
        case 4: return 30_000.0 / 1001
        case 6: return 50
        case 7: return 60_000.0 / 1001
        default: return 0
        }
    }
}

// MARK: - MPLS

enum PlaylistParser {
    enum Kind { case video, audio, subtitle }
    struct Stream {
        let kind: Kind
        let pid: Int
        let coding: Int
        let formatCode: Int
        let rateCode: Int
        let language: String?
    }
    struct Item {
        let index: Int
        let clip: String
        let inTime: Int64
        let outTime: Int64
        let connection: Int
        let streams: [Stream]
    }
    struct Mark {
        let type: Int
        let item: Int
        let time: Int64
    }
    struct Playlist {
        let items: [Item]
        let marks: [Mark]
    }

    static func parse(_ data: Data) -> Playlist? {
        let r = ByteReader(data)
        guard data.count > 60, r.string(0, 4) == "MPLS" else { return nil }
        let playlistAt = r.u32(8), marksAt = r.u32(12)

        // PlayList(): length, 2 reserved, item count, sub-path count, then the play items.
        let count = r.u16(playlistAt + 6)
        guard playlistAt >= 40, count > 0, count < 2000 else { return nil }
        var items: [Item] = []
        var p = playlistAt + 10
        for index in 0..<count {
            let length = r.u16(p)
            let b = p + 2                                   // start of the item's fields
            guard length >= 32, b + length <= data.count else { return nil }
            let clip = r.string(b, 5)
            let flags = r.u16(b + 9)                        // 11 reserved bits, is_multi_angle, connection_condition
            let multiAngle = (flags >> 4) & 1 == 1
            let inTime = Int64(r.u32(b + 12)), outTime = Int64(r.u32(b + 16))
            // UO mask (8 bytes), random access flag, still mode, still time: 12 bytes
            var q = b + 32
            if multiAngle {
                // Angle 1 is the item itself; each further angle is another clip (5 + 4 + 1 bytes).
                let angles = r.u8(q)
                q += 2 + max(0, angles - 1) * 10
            }
            items.append(Item(index: index, clip: clip, inTime: inTime, outTime: outTime, connection: flags & 0xF,
                              streams: streamTable(r, at: q, end: b + length)))
            p = b + length
        }

        // PlayListMark(): length, count, then 14 bytes per mark.
        var marks: [Mark] = []
        if marksAt >= 40, marksAt + 6 <= data.count {
            for n in 0..<min(r.u16(marksAt + 4), 5000) {
                let e = marksAt + 6 + 14 * n
                guard e + 14 <= data.count else { break }
                marks.append(Mark(type: r.u8(e + 1), item: r.u16(e + 2), time: Int64(r.u32(e + 4))))
            }
        }
        if r.overran { return nil }
        return Playlist(items: items, marks: marks)
    }

    /// STN_table: counts, then for each stream an entry (where the stream is) and its attributes (what it is).
    private static func streamTable(_ r: ByteReader, at s: Int, end: Int) -> [Stream] {
        guard s + 16 <= end else { return [] }
        let counts = (video: r.u8(s + 4), audio: r.u8(s + 5), subtitle: r.u8(s + 6))
        var streams: [Stream] = []
        var o = s + 16
        func read(_ kind: Kind, _ n: Int) {
            for _ in 0..<n {
                guard o + 4 <= end else { return }
                let entryLength = r.u8(o)
                let type = r.u8(o + 1)
                // Type 1: the stream is in the item's own clip. Types 2 to 4 live in a sub-path (another clip).
                let pid = type == 1 ? r.u16(o + 2) : type == 2 ? r.u16(o + 4) : r.u16(o + 3)
                let a = o + 1 + entryLength
                let attributeLength = r.u8(a)
                let coding = r.u8(a + 1)
                if type == 1 {
                    switch kind {
                    case .video:
                        streams.append(Stream(kind: kind, pid: pid, coding: coding, formatCode: r.u8(a + 2) >> 4,
                                              rateCode: r.u8(a + 2) & 0xF, language: nil))
                    case .audio:
                        streams.append(Stream(kind: kind, pid: pid, coding: coding, formatCode: r.u8(a + 2) >> 4,
                                              rateCode: r.u8(a + 2) & 0xF, language: language(r, a + 3)))
                    case .subtitle:
                        // Picture subtitles (0x90) only; text subtitles (0x92) are in a sub-path and are not handled.
                        if coding == 0x90 {
                            streams.append(Stream(kind: kind, pid: pid, coding: coding, formatCode: 0, rateCode: 0,
                                                  language: language(r, a + 2)))
                        }
                    }
                }
                o = a + 1 + attributeLength
            }
        }
        read(.video, counts.video)
        read(.audio, counts.audio)
        read(.subtitle, counts.subtitle)
        return streams
    }

    static func language(_ r: ByteReader, _ o: Int) -> String? {
        let text = r.string(o, 3)
        return text.utf8.allSatisfy { (97...122).contains($0) } ? text : nil
    }
}

// MARK: - CLPI

enum BluRayClipParser {
    static func parse(_ data: Data, name: String, media: URL) -> BluRayClip? {
        let r = ByteReader(data)
        guard data.count > 60, r.string(0, 4) == "HDMV" else { return nil }
        let sequenceAt = r.u32(8), programAt = r.u32(12), cpiAt = r.u32(16)
        // ClipInfo at byte 40: length, 2 reserved, stream type, application type, 4 flag bytes, recording rate, packet count.
        let packets = r.u32(56)

        // SequenceInfo: length, reserved, ATC count; per ATC sequence: start, STC count, id offset, then the STC sequences
        // (PCR PID, start packet, presentation start, presentation end).
        var start: Int64 = 0, end: Int64 = 0
        if sequenceAt > 0 {
            var o = sequenceAt + 5
            let sequences = r.u8(o)
            o += 1
            var firstSeen = false
            for _ in 0..<sequences {
                let stcCount = r.u8(o + 4)
                o += 6
                for _ in 0..<stcCount {
                    let from = Int64(r.u32(o + 6)), to = Int64(r.u32(o + 10))
                    if !firstSeen { start = from; firstSeen = true }
                    end = max(end, to)
                    o += 14
                }
            }
        }

        // ProgramInfo: length, reserved, program count; per program: start, PMT PID, stream count, group count, streams.
        var streams: [BluRayClip.Stream] = []
        var pmtPID = 0x100
        if programAt > 0, r.u8(programAt + 5) > 0 {
            var o = programAt + 6
            pmtPID = r.u16(o + 4)
            let count = r.u8(o + 6)
            o += 8
            for _ in 0..<count {
                let pid = r.u16(o)
                let length = r.u8(o + 2)
                let coding = r.u8(o + 3)
                switch coding {
                case 0x01, 0x02, 0x1B, 0x20, 0x24, 0xEA:
                    streams.append(.init(pid: pid, coding: coding, language: nil, formatCode: r.u8(o + 4) >> 4,
                                         rateCode: r.u8(o + 4) & 0xF, aspectCode: r.u8(o + 5) >> 4))
                case 0x03, 0x04, 0x80...0x86, 0xA1, 0xA2:
                    streams.append(.init(pid: pid, coding: coding, language: PlaylistParser.language(r, o + 5),
                                         formatCode: r.u8(o + 4) >> 4, rateCode: r.u8(o + 4) & 0xF, aspectCode: 0))
                default:
                    streams.append(.init(pid: pid, coding: coding, language: PlaylistParser.language(r, o + 4),
                                         formatCode: 0, rateCode: 0, aspectCode: 0))
                }
                o += 3 + length
            }
        }

        let videoPID = streams.first { [0x01, 0x02, 0x1B, 0x20, 0x24, 0xEA].contains($0.coding) }?.pid
        let entries = cpiAt > 0 ? entryPoints(r, cpiAt: cpiAt, videoPID: videoPID) : []
        if r.overran { return nil }
        return BluRayClip(name: name, url: media, packets: packets, start: start, end: end, pmtPID: pmtPID,
                          streams: streams, entries: entries)
    }

    /// The keyframe list (EP map) of the video stream. Coarse entries carry the upper bits of time and position, fine
    /// entries the lower ones: time = (coarse & ~1) << 19 + fine << 9 at 90 kHz, position = coarse spn with its low
    /// 17 bits replaced by the fine ones.
    private static func entryPoints(_ r: ByteReader, cpiAt: Int, videoPID: Int?) -> [BluRayClip.Entry] {
        guard r.u32(cpiAt) > 0 else { return [] }
        let map = cpiAt + 6                                  // after length and the 16 bits of reserved/type
        let streamCount = r.u8(map + 1)
        // One entry per stream: PID, 10 reserved bits, 4 bits stream type (1 = video), 16 bits coarse count, 18 bits fine count,
        // and where that stream's map starts (from the start of the EP map).
        var candidates: [(pid: Int, type: Int, offset: Int, coarse: Int, fine: Int)] = []
        for n in 0..<streamCount {
            let e = map + 2 + 12 * n
            let packed = (UInt64(r.u16(e + 2)) << 32) | UInt64(r.u32(e + 4))
            candidates.append((r.u16(e), Int((packed >> 34) & 0xF), map + r.u32(e + 8),
                               Int((packed >> 18) & 0xFFFF), Int(packed & 0x3FFFF)))
        }
        guard let pick = candidates.first(where: { $0.pid == videoPID }) ?? candidates.first(where: { $0.type == 1 }) ?? candidates.first,
              pick.coarse > 0, pick.fine > 0, pick.fine < 5_000_000 else { return [] }
        let (offset, coarseCount, fineCount) = (pick.offset, pick.coarse, pick.fine)
        let fineAt = offset + r.u32(offset)
        var entries: [BluRayClip.Entry] = []
        entries.reserveCapacity(fineCount)
        for c in 0..<coarseCount {
            let a = offset + 4 + 8 * c
            let word = r.u32(a)
            let firstFine = word >> 14, pts = word & 0x3FFF, spn = r.u32(a + 4)
            let nextFine = c + 1 < coarseCount ? r.u32(a + 8) >> 14 : fineCount
            guard firstFine < nextFine, nextFine <= fineCount else { continue }
            for f in firstFine..<nextFine {
                let fine = r.u32(fineAt + 4 * f)
                let finePTS = (fine >> 17) & 0x7FF, fineSPN = fine & 0x1FFFF
                entries.append(.init(pts: (Int64(pts & ~1) << 19) + (Int64(finePTS) << 9), spn: (spn & ~0x1FFFF) + fineSPN))
            }
        }
        return entries.sorted { $0.spn < $1.spn }
    }
}
