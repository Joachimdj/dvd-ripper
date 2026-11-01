import DVDKit
import Foundation

// A small command-line front end to DVDKit, handy for scripting and for testing without the app.
//   dvdtool scan  <disc|VIDEO_TS|BDMV|iso> [--all]               (--all also lists Blu-ray playlists that were hidden, and why)
//   dvdtool rip   <disc|VIDEO_TS|iso> --title N [--profile id] [--out dir] [--start s] [--end s] [--audio N]
//                 [--crop L,T,R,B] [--watermark text] [--merge 1,2,3]
//                 [--audio 0,1] [--subs 0,1]                        (tracks to keep; subtitles need MKV)
//                 [--plex "Title" [--year 2006] [--extra]]     (Plex folder and file names)
//   dvdtool crop  <disc|VIDEO_TS|iso> [--title N] [--at seconds]     (detect black bars)\n//   dvdtool libs                         (are libdvdread / libdvdcss / libaacs and a KEYDB.cfg found?)
//   [--keydb path/to/KEYDB.cfg]          (Blu-ray: key file for AACS-encrypted discs; you supply it)
//                 [--skip N]                                     (DVD: leave out up to N unreadable sectors instead of stopping)
//   dvdtool navwalk <disc> [--title N] [--cell C] [--steps K] [--sequential --until SECTOR]  (diagnostic: follow the video blocks' navigation pointers, show gaps)
//   dvdtool sectormap <disc> [--title N] --from S --to S  (diagnostic: what each sector of a range is)
//   dvdtool hold  <disc> [seconds]       (loads a disc like the app, waits, reads again, waits: to check that the drive is let go)
//   dvdtool profiles

func fail(_ message: String) -> Never {
    try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
    exit(1)
}

func option(_ name: String, in args: [String]) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

// Piping into `head` must not kill the program before it has detached the disc image it mounted.
signal(SIGPIPE, SIG_IGN)

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else {
    fail("usage: dvdtool scan|rip|profiles ...")
}

if command == "profiles" {
    for group in ProfileGroup.allCases {
        print("\(group.rawValue):")
        for p in OutputProfile.inGroup(group) { print("  \(p.id.padding(toLength: 14, withPad: " ", startingAt: 0)) \(p.name)") }
    }
    exit(0)
}

if let keydb = option("--keydb", in: args) { BluRayKeys.keyDatabasePath = keydb }

if command == "libs" {
    let info = DVDLibraries.status()
    print("libdvdread: \(info.libdvdread ?? "not found")")
    print("libdvdcss:  \(info.libdvdcss ?? "not found")")
    if info.libdvdread == nil || info.libdvdcss == nil { print("install with: brew install libdvdread libdvdcss") }
    let bluray = BluRayLibraries.status()
    print("libaacs:    \(bluray.libaacs ?? "not found")   (Blu-ray AACS; install with: \(BluRayKeys.installCommand))")
    print("KEYDB.cfg:  \(bluray.keyDatabase ?? "not found")   (looked in \(BluRayKeys.defaultLocations.joined(separator: ", ")))")
    exit(0)
}

guard args.count >= 2 else { fail("usage: dvdtool \(command) <disc|VIDEO_TS|iso> ...") }
let disc: DVDDisc
do { disc = try DiscSource.open(URL(fileURLWithPath: args[1])) } catch { fail("error: \(error.localizedDescription)") }
defer { disc.close() }

switch command {
case "scan":
    let status: String
    switch disc.access {
    case .direct: status = ""
    case .unlocked: status = disc.kind == .bluray ? "  [encrypted (AACS), unlocked through libaacs]" : "  [copy-protected, unlocked through libdvdread/libdvdcss]"
    case .locked(let installed): status = installed ? "  [COPY-PROTECTED: could not be unlocked]" : "  [COPY-PROTECTED: libdvdread/libdvdcss not installed]"
    case .needsKeys(let lock): status = "\n  [ENCRYPTED (AACS)] " + BluRayKeys.message(for: lock)
    case .unsupported(let text): status = "\n  [NOT SUPPORTED] " + text
    }
    print("\(disc.name): \(disc.titles.count) \(disc.kind == .bluray ? "playlists" : "titles")\(status)")
    if disc.kind == .bluray, let id = disc.discID { print("  Blu-ray disc ID (AACS): \(id)") }
    for t in disc.titles {
        if let bd = t.bluray {
            print("\n\(t.name)  \(t.details)")
            func ticks(_ t: Int64) -> String { String(format: "%.3f", Double(t) / 45_000) }
            print("  clips: \(bd.items.map { "\($0.clip) [\(ticks($0.inTime))-\(ticks($0.outTime))s]" }.joined(separator: " "))")
        } else {
            print("\n\(t.name)  VTS \(t.vts)/\(t.ttn)  \(t.details)")
            print("  cells: \(t.cells.map { "\($0.firstSector)-\($0.lastSector)" }.joined(separator: " "))")
        }
        print("  chapters: \(t.chapters.map { formatDuration($0.start) }.joined(separator: " "))")
        for a in t.audio { print("  audio    0x\(String(a.streamID, radix: 16)): \(a.label)") }
        for s in t.subtitles { print("  subtitle 0x\(String(s.streamID, radix: 16)): \(s.label)") }
    }
    if args.contains("--all"), !disc.hiddenPlaylists.isEmpty {
        print("\nhidden playlists:")
        for h in disc.hiddenPlaylists { print("  \(String(format: "%05d", h.playlist))  \(formatDuration(h.seconds))  \(h.reason)") }
    }

case "navwalk":
    let n = option("--title", in: args).flatMap { Int($0) } ?? disc.mainTitle?.number ?? 1
    guard let title = disc.titles.first(where: { $0.number == n }) else { fail("no title \(n)") }
    let steps = option("--steps", in: args).flatMap { Int($0) } ?? 60
    let cell = option("--cell", in: args).flatMap { Int($0) } ?? 1
    let until = option("--until", in: args).flatMap { Int($0) } ?? Int.max
    do { for line in try disc.navigationWalk(title: title, steps: steps, cell: cell, sequential: args.contains("--sequential"), until: until) { print(line) } } catch { fail("error: \(error.localizedDescription)") }

case "sectormap":
    // A diagnostic: what each sector of a range is. Reads them all, so keep the range to places known to be readable.
    let n = option("--title", in: args).flatMap { Int($0) } ?? disc.mainTitle?.number ?? 1
    guard let title = disc.titles.first(where: { $0.number == n }),
          let from = option("--from", in: args).flatMap({ Int($0) }), let to = option("--to", in: args).flatMap({ Int($0) }), to >= from else {
        fail("usage: dvdtool sectormap <disc> [--title N] --from SECTOR --to SECTOR")
    }
    do { for line in try disc.sectorMap(title: title, from: from, to: to) { print(line) } } catch { fail("error: \(error.localizedDescription)") }

case "hold":
    // A diagnostic: while a disc is loaded macOS can't eject it if this program still has the drive open. The drive is
    // let go after a few idle seconds and reopened by the next read; `lsof -p <pid>` shows when.
    guard let ripper = try? Ripper(disc: disc), let title = disc.mainTitle else { fail("error: ffmpeg not found") }
    let pause = (args.count > 2 ? Double(args[2]) : nil) ?? 15
    print("loaded \(disc.name); idle for \(Int(pause)) s ...")
    fflush(stdout)
    Thread.sleep(forTimeInterval: pause)
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        do {
            let probe = try await ripper.probe(title)
            print("read again: \(probe.video?.width ?? 0)x\(probe.video?.height ?? 0), \(probe.audio.count) audio track(s); idle for \(Int(pause)) s ...")
        } catch { print("read again failed: \(error.localizedDescription)") }
        fflush(stdout)
        semaphore.signal()
    }
    semaphore.wait()
    Thread.sleep(forTimeInterval: pause)
    print("done")

case "crop":
    guard let ripper = try? Ripper(disc: disc) else { fail("error: ffmpeg not found") }
    let n = option("--title", in: args).flatMap { Int($0) } ?? disc.mainTitle?.number ?? 1
    let at = option("--at", in: args).flatMap { Double($0) } ?? 5
    guard let title = disc.titles.first(where: { $0.number == n }) else { fail("no title \(n)") }
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        do {
            let c = try await ripper.detectCrop(title: title, at: at)
            print("crop margins  left \(c.left)  top \(c.top)  right \(c.right)  bottom \(c.bottom)")
        } catch { print("error: \(error.localizedDescription)") }
        semaphore.signal()
    }
    semaphore.wait()

case "rip":
    guard let profile = OutputProfile.named(option("--profile", in: args) ?? "mp4-h264") else {
        fail("unknown profile (see: dvdtool profiles)")
    }
    let outDir = URL(fileURLWithPath: option("--out", in: args) ?? FileManager.default.currentDirectoryPath)
    let ripper: Ripper
    do { ripper = try Ripper(disc: disc) } catch { fail("error: \(error.localizedDescription)") }

    // Plex layout: Movies/Title (Year)/Title (Year).ext; --extra puts the title in the movie's "Other" folder.
    var naming: PlexNaming?
    if let title = option("--plex", in: args) {
        naming = PlexNaming(title: title, year: option("--year", in: args).flatMap { Int($0) })
    }
    let asExtra = args.contains("--extra")
    let skipLimit = option("--skip", in: args).flatMap { Int($0) } ?? 0

    var settings = profile.settings
    if let value = option("--crf", in: args), let crf = Int(value) { settings.crf = crf }
    if let value = option("--height", in: args), let h = Int(value) { settings.resolution = .maxHeight(h) }
    if let value = option("--fps", in: args), let fps = Double(value) { settings.frameRate = fps }
    if args.contains("--hw") { settings.hardwareAcceleration = true }

    func item(for number: Int) -> RipItem {
        guard let title = disc.titles.first(where: { $0.number == number }) else { fail("no title \(number)") }
        var edit = EditOptions()
        if let v = option("--start", in: args), let s = Double(v) { edit.trimStart = s }
        if let v = option("--end", in: args), let e = Double(v) { edit.trimEnd = e }
        if let v = option("--crop", in: args) {
            let n = v.split(separator: ",").compactMap { Int($0) }
            if n.count == 4 { edit.crop = CropMargins(left: n[0], top: n[1], right: n[2], bottom: n[3]) }
        }
        if let v = option("--watermark", in: args) { edit.watermark.text = v }
        if let v = option("--brightness", in: args), let b = Double(v) { edit.brightness = b }
        if let v = option("--rotate", in: args), let r = Int(v), let rotation = Rotation(rawValue: r) { edit.rotation = rotation }
        // --audio 0,1 and --subs 0,2 pick tracks by their position in `dvdtool scan` (1st = 0).
        func picks<T>(_ flag: String, from list: [T], id: (T) -> Int) -> [Int] {
            guard let v = option(flag, in: args) else { return [] }
            return v.split(separator: ",").compactMap { Int($0) }.filter { $0 >= 0 && $0 < list.count }.map { id(list[$0]) }
        }
        let audio = picks("--audio", from: title.audio, id: \.streamID)
        let subtitles = picks("--subs", from: title.subtitles, id: \.streamID)
        return RipItem(title: title, edit: edit, audioStreamIDs: audio, subtitleStreamIDs: subtitles)
    }

    // Ctrl-C stops the rip cleanly (partial output is removed) instead of killing the process mid-write.
let cancelToken = CancelToken()
signal(SIGINT, SIG_IGN)
let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
interrupt.setEventHandler { cancelToken.cancel() }
interrupt.resume()

var last = -1
    let progress: (Double) -> Void = { p in
        let percent = Int(p * 100)
        if percent != last { last = percent; try? FileHandle.standardError.write(contentsOf: Data("\r  \(percent)%".utf8)) }
    }
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        do {
            let url: URL
            if profile.container == .iso {
                url = try DiscCopier.makeISO(disc, into: outDir, cancel: cancelToken, progress: progress)
            } else if profile.container == .folder {
                url = try DiscCopier.copyFolder(disc, into: outDir, cancel: cancelToken, progress: progress)
            } else if let list = option("--merge", in: args) {
                let items = list.split(separator: ",").compactMap { Int($0) }.map(item(for:))
                let outcome = try await ripper.ripMerged(items, profile: profile, settings: settings, outputDir: outDir,
                                                         naming: naming, skipLimit: skipLimit, onSkip: { try? FileHandle.standardError.write(contentsOf: Data("\n  skipped an unreadable sector (\($0) so far)\n".utf8)) },
                                                         cancel: cancelToken, progress: progress)
                url = outcome.url
                if let text = outcome.warning { try? FileHandle.standardError.write(contentsOf: Data("\nWARNING: \(text)\n".utf8)) }
                if let text = outcome.passedOverNote { try? FileHandle.standardError.write(contentsOf: Data("\nNote: \(text)\n".utf8)) }
            } else {
                guard let n = option("--title", in: args).flatMap({ Int($0) }) ?? disc.mainTitle?.number else { fail("no title") }
                let outcome = try await ripper.rip(item(for: n), profile: profile, settings: settings, outputDir: outDir,
                                                   naming: naming, asExtra: asExtra, skipLimit: skipLimit, onSkip: { try? FileHandle.standardError.write(contentsOf: Data("\n  skipped an unreadable sector (\($0) so far)\n".utf8)) },
                                                   cancel: cancelToken, progress: progress)
                url = outcome.url
                if let text = outcome.warning { try? FileHandle.standardError.write(contentsOf: Data("\nWARNING: \(text)\n".utf8)) }
                if let text = outcome.passedOverNote { try? FileHandle.standardError.write(contentsOf: Data("\nNote: \(text)\n".utf8)) }
            }
            print("\n→ \(url.path)")
        } catch {
            var text = "\nerror: \(error.localizedDescription)\n"
            if let advice = (error as? DVDError)?.advice, !advice.isEmpty { text += "\nWhat to try:\n" + advice.map { "  - " + $0 }.joined(separator: "\n") + "\n" }
            try? FileHandle.standardError.write(contentsOf: Data(text.utf8))
            exit(2)
        }
        semaphore.signal()
    }
    semaphore.wait()

default:
    fail("unknown command \(command)")
}
