import Foundation

let sectorSize = 2048

/// The VTS_nn_1.VOB … VTS_nn_9.VOB files of one title set, addressed as one run of 2048-byte sectors.
/// With a `DVDReader` the sectors come from libdvdread (unscrambled); otherwise straight from the files.
final class VOBSet {
    /// Test hook: DVDRIPPER_FAKE_BAD_SECTORS="1:700,1:701" makes those sectors (title set:sector) unreadable through libdvdread,
    /// the way a damaged disc would, so that skipping can be tested on a disc that is fine.
    private static let fakeBad: [(vts: Int, sector: Int)] = {
        (ProcessInfo.processInfo.environment["DVDRIPPER_FAKE_BAD_SECTORS"] ?? "").split(separator: ",").compactMap { pair in
            let n = pair.split(separator: ":").compactMap { Int($0) }
            return n.count == 2 ? (n[0], n[1]) : nil
        }
    }()

    private struct Part { let url: URL; let first: Int; let sectors: Int }
    private let parts: [Part]
    private let vts: Int
    private let reader: DVDReader?
    private var handles: [Int: FileHandle] = [:]
    let totalSectors: Int

    init(videoTS: URL, vts: Int, reader: DVDReader? = nil) throws {
        var parts: [Part] = []
        var next = 0
        for n in 1...9 {
            guard let url = DVDFiles.find(videoTS, String(format: "VTS_%02d_%d.VOB", vts, n)),
                  let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int else { continue }
            parts.append(Part(url: url, first: next, sectors: size / sectorSize))
            next += size / sectorSize
        }
        guard !parts.isEmpty else { throw DVDError.notADVD("VTS_\(String(format: "%02d", vts))_1.VOB is missing") }
        self.parts = parts
        self.vts = vts
        self.reader = reader
        totalSectors = reader?.sectors(title: vts) ?? next
    }

    /// First sector and length of VTS_nn_k.VOB inside the set (k from 1).
    func partRange(_ k: Int) -> (first: Int, sectors: Int)? {
        k >= 1 && k <= parts.count ? (parts[k - 1].first, parts[k - 1].sectors) : nil
    }

    deinit { handles.values.forEach { try? $0.close() } }

    /// Reads up to `count` sectors starting at `sector`; shorter near the end of the set.
    func read(sector: Int, count: Int) throws -> Data {
        if let reader {
            if sector >= totalSectors { return Data() }
            if let bad = Self.fakeBad.first(where: { $0.vts == vts && $0.sector >= sector && $0.sector < sector + count }) {
                throw DVDError.unreadable("sector \(bad.sector) of title set \(vts)")
            }
            guard let data = reader.read(title: vts, sector: sector, count: min(count, totalSectors - sector)) else {
                // libdvdread unscrambles or fails; a failure of the drive is not the disc being locked.
                throw DVDError.unreadable("sector \(sector) of title set \(vts)")
            }
            return data
        }
        var result = Data()
        var s = sector
        var left = count
        while left > 0, let index = parts.firstIndex(where: { s >= $0.first && s < $0.first + $0.sectors }) {
            let part = parts[index]
            let n = min(left, part.first + part.sectors - s)
            let handle: FileHandle
            if let existing = handles[index] { handle = existing } else {
                handle = try FileHandle(forReadingFrom: part.url)
                handles[index] = handle
            }
            try handle.seek(toOffset: UInt64((s - part.first) * sectorSize))
            guard let chunk = try handle.read(upToCount: n * sectorSize), !chunk.isEmpty else { break }
            result.append(chunk)
            s += chunk.count / sectorSize
            left -= chunk.count / sectorSize
            if chunk.count < n * sectorSize { break }
        }
        return result
    }
}

enum ProtectionCheck {
    /// CSS-scrambled sectors carry a non-zero scrambling-control field in the first PES header.
    static func isScrambled(_ data: Data) -> Bool {
        let base = data.startIndex
        var offset = 0
        while offset + sectorSize <= data.count {
            let s = base + offset
            // Pack header followed directly by an audio/video/private-stream-1 PES packet. Navigation packs
            // (system header, 0xBB) and padding are skipped: their bytes at 0x14 mean something else.
            let stream = data[s + 17]
            if data[s] == 0, data[s + 1] == 0, data[s + 2] == 1, data[s + 3] == 0xBA,
               data[s + 14] == 0, data[s + 15] == 0, data[s + 16] == 1,
               stream == 0xBD || (0xC0...0xEF).contains(stream),
               data[s + 0x14] & 0x30 != 0 {
                return true
            }
            offset += sectorSize
        }
        return false
    }

    /// Whether video sectors look like MPEG-2 rather than noise. CSS scrambles everything after the first 128
    /// bytes of a sector; real video there is full of `00 00 01` start codes (a slice every macroblock row),
    /// which random data practically never contains. This catches a wrong key whose output has the
    /// "scrambled" flag cleared and would otherwise be ripped as damaged video.
    static func looksIntact(_ data: Data) -> Bool {
        let (video, plausible) = intactnessCounts(data)
        // Wrongly unscrambled data is noise: a start code turns up by chance in about 1 sector in 10,000. Real video at a
        // high bitrate has slices longer than a sector, so only a minority of its sectors hold one (13% on a Sony disc),
        // which is why the test is "a few" and not "most".
        return video < 8 || plausible >= 3
    }

    /// How many sectors of `data` are MPEG-2 video packs, and how many of those hold a start code after the first 128 bytes.
    static func intactnessCounts(_ data: Data) -> (video: Int, plausible: Int) {
        let base = data.startIndex
        var video = 0, plausible = 0
        var offset = 0
        while offset + sectorSize <= data.count {
            let s = base + offset
            if data[s] == 0, data[s + 1] == 0, data[s + 2] == 1, data[s + 3] == 0xBA,
               data[s + 14] == 0, data[s + 15] == 0, data[s + 16] == 1, (0xE0...0xEF).contains(data[s + 17]) {
                video += 1
                var i = s + 128
                while i + 2 < s + sectorSize {
                    if data[i + 2] > 1 { i += 3; continue }          // skip ahead: cannot start a code here
                    if data[i] == 0, data[i + 1] == 0, data[i + 2] == 1 { plausible += 1; break }
                    i += 1
                }
            }
            offset += sectorSize
        }
        return (video, plausible)
    }

    /// A navigation pack: pack header, system header, then the PCI packet (private stream 2) at byte 38.
    static func isNavigationPack(_ bytes: [UInt8], at o: Int) -> Bool {
        bytes[o + 17] == 0xBB && bytes[o + 38] == 0 && bytes[o + 39] == 0 && bytes[o + 40] == 1 && bytes[o + 41] == 0xBF
    }

    /// A place on the disc to test: `count` sectors from `sector` of title set `vts`.
    struct Sample {
        let vts: Int
        let sector: Int
        let count: Int
    }

    /// Where to test, for a disc whose titles are known: four places spread over the longest title of each title set that
    /// holds a feature-length title, inside the cells the title really plays. Nothing else is touched: the start of a VOB
    /// file, menus and padding are not part of the film, some discs make them unreadable on purpose, and a drive spends
    /// minutes on each sector it cannot read (it can't be ejected meanwhile). nil when no title is long enough.
    static func samplePlan(_ titles: [DVDTitle]) -> [Sample]? {
        var longest: [Int: DVDTitle] = [:]
        for title in titles where title.duration >= 30 && !title.cells.isEmpty {
            if longest[title.vts].map({ $0.duration < title.duration }) ?? true { longest[title.vts] = title }
        }
        var plan: [Sample] = []
        for (vts, title) in longest.sorted(by: { $0.key < $1.key }) {
            let total = title.cells.reduce(0) { $0 + max(0, $1.lastSector - $1.firstSector + 1) }
            for fraction in [0.0, 0.25, 0.5, 0.75] {
                var offset = Int(Double(max(0, total - 256)) * fraction)
                for cell in title.cells {
                    let size = cell.lastSector - cell.firstSector + 1
                    if offset < size {
                        plan.append(Sample(vts: vts, sector: cell.firstSector + offset, count: min(256, size - offset)))
                        break
                    }
                    offset -= max(0, size)
                }
            }
        }
        return plan.isEmpty ? nil : plan
    }

    /// Reads the places in `plan` (or, without one, four places in every title set) and says whether the data is
    /// scrambled, unreadable or not video. A read error counts as protected: that is how macOS reports locked sectors of
    /// a commercial disc. With a `reader` the samples come through libdvdread, which tells whether it really does return
    /// unscrambled data.
    static func isProtected(videoTS: URL, reader: DVDReader? = nil, plan: [Sample]? = nil) -> Bool {
        let debug = ProcessInfo.processInfo.environment["DVDRIPPER_DEBUG"] != nil
        func note(_ text: @autoclosure () -> String) {
            if debug { try? FileHandle.standardError.write(contentsOf: Data("[unlock] \(text())\n".utf8)) }
        }
        let how = reader == nil ? "as files" : "through libdvdread"
        var samples = plan ?? []
        if plan == nil {
            for vts in 1...99 where DVDFiles.find(videoTS, String(format: "VTS_%02d_1.VOB", vts)) != nil {
                guard let set = try? VOBSet(videoTS: videoTS, vts: vts, reader: reader) else {
                    note("VTS \(vts): could not open the title set \(how)")
                    continue
                }
                for fraction in [0.0, 0.25, 0.5, 0.75] {
                    samples.append(Sample(vts: vts, sector: max(0, Int(Double(set.totalSectors - 256) * fraction)), count: 256))
                }
            }
        }
        var sets: [Int: VOBSet] = [:]
        var unreadable = 0
        for sample in samples {
            if sets[sample.vts] == nil { sets[sample.vts] = try? VOBSet(videoTS: videoTS, vts: sample.vts, reader: reader) }
            guard let set = sets[sample.vts] else {
                note("VTS \(sample.vts): could not open the title set \(how)")
                continue
            }
            do {
                let data = try set.read(sector: sample.sector, count: sample.count)
                if isScrambled(data) { note("VTS \(sample.vts) sector \(sample.sector) \(how): still carries the scrambled flag"); return true }
                if reader != nil, !looksIntact(data) {
                    let counts = intactnessCounts(data)
                    note("VTS \(sample.vts) sector \(sample.sector) \(how): \(counts.video) video sectors in the sample, only \(counts.plausible) hold a start code")
                    return true
                }
            } catch {
                // Through libdvdread a failed read is damage (a dirty or scratched spot), not the disc being locked: the
                // rip can still skip or stop there, with the right explanation. Only when nothing could be read is the disc
                // reported as locked. Read as files, an error is how macOS reports locked sectors.
                if reader != nil, case DVDError.unreadable = error {
                    note("VTS \(sample.vts) sector \(sample.sector) \(how): unreadable, left to the rip (\(error.localizedDescription))")
                    unreadable += 1
                    continue
                }
                note("VTS \(sample.vts) sector \(sample.sector) \(how): read failed (\(error.localizedDescription))")
                return true
            }
        }
        if unreadable > 0, unreadable == samples.count {
            note("nothing could be read through libdvdread")
            return true
        }
        return false
    }

    /// Decides how a disc can be read: straight from its files, through libdvdread/libdvdcss, or not at all.
    /// `source` is what libdvdread opens: the mounted disc or folder, or the ISO file itself.
    static func evaluate(videoTS: URL, source: URL, plan: [Sample]? = nil,
                         stage: StageReport? = nil) -> (access: DiscAccess, reader: DVDReader?) {
        let env = ProcessInfo.processInfo.environment
        stage?("Checking for copy protection", "Reads a few small samples from the film")
        func note(_ text: @autoclosure () -> String) {
            if env["DVDRIPPER_DEBUG"] != nil { try? FileHandle.standardError.write(contentsOf: Data("[unlock] \(text())\n".utf8)) }
        }
        // DVDRIPPER_FORCE_LIBRARY=1 sends even unprotected discs through libdvdread (for testing that path).
        let forced = env["DVDRIPPER_FORCE_LIBRARY"] != nil
        let directlyProtected = isProtected(videoTS: videoTS, plan: plan)
        note("source \(source.path); readable as files: \(!directlyProtected); forced: \(forced)")
        if !forced, !directlyProtected { return (.direct, nil) }
        guard let library = DVDReadLibrary.load() else {
            note("libdvdread not found")
            return (.locked(libraryInstalled: false), nil)
        }
        note("libdvdread \(library.libdvdreadPath), libdvdcss \(library.libdvdcssPath ?? "not found")")
        // The disc's keys are fetched when the first sector is read through the library, which is inside the check below:
        // on some drives that takes a minute or more, and nothing else is visible meanwhile.
        stage?("Unlocking with libdvdcss", "Fetches the disc's keys and checks that the data is intact. Some drives need a minute or more")
        guard let reader = library.makeReader(path: source.path) else {
            note("libdvdread could not open the source")
            return (.locked(libraryInstalled: true), nil)
        }
        let stillProtected = isProtected(videoTS: videoTS, reader: reader, plan: plan)
        note("data through libdvdread still scrambled, unreadable or damaged: \(stillProtected)")
        return stillProtected ? (.locked(libraryInstalled: true), nil) : (.unlocked, reader)
    }
}

public struct SectorRange: Equatable {
    public var first: Int
    public var last: Int
    /// Index of the cell in the title this range belongs to.
    public var cell: Int = 0
}

/// Which sectors (DVD) or clip stretches (Blu-ray) to feed ffmpeg for a time range of a title, and how far into that
/// data the range begins.
public struct ReadPlan {
    public var ranges: [SectorRange]
    /// Seconds between the first byte we feed and the requested start (use as `-ss` on the output).
    public var leadIn: TimeInterval
    /// Blu-ray: the clip stretches, in playback order (a DVD plan uses `ranges`).
    var clips: [BDRange] = []
    /// Blu-ray: clip time (90 kHz) of the first item's in-time, where this plan's time line begins.
    var anchor: Int64 = 0
    /// Blu-ray: set to place the plan's start elsewhere on a common time line (merged titles); nil keeps it.
    var timelineStart: Int64?
    /// Blu-ray, copying: how much later than asked the data begins (the first keyframe after the start), in seconds.
    var startShift: TimeInterval = 0

    var isEmpty: Bool { ranges.isEmpty && clips.isEmpty }
}

/// What `Ripper` needs from the reader of one title, for DVDs (`TitleReader`) and Blu-rays (`BluRayTitleReader`).
protocol TitleSource: AnyObject {
    /// `snapToKeyframe` is for copying the picture without re-encoding (Blu-ray): the data then begins at the first
    /// keyframe at or after `start`, with sound before it left out, instead of at the keyframe before `start`.
    func plan(from start: TimeInterval, to end: TimeInterval?, snapToKeyframe: Bool) -> ReadPlan
    /// Writes the planned data to `output`. Returns quietly when the reader of the pipe has gone away (ffmpeg stops
    /// early once it has what it needs). Throws when the data is scrambled or encrypted and could not be unlocked.
    func stream(_ plan: ReadPlan, to output: FileHandle, maxBytes: Int?, tap: SubtitleTap?, cancel: () -> Bool) throws
    /// DVD subtitles are collected from the stream; this says where each range starts in time.
    func clocks(for plan: ReadPlan) -> [SubtitleTap.Clock?]
}

extension TitleSource {
    func plan(from start: TimeInterval) -> ReadPlan { plan(from: start, to: nil, snapToKeyframe: false) }
    func plan(from start: TimeInterval, to end: TimeInterval?) -> ReadPlan { plan(from: start, to: end, snapToKeyframe: false) }
}

/// Streams a DVD title's sectors, in playback order, into ffmpeg's stdin.
public final class TitleReader: TitleSource {
    let title: DVDTitle
    private let vob: VOBSet

    init(title: DVDTitle, videoTS: URL, reader: DVDReader? = nil) throws {
        self.title = title
        vob = try VOBSet(videoTS: videoTS, vts: title.vts, reader: reader)
    }

    func plan(from start: TimeInterval, to end: TimeInterval?, snapToKeyframe: Bool) -> ReadPlan { plan(from: start, to: end) }

    public func plan(from start: TimeInterval, to end: TimeInterval? = nil) -> ReadPlan {
        let stop = end ?? title.duration
        var ranges: [SectorRange] = []
        var leadIn: TimeInterval = 0
        for (cellIndex, cell) in title.cells.enumerated() where cell.start + cell.duration > start && cell.start < stop {
            var first = cell.firstSector
            if ranges.isEmpty {
                let into = max(0, start - cell.start)
                if into > 1.0, let sector = seek(cell, elapsed: into) {
                    first = sector.sector
                    leadIn = max(0, into - sector.elapsed)
                } else {
                    leadIn = into
                }
            }
            ranges.append(SectorRange(first: first, last: cell.lastSector, cell: cellIndex))
        }
        return ReadPlan(ranges: ranges, leadIn: leadIn)
    }

    /// How many unreadable sectors a stream may leave out before it gives up (0: none, the first one is an error). Only
    /// a rip sets this; previews and probes stop at the first.
    var maxSkips = 0
    /// Called with the number skipped so far, each time one more is left out.
    var onSkip: ((Int) -> Void)?
    private let skipLock = NSLock()
    private var skips: [(sector: Int, cell: Int)] = []
    /// Sectors the drive already gave up on: left out again without asking the drive (which would retry for minutes).
    private var knownBad = Set<Int>()

    /// The sectors left out so far, with their place in the title (seconds from its start).
    var skippedSectors: [SkippedSector] {
        skipLock.lock()
        defer { skipLock.unlock() }
        return skips.map { skip in
            let cell = title.cells[skip.cell]
            let size = Double(max(1, cell.lastSector - cell.firstSector + 1))
            return SkippedSector(titleSet: title.vts, sector: skip.sector,
                                 seconds: cell.start + cell.duration * Double(skip.sector - cell.firstSector) / size)
        }
    }

    /// The nav pack of the video block being read, and whether the reader is following the blocks' own pointers.
    private var nav: NavPack?
    private var walking = false
    /// The last sector to read of the cell in hand: the cell table's last sector, or earlier when the disc's own navigation data
    /// marks a block as the end of the cell. A player stops there and goes on with the next cell; some discs make the cell table
    /// claim thousands of sectors more, filled with zeros and unreadable sectors, to break programs that trust the table.
    private var cellLimit = Int.max
    /// Gaps between video blocks that were never read (not part of the film, so not damage): where each starts, and its length.
    /// Kept by position so that a gap passed twice (the probe at the start, then the rip) counts once.
    private var gaps: [Int: Int] = [:]
    var gapSectorsPassed: Int {
        skipLock.lock()
        defer { skipLock.unlock() }
        return gaps.values.reduce(0, +)
    }

    private func notePassed(_ from: Int, to next: Int) {
        skipLock.lock()
        gaps[from] = max(gaps[from] ?? 0, next - from)
        skipLock.unlock()
    }

    /// Writes the planned sectors to `output`. Returns quietly when the reader of the pipe has gone away
    /// (ffmpeg stops early once it has what it needs). Throws `.copyProtected` for scrambled data.
    ///
    /// When the drive gives up on a read, the stretch is read again one sector at a time. A sector that cannot be read and
    /// lies between two video blocks, by the navigation pointers, is not part of the film: the reader goes on at the next
    /// block, and from then on follows the blocks' pointers so that it never asks for a gap again. A sector inside a block
    /// is damage and is left out (up to `maxSkips`); the next few thousand sectors are then read in small pieces, since
    /// damage comes in patches.
    func stream(_ plan: ReadPlan, to output: FileHandle, maxBytes: Int? = nil, tap: SubtitleTap? = nil,
                cancel: () -> Bool) throws {
        let chunk = 512
        var written = 0
        var carefulUntil = -1
        walking = false
        for (rangeIndex, range) in plan.ranges.enumerated() {
            var s = range.first
            nav = nil
            cellLimit = range.last
            // The cell's first block says whether the cell really goes on to the cell table's last sector.
            if let first = try? vob.read(sector: range.first, count: 1) { trackNav(first, from: range.first) }
            if cellLimit < range.last { notePassed(cellLimit + 1, to: range.last + 1) }
            while s <= cellLimit {
                if cancel() { return }
                var want = min(s < carefulUntil ? 16 : chunk, cellLimit - s + 1)
                var atBlockStart = false
                if walking {
                    if let current = nav, s <= current.end {
                        want = min(want, current.end - s + 1)
                    } else {
                        // The end of a block: carry on at the next one, without reading whatever lies between.
                        if let last = nav, let next = last.next, next > s {
                            notePassed(s, to: next)
                            s = next
                            if s > cellLimit { break }
                        }
                        want = 1                  // the next nav pack alone, to learn how long its block is
                        atBlockStart = true
                    }
                }
                var data: Data
                var advance: Int
                do {
                    if maxSkips > 0, isKnownBad(s..<(s + want)) { throw DVDError.unreadable("a sector found unreadable earlier") }
                    data = try vob.read(sector: s, count: want)
                    advance = data.count / sectorSize
                    trackNav(data, from: s)
                } catch let error as DVDError {
                    guard case .unreadable = error else { throw error }
                    (data, advance) = try recover(from: s, count: want, cell: range.cell, cancel: cancel)
                    carefulUntil = s + want + 4096
                } catch {
                    throw DVDError.copyProtected
                }
                if atBlockStart, nav?.sector != s { walking = false }     // not a nav pack after all: read on sequentially
                // A block in what was just read may end the cell early: nothing after it is played.
                if s + advance > cellLimit + 1 {
                    advance = max(0, cellLimit + 1 - s)
                    data = data.prefix(advance * sectorSize)
                    notePassed(cellLimit + 1, to: range.last + 1)
                }
                if data.isEmpty, advance == 0 { break }
                if ProtectionCheck.isScrambled(data) { throw DVDError.copyProtected }
                tap?.process(data, rangeIndex: rangeIndex)
                do { try output.write(contentsOf: data) } catch { return }
                s += advance
                written += data.count
                if let maxBytes, written >= maxBytes { return }
            }
        }
    }

    /// Keeps `nav` at the last nav pack in what was just read. While following the pointers, a nav pack whose back pointer
    /// does not lead to the block we came from means the pointers cannot be trusted: back to reading in sequence.
    private func trackNav(_ data: Data, from first: Int) {
        var i = 0
        while i + sectorSize <= data.count {
            let b = data.startIndex + i
            if data[b + 17] == 0xBB, let found = NavPack(data, at: i, sector: first + i / sectorSize) {
                if walking, let previous = nav, previous.next == found.sector, let back = found.back, back != found.sector - previous.sector {
                    walking = false
                }
                nav = found
                // The first block of a cell to say "end of cell" before the cell table's last sector ends the cell there.
                if found.endsCell, found.end < cellLimit { cellLimit = found.end }
            }
            i += sectorSize
        }
    }

    /// Whether the nav pack that `current` points to is really there, and points back at `current`.
    private func confirmNext(_ current: NavPack) -> Bool {
        guard let next = current.next, let data = try? vob.read(sector: next, count: 1),
              let found = NavPack(data, at: 0, sector: next) else { return false }
        return found.back == next - current.sector
    }

    private func isKnownBad(_ range: Range<Int>) -> Bool {
        skipLock.lock()
        defer { skipLock.unlock() }
        return !knownBad.isEmpty && knownBad.contains { range.contains($0) }
    }

    /// "sectors 677 to 687 and sector 900", for messages.
    private func describeSkips() -> String {
        skipLock.lock()
        let sectors = Set(skips.map(\.sector)).sorted()
        skipLock.unlock()
        var ranges: [(Int, Int)] = []
        for sector in sectors {
            if let last = ranges.last, sector == last.1 + 1 { ranges[ranges.count - 1].1 = sector } else { ranges.append((sector, sector)) }
        }
        let parts = ranges.prefix(6).map { $0.0 == $0.1 ? "\($0.0)" : "\($0.0) to \($0.1)" }
        return parts.joined(separator: ", ") + (ranges.count > 6 ? ", and \(ranges.count - 6) more places" : "")
    }

    /// Reads `count` sectors one by one after the drive gave up on them together. Sectors in a gap between video blocks make
    /// the reader jump to the next block; other unreadable sectors are left out, within the limit. Returns what was read and how
    /// many sectors were passed (more than `count` after a jump; less only when cancelled or at the end of the set).
    private func recover(from start: Int, count: Int, cell: Int, cancel: () -> Bool) throws -> (Data, Int) {
        var out = Data()
        var passed = 0
        while passed < count, !cancel() {
            let p = start + passed
            if isKnownBad(p..<(p + 1)) {
                passed += 1
                continue
            }
            do {
                let one = try vob.read(sector: p, count: 1)
                if one.isEmpty { break }
                out.append(one)
                trackNav(one, from: p)
                if p >= cellLimit {          // the cell ends here: the rest of this stretch is not played
                    return (out, passed + 1)
                }
            } catch let error as DVDError {
                guard case .unreadable = error else { throw error }
                if let current = nav, p > current.end, let next = current.next, next > p, confirmNext(current) {
                    walking = true
                    notePassed(current.end + 1, to: next)
                    return (out, next - start)
                }
                guard maxSkips > 0 else { throw DVDError.unreadable("sector \(p) of title set \(title.vts)") }
                skipLock.lock()
                skips.append((p, cell))
                knownBad.insert(p)
                let total = skips.count
                skipLock.unlock()
                onSkip?(total)
                if total > maxSkips {
                    throw DVDError.message("The disc has more than \(maxSkips) unreadable sectors in this title (unreadable so far: sectors \(describeSkips()) of title set \(title.vts)), so it is too damaged to copy cleanly. Wipe the disc, try another drive, or allow more skipped sectors (the Skip setting); each one costs the drive minutes of retrying.")
                }
            } catch {
                throw DVDError.copyProtected
            }
            passed += 1
        }
        return (out, passed)
    }

    /// For each range of a plan: where its cell starts in the title and the time stamp of the cell's first picture.
    func clocks(for plan: ReadPlan) -> [SubtitleTap.Clock?] {
        plan.ranges.map { range in
            let cell = title.cells[range.cell]
            guard let base = videoPTS(from: cell.firstSector) else { return nil }
            return (cell.start, base)
        }
    }

    // MARK: Seeking inside a cell

    private var seekReadFailed = false

    /// Presentation time stamp (90 kHz) of the first video picture found at or after `sector`.
    /// The IFO cell times and ffmpeg's output clock are both presentation times, unlike the pack clock
    /// (SCR), which runs ahead of them by the video buffer delay.
    private func videoPTS(from sector: Int, within limit: Int = 96) -> Int64? {
        let data: Data
        do { data = try vob.read(sector: sector, count: limit) } catch {
            seekReadFailed = true      // a drive that fails here would fail again, minutes each time: the seek gives up
            return nil
        }
        let b = [UInt8](data)
        var o = 0
        while o + sectorSize <= b.count {
            if b[o] == 0, b[o + 1] == 0, b[o + 2] == 1, b[o + 3] == 0xBA, b[o + 4] & 0xC0 == 0x40 {
                let p = o + 14 + Int(b[o + 13] & 7)   // skip pack stuffing
                if b[p] == 0, b[p + 1] == 0, b[p + 2] == 1, (0xE0...0xEF).contains(b[p + 3]), b[p + 7] & 0x80 != 0 {
                    let t = p + 9
                    return Int64((b[t] >> 1) & 7) << 30 | Int64(b[t + 1]) << 22 | Int64(b[t + 2] >> 1) << 15
                        | Int64(b[t + 3]) << 7 | Int64(b[t + 4] >> 1)
                }
            }
            o += sectorSize
        }
        return nil
    }

    /// Finds the navigation pack (start of a VOBU, so decoding can begin cleanly) at or before the sector
    /// where `elapsed` seconds into the cell is reached, and how far into the cell that pack really is.
    private func seek(_ cell: DVDCell, elapsed: TimeInterval) -> (sector: Int, elapsed: TimeInterval)? {
        seekReadFailed = false
        guard let base = videoPTS(from: cell.firstSector) else { return nil }
        let target = base + Int64(elapsed * 90_000)
        var lo = cell.firstSector, hi = cell.lastSector
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if let value = videoPTS(from: mid), value <= target { lo = mid } else { hi = mid - 1 }
            if seekReadFailed { return nil }       // the caller then reads from the start of the cell
        }
        var sector = lo
        let back = max(cell.firstSector, lo - 1024)
        if let window = try? vob.read(sector: back, count: lo - back + 1) {
            let bytes = [UInt8](window)
            for i in stride(from: (bytes.count / sectorSize) - 1, through: 0, by: -1) {
                if ProtectionCheck.isNavigationPack(bytes, at: i * sectorSize) {
                    sector = back + i
                    break
                }
            }
        }
        guard let at = videoPTS(from: sector) else { return nil }
        return (sector, Double(max(0, at - base)) / 90_000)
    }
}
