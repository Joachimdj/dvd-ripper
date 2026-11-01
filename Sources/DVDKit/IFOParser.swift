import Foundation

/// Big-endian reader over an IFO file. An out-of-range read returns 0 and sets `overran`,
/// so a truncated or corrupt file is reported once instead of at every field access.
final class ByteReader {
    let bytes: [UInt8]
    private(set) var overran = false

    init(_ data: Data) { bytes = [UInt8](data) }

    func u8(_ o: Int) -> Int {
        guard o >= 0, o < bytes.count else { overran = true; return 0 }
        return Int(bytes[o])
    }
    func u16(_ o: Int) -> Int { u8(o) << 8 | u8(o + 1) }
    func u32(_ o: Int) -> Int { u16(o) << 16 | u16(o + 2) }
    func string(_ o: Int, _ n: Int) -> String {
        String(decoding: (0..<n).map { UInt8(u8(o + $0)) }, as: UTF8.self)
    }
}

enum DVDFiles {
    /// Case-insensitive lookup; discs mounted from UDF/ISO do not always keep the upper-case names.
    static func find(_ dir: URL, _ name: String) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        guard let match = items.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        return dir.appendingPathComponent(match)
    }
}

/// Reads VIDEO_TS.IFO and VTS_nn_0.IFO into `DVDTitle`s.
/// Layouts follow the DVD-Video structure as documented by libdvdread / dvd.sourceforge.net.
enum IFOParser {
    static func parseTitles(videoTS: URL) throws -> [DVDTitle] {
        guard let vmgURL = DVDFiles.find(videoTS, "VIDEO_TS.IFO") ?? DVDFiles.find(videoTS, "VIDEO_TS.BUP"),
              let vmgData = try? Data(contentsOf: vmgURL) else {
            throw DVDError.notADVD("VIDEO_TS.IFO is missing")
        }
        let vmg = ByteReader(vmgData)
        guard vmg.string(0, 12) == "DVDVIDEO-VMG" else { throw DVDError.badIFO("VIDEO_TS.IFO") }

        // TT_SRPT: one 12-byte entry per title, starting 8 bytes into the table.
        let table = vmg.u32(0xC4) * 2048
        let count = vmg.u16(table)
        guard table > 0, count > 0, count < 100 else { throw DVDError.badIFO("VIDEO_TS.IFO") }

        var sets: [Int: VTSInfo?] = [:]
        var titles: [DVDTitle] = []
        for i in 0..<count {
            let entry = table + 8 + 12 * i
            let angles = max(1, vmg.u8(entry + 1))
            let vtsNumber = vmg.u8(entry + 6)
            let ttn = vmg.u8(entry + 7)
            if sets[vtsNumber] == nil { sets[vtsNumber] = .some(VTSInfo(videoTS: videoTS, number: vtsNumber)) }
            guard let vts = sets[vtsNumber]!,
                  let title = vts.makeTitle(number: i + 1, ttn: ttn, angles: angles) else { continue }
            titles.append(title)
        }
        if vmg.overran { throw DVDError.badIFO("VIDEO_TS.IFO") }
        guard !titles.isEmpty else { throw DVDError.notADVD("no playable titles found") }
        return titles
    }
}

private struct VTSInfo {
    let r: ByteReader
    let number: Int

    init?(videoTS: URL, number: Int) {
        let ifo = String(format: "VTS_%02d_0.IFO", number)
        let bup = String(format: "VTS_%02d_0.BUP", number)
        guard let url = DVDFiles.find(videoTS, ifo) ?? DVDFiles.find(videoTS, bup),
              let data = try? Data(contentsOf: url) else { return nil }
        r = ByteReader(data)
        self.number = number
        guard r.string(0, 12) == "DVDVIDEO-VTS" else { return nil }
    }

    var isPAL: Bool { (r.u8(0x200) >> 4) & 3 == 1 }
    var aspect: String { (r.u8(0x200) >> 2) & 3 == 3 ? "16:9" : "4:3" }

    func makeTitle(number titleNumber: Int, ttn: Int, angles: Int) -> DVDTitle? {
        // VTS_PTT_SRPT lists, per title in this set, the chapters as (PGC, program) pairs.
        let ptt = r.u32(0xC8) * 2048
        let titleCount = r.u16(ptt)
        guard ptt > 0, ttn >= 1, ttn <= titleCount else { return nil }
        let start = r.u32(ptt + 8 + 4 * (ttn - 1))
        let end = ttn < titleCount ? r.u32(ptt + 8 + 4 * ttn) : r.u32(ptt + 4) + 1
        guard end > start, end - start <= 4 * 1000 else { return nil }
        var chapterRefs: [(pgc: Int, program: Int)] = []
        var o = start
        while o + 4 <= end {
            chapterRefs.append((r.u16(ptt + o), r.u16(ptt + o + 2)))
            o += 4
        }
        guard let first = chapterRefs.first else { return nil }

        // VTS_PGCIT: 8-byte search entries from offset 8, each pointing at a PGC.
        let pgcit = r.u32(0xCC) * 2048
        guard pgcit > 0, first.pgc >= 1, first.pgc <= r.u16(pgcit) else { return nil }
        let pgc = pgcit + r.u32(pgcit + 8 + 8 * (first.pgc - 1) + 4)

        let cellCount = r.u8(pgc + 3)
        let programCount = r.u8(pgc + 2)
        let duration = Self.time(r, pgc + 4)
        let cellOffset = r.u16(pgc + 0xE8)
        let programOffset = r.u16(pgc + 0xE6)
        guard cellCount > 0, cellOffset > 0, duration > 0 else { return nil }

        // Cell playback table: 24 bytes per cell.
        struct Raw { let first: Int; let last: Int; let duration: TimeInterval; let blockMode: Int; let blockType: Int }
        let raw: [Raw] = (0..<cellCount).map { i in
            let c = pgc + cellOffset + 24 * i
            return Raw(first: r.u32(c + 8), last: r.u32(c + 20), duration: Self.time(r, c + 4),
                       blockMode: r.u8(c) >> 6, blockType: (r.u8(c) >> 4) & 3)
        }

        // Multi-angle blocks list every angle's cells; keep the first angle only.
        var cells: [DVDCell] = []
        var startOfRaw = [TimeInterval](repeating: 0, count: raw.count)
        var elapsed: TimeInterval = 0
        var i = 0
        while i < raw.count {
            if raw[i].blockType == 1, raw[i].blockMode == 1 {
                var j = i
                while j < raw.count - 1, raw[j].blockMode != 3 { j += 1 }
                let perAngle = max(1, (j - i + 1) / angles)
                for k in i...j {
                    startOfRaw[k] = elapsed
                    if k - i < perAngle {
                        cells.append(DVDCell(number: k + 1, firstSector: raw[k].first, lastSector: raw[k].last,
                                             start: elapsed, duration: raw[k].duration))
                        elapsed += raw[k].duration
                    }
                }
                i = j + 1
            } else {
                startOfRaw[i] = elapsed
                cells.append(DVDCell(number: i + 1, firstSector: raw[i].first, lastSector: raw[i].last,
                                     start: elapsed, duration: raw[i].duration))
                elapsed += raw[i].duration
                i += 1
            }
        }
        cells = cells.filter { $0.lastSector >= $0.firstSector }
        guard !cells.isEmpty else { return nil }

        // Chapters: a program starts at its entry cell.
        var chapters: [DVDChapter] = []
        for (n, ref) in chapterRefs.enumerated() where ref.pgc == first.pgc && ref.program >= 1 && ref.program <= programCount {
            let entryCell = r.u8(pgc + programOffset + ref.program - 1)
            guard entryCell >= 1, entryCell <= raw.count else { continue }
            chapters.append(DVDChapter(number: n + 1, start: startOfRaw[entryCell - 1]))
        }

        return DVDTitle(number: titleNumber, vts: number, ttn: ttn, angles: angles, duration: duration,
                        chapters: chapters, cells: cells,
                        audio: audioStreams(pgc: pgc), subtitles: subtitleStreams(pgc: pgc),
                        aspect: aspect, isPAL: isPAL, palette: (0..<16).map { UInt32(truncatingIfNeeded: r.u32(pgc + 0xA4 + 4 * $0)) })
    }

    private func audioStreams(pgc: Int) -> [DVDAudioStream] {
        var out: [DVDAudioStream] = []
        for i in 0..<min(r.u8(0x203), 8) {
            let attr = 0x204 + 8 * i
            let control = r.u16(pgc + 0x0C + 2 * i)
            guard control & 0x8000 != 0 else { continue }
            let number = (control >> 8) & 7
            let codec: String, base: Int
            switch r.u8(attr) >> 5 {
            case 0: (codec, base) = ("AC-3", 0x80)
            case 2, 3: (codec, base) = ("MPEG", 0x1C0)
            case 4: (codec, base) = ("LPCM", 0xA0)
            case 6: (codec, base) = ("DTS", 0x88)
            default: (codec, base) = ("Audio", 0x80)
            }
            // Code extension (byte 5): 2 audio description, 3 and 4 director's commentary.
            let extra = r.u8(attr + 5)
            let purpose: DVDAudioStream.Purpose = (extra == 3 || extra == 4) ? .commentary : extra == 2 ? .descriptive : .normal
            out.append(DVDAudioStream(index: out.count, streamID: base + number, codec: codec,
                                      channels: (r.u8(attr + 1) & 7) + 1, language: language(at: attr + 2), purpose: purpose))
        }
        return out
    }

    private func subtitleStreams(pgc: Int) -> [DVDSubtitleStream] {
        var out: [DVDSubtitleStream] = []
        let wide = aspect == "16:9"
        for i in 0..<min(r.u8(0x255), 32) {
            let control = r.u32(pgc + 0x1C + 4 * i)
            guard control & 0x8000_0000 != 0 else { continue }
            let number = wide ? (control >> 16) & 0x1F : (control >> 24) & 0x1F
            // Code extension (byte 5): 5-7 closed captions, 9 forced, 13-15 director's comments.
            let extra = r.u8(0x256 + 6 * i + 5)
            let kind: DVDSubtitleStream.Kind = extra == 9 ? .forced : (5...7).contains(extra) ? .captions
                : (13...15).contains(extra) ? .commentary : .normal
            out.append(DVDSubtitleStream(index: out.count, streamID: 0x20 + number,
                                         language: language(at: 0x256 + 6 * i + 2), kind: kind))
        }
        return out
    }

    private func language(at o: Int) -> String? {
        let a = r.u8(o), b = r.u8(o + 1)
        guard (97...122).contains(a), (97...122).contains(b) else { return nil }
        return String(decoding: [UInt8(a), UInt8(b)], as: UTF8.self)
    }

    /// dvd_time_t: BCD hours, minutes, seconds, then frames with the frame rate in the top two bits.
    private static func time(_ r: ByteReader, _ o: Int) -> TimeInterval {
        func bcd(_ v: Int) -> Int { (v >> 4) * 10 + (v & 0xF) }
        let frames = r.u8(o + 3)
        let fps: Double = (frames >> 6) == 3 ? 30000.0 / 1001.0 : 25.0
        return Double(bcd(r.u8(o)) * 3600 + bcd(r.u8(o + 1)) * 60 + bcd(r.u8(o + 2)))
            + Double(bcd(frames & 0x3F)) / fps
    }
}
