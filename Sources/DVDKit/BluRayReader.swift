import Foundation

let bdPacketSize = 192                    // a source packet: 4 bytes of timing, then a 188-byte transport stream packet
let bdUnitSize = 6144                     // an aligned unit: 32 source packets, the unit AACS encrypts
let bdPacketsPerUnit = 32

/// A run of source packets of one clip to feed ffmpeg.
struct BDRange {
    let item: Int
    let clip: String
    /// First aligned unit to read; the picture is read up to source packet `endPacket` (the next keyframe after the item).
    let firstUnit: Int
    let endPacket: Int
    /// Sound and subtitles that belong to the item travel behind the next keyframe, so reading goes on to `tailEnd`; from
    /// `endPacket` on only packets of those that begin before `endTime` (clip time at 90 kHz) are passed on.
    let tailEnd: Int
    let endTime: Int64
    let videoPID: Int
    /// The last PAT and PMT seen before `firstUnit`: ffmpeg cannot tell the streams apart without them when a read
    /// begins in the middle of a clip.
    let prefix: Data
    /// Added to every time stamp (90 kHz) so that this item continues where the previous one ended; 0 for the first.
    let offset: Int64
    /// Packets that begin before this clip time (90 kHz) are dropped: they belong to the part before the item.
    let dropBefore: Int64?
}

/// Moves the time stamps of transport stream packets and drops the packets before a given time.
///
/// Each clip of a disc has its own time line. A seamless join continues the previous clip's, a clean break starts over
/// (forwards or backwards), and a playlist item may begin in the middle of a clip. ffmpeg guesses at such jumps and
/// guesses wrong for small ones, so the items are stitched here: every item's PCR, PTS and DTS are shifted so that the
/// item starts exactly where the one before it ended, and sound or subtitle packets that begin before the item's
/// in-time (they travel in the same unit as the keyframe) are dropped.
struct TransportTimeline {
    let offset: Int64
    let dropBefore: Int64?
    /// From this source packet number (counted in the clip) on, video packets are dropped and other packets that start at
    /// or after `endTime` too: the part of the clip after the item.
    let cut: Int?
    let endTime: Int64
    let videoPID: Int
    private var dropping: [Int: Bool] = [:]
    private static let mask: Int64 = (1 << 33) - 1

    init(offset: Int64, dropBefore: Int64?, cut: Int? = nil, endTime: Int64 = 0, videoPID: Int = 0) {
        self.offset = offset
        self.dropBefore = dropBefore
        self.cut = cut
        self.endTime = endTime
        self.videoPID = videoPID
    }

    /// Whether a chunk of `count` packets that begins at clip packet `first` has to go through `apply`.
    func needs(chunkAt first: Int, count: Int, isFirstChunk: Bool) -> Bool {
        offset != 0 || (isFirstChunk && dropBefore != nil) || (cut.map { first + count > $0 } ?? false)
    }

    /// Whether time stamp `a` is earlier than `b` (33-bit values that wrap around).
    private static func earlier(_ a: Int64, _ b: Int64) -> Bool { ((a - b) & mask) > (1 << 32) }

    mutating func apply(to data: Data, firstPacket: Int) -> Data {
        var bytes = [UInt8](data)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        let mask = Self.mask

        func read(_ t: Int) -> Int64 {
            Int64((bytes[t] >> 1) & 7) << 30 | Int64(bytes[t + 1]) << 22 | Int64(bytes[t + 2] >> 1) << 15
                | Int64(bytes[t + 3]) << 7 | Int64(bytes[t + 4] >> 1)
        }
        func write(_ t: Int, _ value: Int64) {
            let v = value & mask
            bytes[t] = (bytes[t] & 0xF0) | UInt8((v >> 30) & 7) << 1 | 1
            bytes[t + 1] = UInt8((v >> 22) & 0xFF)
            bytes[t + 2] = UInt8((v >> 14) & 0xFE) | 1
            bytes[t + 3] = UInt8((v >> 7) & 0xFF)
            bytes[t + 4] = UInt8((v << 1) & 0xFE) | 1
        }

        for i in 0..<(bytes.count / bdPacketSize) {
            let base = i * bdPacketSize
            let o = base + 4
            guard bytes[o] == 0x47 else { out.append(contentsOf: bytes[base..<base + bdPacketSize]); continue }
            let pid = Int(bytes[o + 1] & 0x1F) << 8 | Int(bytes[o + 2])
            let startsPayload = bytes[o + 1] & 0x40 != 0
            let adaptation = (bytes[o + 3] >> 4) & 3
            var p = o + 4
            if adaptation & 2 != 0 {
                let length = Int(bytes[p])
                if length >= 7, bytes[p + 1] & 0x10 != 0, offset != 0 {          // a PCR: 33 bits of base, 6 reserved, 9 of extension
                    let q = p + 2
                    let pcr = (Int64(bytes[q]) << 25 | Int64(bytes[q + 1]) << 17 | Int64(bytes[q + 2]) << 9 | Int64(bytes[q + 3]) << 1
                               | Int64(bytes[q + 4] >> 7)) + offset
                    bytes[q] = UInt8((pcr >> 25) & 0xFF)
                    bytes[q + 1] = UInt8((pcr >> 17) & 0xFF)
                    bytes[q + 2] = UInt8((pcr >> 9) & 0xFF)
                    bytes[q + 3] = UInt8((pcr >> 1) & 0xFF)
                    bytes[q + 4] = UInt8((pcr & 1) << 7) | (bytes[q + 4] & 0x7F)
                }
                p += 1 + length
            }
            var keep = true
            let afterCut = cut.map { firstPacket + i >= $0 } ?? false
            if afterCut, pid == videoPID { keep = false }
            if keep, adaptation & 1 != 0, p + 9 < o + 188 {
                if startsPayload, bytes[p] == 0, bytes[p + 1] == 0, bytes[p + 2] == 1 {
                    let flags = bytes[p + 7]
                    var drop = false
                    if flags & 0x80 != 0, p + 14 <= o + 188 {
                        let pts = read(p + 9)
                        if let dropBefore, Self.earlier(pts, dropBefore) { drop = true }
                        if afterCut, !Self.earlier(pts, endTime) { drop = true }
                        if !drop, offset != 0 {
                            write(p + 9, pts + offset)
                            if flags & 0x40 != 0, p + 19 <= o + 188 { write(p + 14, read(p + 14) + offset) }
                        }
                    }
                    dropping[pid] = drop
                    keep = !drop
                } else if !startsPayload {
                    keep = dropping[pid] != true
                }
            }
            if keep { out.append(contentsOf: bytes[base..<base + bdPacketSize]) }
        }
        return Data(out)
    }
}

/// An opened Blu-ray: its clips, and the means to read them (decrypting on the way when the disc is AACS-encrypted).
final class BluRayDisc {
    let root: URL
    let bdmv: URL
    let clips: [String: BluRayClip]
    let hidden: [BluRayHiddenPlaylist]
    private(set) var session: AACSSession?
    let discID: String?

    init(root: URL, bdmv: URL, clips: [String: BluRayClip], hidden: [BluRayHiddenPlaylist], session: AACSSession?, discID: String?) {
        self.root = root
        self.bdmv = bdmv
        self.clips = clips
        self.hidden = hidden
        self.session = session
        self.discID = discID
    }

    /// Lets go of the AACS library. (Clip files are not kept open between reads, so nothing else holds the disc.)
    func release() { session = nil }

    /// Reads up to `count` aligned units of a clip starting at unit `first`, decrypted, as whole source packets.
    func readUnits(clip name: String, first: Int, count: Int) throws -> Data {
        guard let clip = clips[name] else { throw DVDError.message("Clip \(name) is not on this disc.") }
        // The file is opened for each read and closed again: an open file would keep the disc from being ejected.
        var data: Data
        do {
            let handle = try FileHandle(forReadingFrom: clip.url)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(first * bdUnitSize))
            data = try handle.read(upToCount: count * bdUnitSize) ?? Data()
        } catch {
            throw DVDError.message("Could not read \(clip.url.lastPathComponent): \(error.localizedDescription)")
        }

        let whole = data.count / bdUnitSize * bdUnitSize
        let flagged = stride(from: 0, to: whole, by: bdUnitSize).contains { data[data.startIndex + $0] & 0xC0 != 0 }
        if flagged {
            guard let session else { throw DVDError.discLocked(BluRayKeys.message(for: .failed("the disc is encrypted"))) }
            let ok = data.withUnsafeMutableBytes { raw -> Bool in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
                return session.decrypt(UnsafeMutableBufferPointer(start: base, count: whole), clip: name)
            }
            if !ok { throw DVDError.discLocked(BluRayKeys.message(for: .keyNotFound(discID: discID))) }
        }
        let usable = data.count / bdPacketSize * bdPacketSize
        return usable == data.count ? data : data.prefix(usable)
    }
}

// MARK: - Opening a disc

enum BluRayAccess {
    /// Parses the playlists and decides how the clips can be read: as they are, through libaacs, or not at all.
    static func open(root: URL, bdmv: URL, note: (String) -> Void) throws -> (disc: BluRayDisc, titles: [DVDTitle], access: DiscAccess) {
        let parsed = try BluRayParser.parse(bdmv: bdmv)
        let (access, session, discID) = evaluate(root: root, bdmv: bdmv, clips: parsed.clips, note: note)
        let disc = BluRayDisc(root: root, bdmv: bdmv, clips: parsed.clips, hidden: parsed.hidden, session: session, discID: discID)
        return (disc, parsed.titles, access)
    }

    /// Reads whole units from the first, middle and last third of the biggest clips, as they are on the disc.
    private static func sample(_ clips: [String: BluRayClip]) -> [(clip: String, unit: Data)] {
        var out: [(String, Data)] = []
        for clip in clips.values.sorted(by: { $0.packets > $1.packets }).prefix(3) {
            guard let handle = try? FileHandle(forReadingFrom: clip.url) else { continue }
            defer { try? handle.close() }
            let units = clip.packets / bdPacketsPerUnit
            for fraction in [0.0, 1.0 / 3, 2.0 / 3] {
                guard units > 0, (try? handle.seek(toOffset: UInt64(Int(Double(units - 1) * fraction) * bdUnitSize))) != nil,
                      let unit = try? handle.read(upToCount: bdUnitSize), unit.count == bdUnitSize else { continue }
                out.append((clip.name, unit))
            }
        }
        return out
    }

    private static func evaluate(root: URL, bdmv: URL, clips: [String: BluRayClip],
                                 note: (String) -> Void) -> (DiscAccess, AACSSession?, String?) {
        let samples = sample(clips)
        let flagged = samples.filter { $0.unit[$0.unit.startIndex] & 0xC0 != 0 }
        note("sampled \(samples.count) units, \(flagged.count) flagged as encrypted")
        if flagged.isEmpty { return (.direct, nil, nil) }

        let discID = BluRayKeys.discID(root: root)
        let version = DVDFiles.find(bdmv, "index.bdmv").flatMap { try? Data(contentsOf: $0).prefix(8) }.map { String(decoding: $0, as: UTF8.self) }
        if version == "INDX0300" {
            return (.unsupported("This is an Ultra HD Blu-ray, which is encrypted with AACS 2.0. DVD Ripper supports only discs without that protection or with AACS 1 (ordinary Blu-ray)."), nil, discID)
        }
        if DVDFiles.find(root, "BDSVM") != nil {
            return (.unsupported("This disc uses BD+, a second protection layer on top of AACS that changes parts of the video during playback. DVD Ripper cannot undo BD+, so a copy would contain damaged pictures; it does not rip such discs."), nil, discID)
        }
        guard DVDFiles.find(root, "AACS") != nil else {
            return (.unsupported("This disc’s video is encrypted, but not with a protection DVD Ripper knows (there is no AACS folder)."), nil, nil)
        }
        guard let library = AACSLibrary.load() else {
            note("libaacs not found")
            return (.needsKeys(.libraryMissing), nil, discID)
        }
        let keys = BluRayKeys.keyDatabase()
        note("libaacs \(library.path); key file \(keys?.path ?? "none found"); disc ID \(discID ?? "?")")
        let (opened, code) = library.open(root: root, keyDatabase: keys)
        guard let session = opened else {
            let text = library.describe(code).map { " (\($0))" } ?? ""
            note("aacs_open failed with \(code)\(text)")
            switch code {
            case -2: return (.needsKeys(.keyDatabaseMissing), nil, discID)
            case -3, -4, -5, -8: return (.needsKeys(.keyNotFound(discID: discID)), nil, discID)
            case -6, -7: return (.needsKeys(.failed("the drive could not supply the disc’s volume ID, and the key file has no entry that avoids it\(text).")), nil, discID)
            case -1: return (.needsKeys(.failed("the AACS files on the disc are damaged\(text).")), nil, discID)
            case -10: return (.unsupported("This disc uses a version of AACS that libaacs does not support (Ultra HD Blu-rays use AACS 2)."), nil, discID)
            case -9: return (.needsKeys(.failed("libaacs failed without saying why\(text); set DVDRIPPER_DEBUG=1 to see its log.")), nil, discID)
            default: return (.needsKeys(.failed("libaacs reported error \(code)\(text).")), nil, discID)
            }
        }
        // Prove it: every sampled unit must come out as valid transport stream data.
        for piece in flagged {
            var unit = piece.unit
            let ok = unit.withUnsafeMutableBytes { raw -> Bool in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
                return session.decrypt(UnsafeMutableBufferPointer(start: base, count: bdUnitSize), clip: piece.clip)
            }
            if !ok {
                // libaacs opens a disc without complaint even when it has no key for it; the first decryption shows it.
                note("sample from clip \(piece.clip) did not decrypt (key file: \(keys?.path ?? "none found"))")
                return (.needsKeys(keys == nil ? .keyDatabaseMissing : .keyNotFound(discID: discID)), nil, discID)
            }
        }
        return (.unlocked, session, discID)
    }
}

// MARK: - Reading a playlist

/// Plays a playlist's items, in order, into ffmpeg's stdin: each item as the source packets between its in and out
/// times, starting at a keyframe (found through the clip's EP map) so that decoding can begin cleanly.
final class BluRayTitleReader: TitleSource {
    let title: DVDTitle
    private let info: BluRayTitleInfo
    private let disc: BluRayDisc

    init(title: DVDTitle, disc: BluRayDisc) throws {
        guard let info = title.bluray else { throw DVDError.message("\(title.name) is not a Blu-ray playlist.") }
        self.title = title
        self.info = info
        self.disc = disc
    }

    func plan(from start: TimeInterval, to end: TimeInterval?, snapToKeyframe: Bool) -> ReadPlan {
        let stop = min(end ?? title.duration, title.duration)
        let chosen = info.items.enumerated().filter { $0.element.start + $0.element.duration > start + 0.001 && $0.element.start < stop - 0.001 }
        var ranges: [BDRange] = []
        var leadIn: TimeInterval = 0
        var shift: TimeInterval = 0
        // The time line: the first item keeps its own clip time; the others are placed one after the other from there.
        let anchor = (chosen.first?.element.inTime ?? 0) * 2
        var timeline = anchor
        for (n, entry) in chosen.enumerated() {
            let (index, item) = entry
            guard let clip = disc.clips[item.clip] else { continue }
            let isFirst = n == 0, isLast = n == chosen.count - 1
            let into = isFirst ? max(0, start - item.start) : 0
            let within = isLast ? min(item.duration, stop - item.start) : item.duration

            let target = item.inTime * 2 + Int64((into * 90_000).rounded())
            let endTime = item.inTime * 2 + Int64((within * 90_000).rounded())
            var begin = seekStart(clip, target: target)
            var dropBefore: Int64? = n == 0 ? nil : item.inTime * 2
            if isFirst {
                if snapToKeyframe, let forward = seekForward(clip, target: target), forward.pts < endTime {
                    // Copying: begin on the keyframe itself, and leave out the sound that comes before it.
                    begin = forward
                    dropBefore = forward.pts
                    shift = max(0, Double(forward.pts - target) / 90_000)
                } else {
                    leadIn = max(0, Double(target - begin.pts) / 90_000)
                }
            }
            let (end, tailEnd) = endPackets(clip, target: endTime)
            let firstUnit = begin.spn / bdPacketsPerUnit
            guard end > firstUnit * bdPacketsPerUnit else { continue }
            ranges.append(BDRange(item: index, clip: clip.name, firstUnit: firstUnit, endPacket: end, tailEnd: tailEnd,
                                  endTime: endTime, videoPID: info.videoPID,
                                  prefix: firstUnit > 0 ? programPackets(clip, before: firstUnit) : Data(),
                                  offset: n == 0 ? 0 : timeline - item.inTime * 2, dropBefore: dropBefore))
            timeline += (item.outTime - item.inTime) * 2
        }
        var plan = ReadPlan(ranges: [], leadIn: leadIn, clips: ranges)
        plan.anchor = anchor
        plan.startShift = shift
        return plan
    }

    func stream(_ plan: ReadPlan, to output: FileHandle, maxBytes: Int?, tap: SubtitleTap?, cancel: () -> Bool) throws {
        let chunkUnits = 160                                  // about 1 MB
        var written = 0
        // A plan that is joined to others (a merge) is placed on the common time line by `timelineStart`.
        let shift = plan.timelineStart.map { $0 - plan.anchor } ?? 0
        for range in plan.clips {
            var timeline = TransportTimeline(offset: range.offset + shift, dropBefore: range.dropBefore,
                                             cut: range.tailEnd > range.endPacket ? range.endPacket : nil,
                                             endTime: range.endTime, videoPID: range.videoPID)
            if !range.prefix.isEmpty {
                do { try output.write(contentsOf: range.prefix) } catch { return }
            }
            var unit = range.firstUnit
            let endUnit = (range.tailEnd + bdPacketsPerUnit - 1) / bdPacketsPerUnit
            var firstChunk = true
            while unit < endUnit {
                if cancel() { return }
                var data = try disc.readUnits(clip: range.clip, first: unit, count: min(chunkUnits, endUnit - unit))
                if data.isEmpty { break }
                // The last chunk stops at the packet where the tail ends.
                let packetsInChunk = data.count / bdPacketSize
                if unit * bdPacketsPerUnit + packetsInChunk > range.tailEnd {
                    data = data.prefix(max(0, range.tailEnd - unit * bdPacketsPerUnit) * bdPacketSize)
                }
                if timeline.needs(chunkAt: unit * bdPacketsPerUnit, count: data.count / bdPacketSize, isFirstChunk: firstChunk) {
                    data = timeline.apply(to: data, firstPacket: unit * bdPacketsPerUnit)
                }
                firstChunk = false
                do { try output.write(contentsOf: data) } catch { return }
                unit += max(1, packetsInChunk / bdPacketsPerUnit)
                written += data.count
                if let maxBytes, written >= maxBytes { return }
            }
        }
    }

    /// Blu-ray subtitles are copied by ffmpeg itself, so there is nothing to collect on the way.
    func clocks(for plan: ReadPlan) -> [SubtitleTap.Clock?] { [] }

    // MARK: Seeking

    /// The first keyframe at or after `target` (for a copy that starts on a keyframe), nil when there is none.
    private func seekForward(_ clip: BluRayClip, target: Int64) -> (spn: Int, pts: Int64)? {
        let entries = clip.entries
        var i = entries.firstIndex { $0.pts + 511 >= target - 1 } ?? entries.count
        while i < entries.count {
            let exact = exactPTS(clip, spn: entries[i].spn) ?? entries[i].pts
            if exact >= target - 1 { return (entries[i].spn, exact) }
            i += 1
        }
        return nil
    }

    /// Where to begin reading so that decoding can start at or before `target` (a clip time at 90 kHz): the last
    /// keyframe that is not later, and that keyframe's exact time.
    private func seekStart(_ clip: BluRayClip, target: Int64) -> (spn: Int, pts: Int64) {
        let entries = clip.entries
        guard !entries.isEmpty else { return (0, clip.start * 2) }
        // The stored times lack their lowest 9 bits, so the real time lies up to 511 ticks later.
        var i = entries.lastIndex { $0.pts <= target } ?? 0
        var exact = exactPTS(clip, spn: entries[i].spn) ?? entries[i].pts
        while i > 0, exact > target + 1 {
            i -= 1
            exact = exactPTS(clip, spn: entries[i].spn) ?? entries[i].pts
        }
        return (entries[i].spn, exact)
    }

    /// Where the picture of an item ends and where its tail ends: the first keyframe at or after `target` (a clip
    /// time at 90 kHz) and the one after that. Sound and subtitles of the item's last moments travel behind the next
    /// keyframe, so reading goes on to the second one (`TransportTimeline` passes on only what belongs to the item).
    /// Both are the end of the clip when there is no such keyframe.
    private func endPackets(_ clip: BluRayClip, target: Int64) -> (end: Int, tailEnd: Int) {
        let entries = clip.entries
        guard !entries.isEmpty else { return (clip.packets, clip.packets) }
        var i = entries.firstIndex { $0.pts + 511 >= target } ?? entries.count
        while i < entries.count, let exact = exactPTS(clip, spn: entries[i].spn), exact < target { i += 1 }
        guard i < entries.count else { return (clip.packets, clip.packets) }
        return (entries[i].spn, i + 1 < entries.count ? entries[i + 1].spn : clip.packets)
    }

    /// The picture's own time stamp, read from the PES header in the packet where the keyframe begins.
    private func exactPTS(_ clip: BluRayClip, spn: Int) -> Int64? {
        guard let data = try? disc.readUnits(clip: clip.name, first: spn / bdPacketsPerUnit, count: 1) else { return nil }
        let b = [UInt8](data)
        let o = (spn % bdPacketsPerUnit) * bdPacketSize + 4
        guard o + 188 <= b.count, b[o] == 0x47, b[o + 1] & 0x40 != 0 else { return nil }
        var p = o + 4
        let adaptation = (b[o + 3] >> 4) & 3
        if adaptation & 2 != 0 { p += 1 + Int(b[p]) }
        guard adaptation & 1 != 0, p + 14 <= o + 188, b[p] == 0, b[p + 1] == 0, b[p + 2] == 1, b[p + 7] & 0x80 != 0 else { return nil }
        let t = p + 9
        return Int64((b[t] >> 1) & 7) << 30 | Int64(b[t + 1]) << 22 | Int64(b[t + 2] >> 1) << 15 | Int64(b[t + 3]) << 7 | Int64(b[t + 4] >> 1)
    }

    /// The most recent PAT and PMT before `unit` (up to 128 units back), as source packets. A read that begins at a
    /// keyframe in the middle of a clip would otherwise reach ffmpeg before it has heard which streams exist.
    private func programPackets(_ clip: BluRayClip, before unit: Int) -> Data {
        let back = min(unit, 128)
        guard let data = try? disc.readUnits(clip: clip.name, first: unit - back, count: back) else { return Data() }
        var tables: [Int: [(start: Int, first: Bool)]] = [0: [], clip.pmtPID: []]
        for i in 0..<(data.count / bdPacketSize) {
            let o = data.startIndex + i * bdPacketSize + 4
            guard data[o] == 0x47 else { continue }
            let pid = Int(data[o + 1] & 0x1F) << 8 | Int(data[o + 2])
            if tables[pid] != nil { tables[pid]!.append((i * bdPacketSize, data[o + 1] & 0x40 != 0)) }
        }
        var out = Data()
        for pid in [0, clip.pmtPID] {
            // The latest table starts at the last packet that begins a section; any packets after it continue it.
            guard let list = tables[pid], let last = list.lastIndex(where: { $0.first }) else { continue }
            for packet in list[last...] { out.append(data[(data.startIndex + packet.start)..<(data.startIndex + packet.start + bdPacketSize)]) }
        }
        return out
    }
}
