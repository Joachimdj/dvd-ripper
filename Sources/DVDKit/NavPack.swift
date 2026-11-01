import Foundation

/// The navigation pack that opens every video block (VOBU) of a DVD title: a sector holding a PCI packet and a DSI packet.
/// The DSI says where the block ends and where the next block's navigation pack is, which is how a player reads a disc:
/// it follows these pointers and never touches sectors that lie between the blocks. Some discs put deliberately
/// unreadable sectors in such gaps, to break programs that read straight through; a rip that follows the pointers is
/// not troubled by them.
///
/// Layout (libdvdread's dsi_t): the DSI packet starts at byte 0x400 of the sector (start code, length, sub-stream id 0x01,
/// then the data). In the data: dsi_gi (32 bytes, `vobu_ea` at 8), sml_pbi (148), sml_agli (54), vobu_sri (168), whose
/// `next_vobu` is at 314 and `prev_vobu` at 318 (30-bit sector distances; 0x3FFFFFFF means none).
struct NavPack: Equatable {
    /// This nav pack's sector, and the last sector of its block (both from the start of the title set's VOB data).
    let sector: Int
    let end: Int
    /// The sector of the next block's nav pack, when the pointer is usable (it lies after this block's end).
    let next: Int?
    /// Distance back to the previous block's nav pack, as this pack states it.
    let back: Int?
    /// The pointer words as stored (for the diagnostic), and the block's VOB and cell ids.
    let rawNext: Int
    let rawBack: Int
    /// The block says it is the last of its cell (the next pointer holds the explicit "end of cell" value).
    var endsCell: Bool { rawNext & 0x3FFF_FFFF == 0x3FFF_FFFF }
    let vobID: Int
    let cellID: Int

    private static let none = 0x3FFF_FFFF

    /// Reads a nav pack from the sector at byte offset `index` of `data`; nil when it is not one, or its numbers make no sense.
    init?(_ data: Data, at index: Int, sector: Int) {
        guard index >= 0, index + sectorSize <= data.count else { return nil }
        let b = data.startIndex + index
        guard data[b] == 0, data[b + 1] == 0, data[b + 2] == 1, data[b + 3] == 0xBA, data[b + 17] == 0xBB,
              data[b + 38] == 0, data[b + 39] == 0, data[b + 40] == 1, data[b + 41] == 0xBF,
              data[b + 1024] == 0, data[b + 1025] == 0, data[b + 1026] == 1, data[b + 1027] == 0xBF, data[b + 1030] == 0x01 else { return nil }
        func u32(_ o: Int) -> Int {
            Int(data[b + o]) << 24 | Int(data[b + o + 1]) << 16 | Int(data[b + o + 2]) << 8 | Int(data[b + o + 3])
        }
        let ea = u32(1031 + 8)
        // A block holds at least its nav pack and some data, and fits in a few thousand sectors (about a second of video).
        guard ea >= 1, ea < 20_000 else { return nil }
        let nextWord = u32(1031 + 314), backWord = u32(1031 + 318)
        let nextRaw = nextWord & Self.none, backRaw = backWord & Self.none
        rawNext = nextWord
        rawBack = backWord
        vobID = Int(data[b + 1031 + 24]) << 8 | Int(data[b + 1031 + 25])
        cellID = Int(data[b + 1031 + 27])
        self.sector = sector
        end = sector + ea
        next = nextRaw == Self.none || nextRaw <= ea || nextRaw > 1 << 22 ? nil : sector + nextRaw
        back = backRaw == Self.none || backRaw == 0 || backRaw > 1 << 22 ? nil : backRaw
    }
}

extension DVDDisc {
    /// A diagnostic: what each sector of a range is (navigation pack, video, sound, subtitles, padding, other), as runs.
    /// Reads every sector of the range, one at a time, and stops at the first it cannot read.
    public func sectorMap(title: DVDTitle, from: Int, to: Int) throws -> [String] {
        let set = try VOBSet(videoTS: videoTS, vts: title.vts, reader: reader)
        func kind(_ d: Data) -> String {
            let b = d.startIndex
            guard d.count >= sectorSize else { return "short" }
            if d.allSatisfy({ $0 == 0xFF }) { return "all 0xFF" }
            if d.allSatisfy({ $0 == 0 }) { return "all zero" }
            guard d[b] == 0, d[b + 1] == 0, d[b + 2] == 1, d[b + 3] == 0xBA else {
                return String(format: "not a pack: %02x %02x %02x %02x", d[b], d[b + 1], d[b + 2], d[b + 3])
            }
            if d[b + 17] == 0xBB {
                if let nav = NavPack(d, at: 0, sector: 0) { return "NAV (block of \(nav.end + 1) sectors)" }
                return "nav-like pack, numbers not usable (raw ea \(Int(d[b + 1039]) << 24 | Int(d[b + 1040]) << 16 | Int(d[b + 1041]) << 8 | Int(d[b + 1042])))"
            }
            let p = b + 14 + Int(d[b + 13] & 7)
            guard d[p] == 0, d[p + 1] == 0, d[p + 2] == 1 else { return "pack without PES" }
            switch d[p + 3] {
            case 0xE0...0xEF: return "video"
            case 0xC0...0xDF: return "MPEG audio"
            case 0xBE: return "padding"
            case 0xBF: return "private 2"
            case 0xBD:
                let sub = d[p + 9 + Int(d[p + 8])]
                switch sub {
                case 0x80...0x87: return "AC-3 audio"
                case 0x88...0x8F: return "DTS audio"
                case 0xA0...0xA7: return "LPCM audio"
                case 0x20...0x3F: return "subtitles"
                default: return String(format: "private 1 (0x%02x)", sub)
                }
            default: return String(format: "stream 0x%02x", d[p + 3])
            }
        }
        var lines: [String] = []
        var runKind = "", runStart = from
        func flush(_ end: Int) { if !runKind.isEmpty { lines.append("  \(runStart)\(end > runStart ? " to \(end)" : ""): \(runKind)\(end > runStart ? " (\(end - runStart + 1) sectors)" : "")") } }
        for sector in from...to {
            let k: String
            do { k = kind(try set.read(sector: sector, count: 1)) } catch {
                flush(sector - 1)
                lines.append("  \(sector): COULD NOT BE READ (\(error.localizedDescription)); stopping")
                return lines
            }
            if k != runKind { flush(sector - 1); runKind = k; runStart = sector }
        }
        flush(to)
        return lines
    }

    /// A diagnostic: follows the navigation pointers of a title's first cell and describes what it finds (block sizes, gaps
    /// between blocks, whether the back pointers agree). Reads one sector per block, so it is quick and light on the drive.
    ///
    /// With `sequential`, the next block is taken to start right after this one's end (instead of where the pointer says),
    /// and nothing at or after sector `until` is read: for looking at stretches known to be readable.
    public func navigationWalk(title: DVDTitle, steps: Int, cell: Int = 1, sequential: Bool = false, until: Int = Int.max) throws -> [String] {
        guard cell >= 1, cell <= title.cells.count else { return ["The title has \(title.cells.count) cells; there is no cell \(cell)."] }
        let first = title.cells[cell - 1]
        let set = try VOBSet(videoTS: videoTS, vts: title.vts, reader: reader)
        var lines = ["Title set \(title.vts), cell \(cell) of \(title.cells.count) (sectors \(first.firstSector) to \(first.lastSector)); following the navigation pointers:"]
        var sector = first.firstSector
        var previous: NavPack?
        var gaps = 0, gapSectors = 0, blocks = 0
        for _ in 0..<steps {
            let data: Data
            do { data = try set.read(sector: sector, count: 1) } catch {
                lines.append("  sector \(sector): could not be read (\(error.localizedDescription))")
                break
            }
            guard let nav = NavPack(data, at: 0, sector: sector) else {
                lines.append("  sector \(sector): not a navigation pack (or its numbers make no sense)")
                break
            }
            blocks += 1
            var text = "  sector \(sector): block of \(nav.end - sector + 1) sectors (to \(nav.end)); vob \(nav.vobID) cell \(nav.cellID); raw next 0x\(String(nav.rawNext, radix: 16)), back 0x\(String(nav.rawBack, radix: 16))"
            if nav.endsCell, nav.end < first.lastSector {
                text += "  <-- marked as the END OF THE CELL, but the cell table says it runs to \(first.lastSector) (\(first.lastSector - nav.end) sectors more, never played)"
            }
            if let next = nav.next {
                let gap = next - (nav.end + 1)
                text += ", next block at \(next)"
                if gap > 0 { text += "  <-- gap of \(gap) sector\(gap == 1 ? "" : "s") (\(nav.end + 1) to \(next - 1)) never read"; gaps += 1; gapSectors += gap }
            } else {
                text += ", no next block"
            }
            if let previous, previous.next == sector {
                text += nav.back == sector - previous.sector ? "; back pointer agrees" : "; BACK POINTER DISAGREES (\(nav.back.map(String.init) ?? "none") instead of \(sector - previous.sector))"
            }
            lines.append(text)
            previous = nav
            if sequential {
                sector = nav.end + 1
                guard sector < until, sector <= first.lastSector else { break }
            } else {
                guard let next = nav.next, next <= first.lastSector else { break }
                sector = next
            }
        }
        lines.append("\(blocks) blocks followed, \(gaps) gaps (\(gapSectors) sectors) between them.")
        return lines
    }
}
