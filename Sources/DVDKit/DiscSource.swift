import DiskArbitration
import Foundation

/// Tells which step a long job (loading a disc, ripping) has reached: a short title and, for a step that can take a while,
/// what it is doing and why. May be called from any thread; the window shows the steps in its stage box.
public typealias StageReport = @Sendable (_ title: String, _ detail: String?) -> Void

/// Finds DVDs and Blu-rays (mounted discs, VIDEO_TS / BDMV folders, ISO images) and turns them into `DVDDisc`s.
public enum DiscSource {
    private static let imageExtensions: Set<String> = ["iso", "img", "dmg", "cdr", "toast"]

    /// Mounted volumes that contain a VIDEO_TS or BDMV folder.
    public static func mountedDiscs() -> [URL] {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey],
                                                            options: [.skipHiddenVolumes]) ?? []
        return volumes.filter { DVDFiles.find($0, "VIDEO_TS") != nil || DVDFiles.find($0, "BDMV") != nil }
    }

    /// Whether `error` is macOS refusing to let this app read something: the privacy permission for removable volumes (or
    /// for Documents, Desktop...) that was refused or never answered, or plain file permissions.
    public static func isPermissionDenied(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain, e.code == NSFileReadNoPermissionError { return true }
        if e.domain == NSPOSIXErrorDomain, e.code == Int(EPERM) || e.code == Int(EACCES) { return true }
        if let underlying = e.userInfo[NSUnderlyingErrorKey] as? NSError { return isPermissionDenied(underlying) }
        return false
    }

    /// Discs in an optical drive whose files macOS will not let this app list. `mountedDiscs()` cannot see these: a folder
    /// it may not read looks the same as one without a VIDEO_TS in it, so without this the disc just never shows up.
    /// Only optical volumes are probed, so no permission question is raised for an unrelated USB disk.
    public static func accessDeniedVolumes() -> [URL] {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        return volumes.filter { volume in
            guard isOpticalVolume(volume) else { return false }
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: volume.path)
                return false
            } catch {
                return isPermissionDenied(error)
            }
        }
    }

    /// Accepts a mounted disc, a folder that contains VIDEO_TS or BDMV, a VIDEO_TS or BDMV folder itself, or an ISO image.
    public static func open(_ url: URL, stage: StageReport? = nil) throws -> DVDDisc {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw DVDError.notADVD("\(url.lastPathComponent) does not exist")
        }

        var mountPoint: URL?
        var root = url
        var name = url.lastPathComponent
        if !isDirectory.boolValue {
            guard imageExtensions.contains(url.pathExtension.lowercased()) else {
                throw DVDError.notADVD("choose a DVD or Blu-ray folder, a disc or an ISO image")
            }
            stage?("Mounting the disc image", "Attaches the image read-only; the file is not changed")
            mountPoint = try mountImage(url)
            root = mountPoint!
            name = url.deletingPathExtension().lastPathComponent
        } else if ["VIDEO_TS", "BDMV"].contains(where: { url.lastPathComponent.caseInsensitiveCompare($0) == .orderedSame }) {
            root = url.deletingLastPathComponent()
            name = root.lastPathComponent
        }

        do {
            // DVDFiles.find treats a folder it may not list as an empty one, which would end in "no VIDEO_TS or BDMV folder".
            // Say what is really wrong.
            stage?("Opening the disc", nil)
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: root.path)
            } catch {
                if isPermissionDenied(error) { throw DVDError.accessDenied(name) }
            }
            if let bdmv = DVDFiles.find(root, "BDMV") {
                stage?("Reading the Blu-ray playlists", "Also checks whether the disc is encrypted")
                let env = ProcessInfo.processInfo.environment
                let (bluray, titles, access) = try BluRayAccess.open(root: root, bdmv: bdmv) { text in
                    if env["DVDRIPPER_DEBUG"] != nil { try? FileHandle.standardError.write(contentsOf: Data("[bluray] \(text)\n".utf8)) }
                }
                return DVDDisc(name: blurayName(root: bdmv, fallback: cleanName(name)), videoTS: bdmv, titles: titles, mountPoint: mountPoint,
                               access: access, reader: nil, kind: .bluray, bluray: bluray, isVolume: isVolume(root))
            }
            guard let videoTS = DVDFiles.find(root, "VIDEO_TS") else {
                throw DVDError.notADVD("no VIDEO_TS or BDMV folder in \(root.lastPathComponent)")
            }
            stage?("Reading titles and chapters", nil)
            let titles = try IFOParser.parseTitles(videoTS: videoTS)
            // Only the places the feature-length titles play are tested (a disc of nothing but short titles: all of it).
            // libdvdread opens the image file itself, or the mounted disc / folder.
            let (access, reader) = ProtectionCheck.evaluate(videoTS: videoTS, source: isDirectory.boolValue ? root : url,
                                                            plan: ProtectionCheck.samplePlan(titles), stage: stage)
            return DVDDisc(name: cleanName(name), videoTS: videoTS, titles: titles, mountPoint: mountPoint, access: access, reader: reader,
                           isVolume: isVolume(root))
        } catch {
            if let mountPoint { unmount(mountPoint) }
            throw error
        }
    }

    /// The disc's name: the folder, volume or image name, unless that says nothing (BDMV, DISC...), in which case the
    /// title the disc gives itself in BDMV/META/DL/bdmt_*.xml.
    private static func blurayName(root bdmv: URL, fallback: String) -> String {
        let generic: Set<String> = ["bdmv", "bd", "bdrom", "bluray", "blu-ray", "disc", "video", "dvd", "untitled"]
        guard generic.contains(fallback.lowercased()) || fallback.isEmpty else { return fallback }
        guard let meta = DVDFiles.find(bdmv, "META"), let dl = DVDFiles.find(meta, "DL") else { return fallback }
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dl.path)) ?? []).filter { $0.lowercased().hasPrefix("bdmt_") }
        for file in files.sorted(by: { ($0.lowercased() == "bdmt_eng.xml" ? 0 : 1, $0) < ($1.lowercased() == "bdmt_eng.xml" ? 0 : 1, $1) }) {
            guard let text = try? String(contentsOf: dl.appendingPathComponent(file), encoding: .utf8),
                  let open = text.range(of: "<di:name>"), let close = text.range(of: "</di:name>", range: open.upperBound..<text.endIndex) else { continue }
            let title = text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { return title }
        }
        return fallback
    }

    /// Disc labels are padded with spaces to 32 characters ("DEJA_VU_ESP      "); they are no part of the name.
    private static func cleanName(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Whether `root` is a mounted volume (a disc in a drive, an image mounted by this app) and not just a folder.
    private static func isVolume(_ root: URL) -> Bool {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
        return volumes.contains { $0.standardizedFileURL.path == root.standardizedFileURL.path }
    }

    /// Whether the volume at `url` is a CD, DVD or BD in an optical drive, as opposed to a disk or stick that only
    /// holds a disc folder. Only such a volume is ever ejected by the app.
    public static func isOpticalVolume(_ url: URL) -> Bool {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
              let description = DADiskCopyDescription(disk) as? [String: Any],
              let kind = description[kDADiskDescriptionMediaKindKey as String] as? String else { return false }
        return kind.contains("CD") || kind.contains("DVD") || kind.contains("BD")
    }

    static func mountImage(_ image: URL) throws -> URL {
        let mounts = FileManager.default.temporaryDirectory.appendingPathComponent("dvdripper-mounts", isDirectory: true)
        try FileManager.default.createDirectory(at: mounts, withIntermediateDirectories: true)
        let (out, status) = try run("/usr/bin/hdiutil", ["attach", image.path, "-readonly", "-nobrowse", "-noverify",
                                                         "-noautoopen", "-plist", "-mountrandom", mounts.path])
        guard status == 0,
              let plist = try? PropertyListSerialization.propertyList(from: out, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let path = entities.compactMap({ $0["mount-point"] as? String }).first else {
            throw DVDError.notADVD("\(image.lastPathComponent) could not be opened as a disc image")
        }
        return URL(fileURLWithPath: path)
    }

    static func unmount(_ mountPoint: URL) {
        _ = try? run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force"])
    }

    private static func run(_ executable: String, _ arguments: [String]) throws -> (Data, Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (data, process.terminationStatus)
    }
}
