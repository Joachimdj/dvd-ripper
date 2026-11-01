import Foundation

/// "Rip to DVD folder" and "Rip to ISO": copies the disc as it is, without re-encoding.
public enum DiscCopier {
    /// Folders at the top of a Blu-ray disc that belong to it.
    private static let blurayFolders: Set<String> = ["BDMV", "CERTIFICATE", "AACS", "BDSVM", "AUXDATA", "BDAV"]

    /// Encrypted Blu-rays are decrypted while ripping to a video file; copying their files would give an encrypted copy
    /// that needs the keys again, so a folder or image copy is for discs that are not encrypted.
    private static func checkCopyable(_ disc: DVDDisc) throws {
        if disc.isProtected { throw disc.lockedError }
        if disc.kind == .bluray, disc.access == .unlocked {
            throw DVDError.message("This Blu-ray is encrypted. A folder or image copy would still be encrypted; rip it to MKV instead, which decrypts it on the way.")
        }
    }

    /// Copies VIDEO_TS (and AUDIO_TS) into a new folder named after the disc; for a Blu-ray the BDMV folder and its companions.
    public static func copyFolder(_ disc: DVDDisc, into directory: URL, cancel: CancelToken,
                                  progress: @escaping (Double) -> Void) throws -> URL {
        try checkCopyable(disc)
        if disc.kind == .bluray { return try copyBluRay(disc, into: directory, cancel: cancel, progress: progress) }
        let destination = Ripper.uniqueURL(directory, disc.name, "")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let sources = [disc.videoTS] + (DVDFiles.find(disc.root, "AUDIO_TS").map { [$0] } ?? [])
        var files: [(source: URL, target: URL, size: Int)] = []
        for folder in sources {
            let target = destination.appendingPathComponent(folder.lastPathComponent.uppercased(), isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where !name.hasPrefix(".") {
                let url = folder.appendingPathComponent(name)
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int ?? 0
                files.append((url, target.appendingPathComponent(name.uppercased()), size))
            }
        }
        let total = max(1, files.reduce(0) { $0 + $1.size })
        var done = 0
        do {
            for file in files {
                FileManager.default.createFile(atPath: file.target.path, contents: nil)
                if let reader = disc.reader, let place = vobPlace(file.source.lastPathComponent),
                   try copyUnscrambled(place, disc: disc, reader: reader, to: file.target, cancel: cancel, advance: {
                       done += $0
                       progress(Double(done) / Double(total))
                   }) {
                    continue
                }
                let reader = try FileHandle(forReadingFrom: file.source)
                let writer = try FileHandle(forWritingTo: file.target)
                defer { try? reader.close(); try? writer.close() }
                while let chunk = try reader.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
                    if cancel.isCancelled { throw DVDError.cancelled }
                    if ProtectionCheck.isScrambled(chunk) { throw DVDError.copyProtected }
                    try writer.write(contentsOf: chunk)
                    done += chunk.count
                    progress(Double(done) / Double(total))
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        progress(1)
        return destination
    }

    // MARK: Blu-ray

    private static func copyBluRay(_ disc: DVDDisc, into directory: URL, cancel: CancelToken,
                                   progress: @escaping (Double) -> Void) throws -> URL {
        let fm = FileManager.default
        var files: [(source: URL, relative: String, size: Int)] = []
        let rootPath = disc.root.standardizedFileURL.path
        for name in try fm.contentsOfDirectory(atPath: disc.root.path) where blurayFolders.contains(name.uppercased()) {
            guard let walker = fm.enumerator(at: disc.root.appendingPathComponent(name),
                                             includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { continue }
            for case let url as URL in walker {
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values?.isRegularFile == true, !url.lastPathComponent.hasPrefix(".") else { continue }
                files.append((url, String(url.standardizedFileURL.path.dropFirst(rootPath.count + 1)), values?.fileSize ?? 0))
            }
        }
        guard !files.isEmpty else { throw DVDError.message("There is nothing to copy.") }

        let destination = Ripper.uniqueURL(directory, disc.name, "")
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let total = max(1, files.reduce(0) { $0 + $1.size })
        var done = 0
        do {
            for file in files {
                let target = destination.appendingPathComponent(file.relative)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                fm.createFile(atPath: target.path, contents: nil)
                let reader = try FileHandle(forReadingFrom: file.source)
                let writer = try FileHandle(forWritingTo: target)
                defer { try? reader.close(); try? writer.close() }
                while let chunk = try reader.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
                    if cancel.isCancelled { throw DVDError.cancelled }
                    try writer.write(contentsOf: chunk)
                    done += chunk.count
                    progress(Double(done) / Double(total))
                }
            }
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
        progress(1)
        return destination
    }

    // MARK: Unlocked discs

    private struct VOBPlace {
        let title: Int      // title set number; 0 is the disc's own menu
        let menu: Bool
        let part: Int?      // k of VTS_nn_k.VOB for title VOBs
    }

    /// Which part of the disc a VOB file holds (VIDEO_TS.VOB, VTS_nn_0.VOB menus, VTS_nn_k.VOB titles).
    private static func vobPlace(_ fileName: String) -> VOBPlace? {
        let name = fileName.uppercased()
        if name == "VIDEO_TS.VOB" { return VOBPlace(title: 0, menu: true, part: nil) }
        guard name.count == 12, name.hasPrefix("VTS_"), name.hasSuffix(".VOB"),
              let set = Int(name.dropFirst(4).prefix(2)), let k = Int(name.dropFirst(7).prefix(1)) else { return nil }
        return VOBPlace(title: set, menu: k == 0, part: k == 0 ? nil : k)
    }

    /// Writes one VOB file with its sectors read through libdvdread. Returns false when the file should be
    /// copied byte for byte instead (a menu the library can't give us).
    private static func copyUnscrambled(_ place: VOBPlace, disc: DVDDisc, reader: DVDReader, to target: URL,
                                        cancel: CancelToken, advance: (Int) -> Void) throws -> Bool {
        var first = 0
        var count: Int
        let set: VOBSet?
        if place.menu {
            guard let size = reader.sectors(title: place.title, menu: true) else { return false }
            count = size
            set = nil
        } else {
            let vobs = try VOBSet(videoTS: disc.videoTS, vts: place.title, reader: reader)
            guard let range = vobs.partRange(place.part ?? 1) else { return false }
            first = range.first
            count = range.sectors
            set = vobs
        }
        let writer = try FileHandle(forWritingTo: target)
        defer { try? writer.close() }
        let chunk = 2048
        var offset = 0
        while offset < count {
            if cancel.isCancelled { throw DVDError.cancelled }
            let n = min(chunk, count - offset)
            let data: Data
            if let set {
                data = try set.read(sector: first + offset, count: n)
            } else if let menu = reader.read(title: place.title, menu: true, sector: offset, count: n) {
                data = menu
            } else {
                throw DVDError.copyProtected
            }
            if data.isEmpty { throw DVDError.copyProtected }
            if ProtectionCheck.isScrambled(data) { throw DVDError.copyProtected }
            try writer.write(contentsOf: data)
            offset += data.count / sectorSize
            advance(data.count)
        }
        return true
    }

    /// Builds a UDF disc image (.iso) of VIDEO_TS (and AUDIO_TS) with hdiutil.
    public static func makeISO(_ disc: DVDDisc, into directory: URL, cancel: CancelToken,
                               progress: @escaping (Double) -> Void) throws -> URL {
        try checkCopyable(disc)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let output = Ripper.uniqueURL(directory, disc.name, "iso")

        // hdiutil images a whole folder (it does not follow links). Use the disc's root when it holds nothing
        // but the DVD folders; otherwise copy just those folders to a temporary place first.
        let visible = ((try? FileManager.default.contentsOfDirectory(atPath: disc.root.path)) ?? []).filter { !$0.hasPrefix(".") }
        var source = disc.root
        var staging: URL?
        defer { if let staging { try? FileManager.default.removeItem(at: staging) } }
        let copyShare = 0.4
        var base = 0.0
        let own: Set<String> = disc.kind == .bluray ? blurayFolders : ["VIDEO_TS", "AUDIO_TS"]
        if disc.reader != nil || !Set(visible.map { $0.uppercased() }).isSubset(of: own) {
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("iso-\(UUID().uuidString)", isDirectory: true)
            staging = temporary
            source = try copyFolder(disc, into: temporary, cancel: cancel) { progress($0 * copyShare) }
            base = copyShare
        }

        // `hdiutil create -fs UDF` writes <name>.cdr, a plain UDF image that is an ISO by another name.
        // (`makehybrid` needs Apple's DiscRecording layer, which can hang; this path does not.)
        let target = output.deletingPathExtension()
        let produced = target.appendingPathExtension("cdr")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = ["create", "-srcfolder", source.path, "-fs", "UDF", "-volname", String(disc.name.prefix(30)),
                             "-format", "UDTO", "-ov", "-puppetstrings", target.path]
        let out = Pipe(), errors = Pipe()
        process.standardOutput = out
        process.standardError = errors
        // hdiutil reports "PERCENT:nn.nn" lines; the buffer is only touched from this handler.
        var pending = ""
        out.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            pending += String(decoding: data, as: UTF8.self)
            while let newline = pending.firstIndex(of: "\n") {
                let line = pending[..<newline]
                pending.removeSubrange(...newline)
                if line.hasPrefix("PERCENT:"), let percent = Double(line.dropFirst(8)), percent >= 0 {
                    progress(base + (1 - base) * min(0.99, percent / 100))
                }
            }
        }
        try process.run()
        while process.isRunning {
            if cancel.isCancelled { process.terminate(); break }
            Thread.sleep(forTimeInterval: 0.2)
        }
        process.waitUntilExit()
        out.fileHandleForReading.readabilityHandler = nil
        if cancel.isCancelled {
            try? FileManager.default.removeItem(at: produced)
            throw DVDError.cancelled
        }
        guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: produced.path) else {
            try? FileManager.default.removeItem(at: produced)
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw DVDError.message("Could not create the ISO image: \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        try FileManager.default.moveItem(at: produced, to: output)
        progress(1)
        return output
    }
}
