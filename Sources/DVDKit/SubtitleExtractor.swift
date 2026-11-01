import Foundation

/// DVD subtitles are small bitmaps, not text. ffmpeg cannot reliably find them in a piped disc, and only Matroska can
/// store them. So they are taken out of the sectors as they stream by (no second pass over the disc), written as
/// VobSub (.idx + .sub), and muxed into the MKV once ffmpeg has finished.
final class SubtitleTap {
    final class Track {
        let stream: DVDSubtitleStream
        let subURL: URL
        let handle: FileHandle
        var written = 0
        var accepting = false
        var entries: [(ms: Int, position: Int)] = []

        init(stream: DVDSubtitleStream, subURL: URL, handle: FileHandle) {
            self.stream = stream
            self.subURL = subURL
            self.handle = handle
        }
    }

    typealias Clock = (start: TimeInterval, base: Int64)

    private var tracks: [Int: Track] = [:]          // by subpicture stream id
    private let order: [Track]
    private let clocks: [Clock?]
    private let trimStart: TimeInterval

    /// `clocks` has one entry per range the reader streams: where that cell starts in the title, and the
    /// presentation time stamp of its first picture. Together they turn a subtitle's stamp into a time in the output.
    init(streams: [DVDSubtitleStream], directory: URL, clocks: [Clock?], trimStart: TimeInterval) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var list: [Track] = []
        for (n, stream) in streams.enumerated() {
            let url = directory.appendingPathComponent("subtitle-\(n).sub")
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let track = Track(stream: stream, subURL: url, handle: try FileHandle(forWritingTo: url))
            tracks[stream.streamID] = track
            list.append(track)
        }
        order = list
        self.clocks = clocks
        self.trimStart = trimStart
    }

    /// Looks at every sector of a chunk; a private-stream-1 packet whose first byte is a wanted subpicture id is kept whole.
    func process(_ data: Data, rangeIndex: Int) {
        guard rangeIndex < clocks.count, let clock = clocks[rangeIndex] else { return }
        let b = [UInt8](data)
        var o = 0
        while o + sectorSize <= b.count {
            defer { o += sectorSize }
            guard b[o] == 0, b[o + 1] == 0, b[o + 2] == 1, b[o + 3] == 0xBA else { continue }
            let p = o + 14 + Int(b[o + 13] & 7)                       // skip pack stuffing
            guard p + 10 < o + sectorSize, b[p] == 0, b[p + 1] == 0, b[p + 2] == 1, b[p + 3] == 0xBD else { continue }
            let payload = p + 9 + Int(b[p + 8])
            guard payload < o + sectorSize, let track = tracks[Int(b[payload])] else { continue }

            // Only the first packet of a subtitle carries a time stamp; the rest follow it.
            if b[p + 7] & 0x80 != 0 {
                let t = p + 9
                let pts = Int64((b[t] >> 1) & 7) << 30 | Int64(b[t + 1]) << 22 | Int64(b[t + 2] >> 1) << 15
                    | Int64(b[t + 3]) << 7 | Int64(b[t + 4] >> 1)
                let seconds = clock.start + Double(pts - clock.base) / 90_000 - trimStart
                track.accepting = seconds > -2          // just before the start: show it from the start
                if track.accepting { track.entries.append((Int((max(0, seconds) * 1000).rounded()), track.written)) }
            }
            if track.accepting {
                try? track.handle.write(contentsOf: Data(b[o..<o + sectorSize]))
                track.written += sectorSize
            }
        }
    }

    /// Closes the files and returns the tracks that ended up with at least one subtitle, in disc order.
    func finish() -> [Track] {
        order.forEach { try? $0.handle.close() }
        return order.filter { !$0.entries.isEmpty }
    }
}

enum VobSub {
    /// DVD palette entries are 0x00YYCrCb; the .idx wants RGB.
    static func rgb(_ ycrcb: UInt32) -> String {
        let y = Double((ycrcb >> 16) & 0xFF) - 16, cr = Double((ycrcb >> 8) & 0xFF) - 128, cb = Double(ycrcb & 0xFF) - 128
        func clamp(_ v: Double) -> Int { Int(min(255, max(0, v.rounded()))) }
        let r = clamp(1.164 * y + 1.596 * cr)
        let g = clamp(1.164 * y - 0.813 * cr - 0.391 * cb)
        let b = clamp(1.164 * y + 2.018 * cb)
        return String(format: "%02x%02x%02x", r, g, b)
    }

    /// The index file ffmpeg's VobSub demuxer reads; the matching .sub is the raw packets. `index` is the track's
    /// subpicture stream number on the disc (stream id 0x21 is index 1): the demuxer picks packets by it.
    static func idx(width: Int, height: Int, palette: [UInt32], language: String?, index: Int,
                    entries: [(ms: Int, position: Int)]) -> String {
        var text = """
        # VobSub index file, v7 (do not modify this line!)
        size: \(width)x\(height)
        org: 0, 0
        scale: 100%, 100%
        alpha: 100%
        smooth: OFF
        fadein/out: 0, 0
        align: OFF at LEFT TOP
        time offset: 0
        forced subs: OFF
        palette: \(palette.prefix(16).map(rgb).joined(separator: ", "))
        custom colors: OFF, tridx: 0000, colors: 000000, 000000, 000000, 000000
        langidx: 0

        id: \(language ?? "xx"), index: \(index)

        """
        for entry in entries {
            let ms = entry.ms
            text += String(format: "timestamp: %02d:%02d:%02d:%03d, filepos: %09x\n",
                           ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000, entry.position)
        }
        return text
    }
}
