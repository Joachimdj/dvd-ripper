import DVDKit
import Foundation

// dvdtool: a command-line front end to DVDKit, for scripting and for testing without the app.
// `dvdtool help` lists every command and option.

let usage = """
dvdtool: rip DVDs and Blu-ray discs from the command line.

Usage:
  dvdtool <command> [<disc>] [options]

<disc> is a mounted disc, a VIDEO_TS or BDMV folder (or the folder that holds one), or an ISO image.
Blu-ray playlists are numbered as on the disc: PLAYLIST/00800.mpls is title 800.

Commands:
  scan <disc> [--all]         List titles with chapters, audio and subtitle tracks.
                              --all also lists the Blu-ray playlists that were hidden, and why.
  rip <disc> [options]        Rip a title, or merge several, to a file (options below).
  crop <disc> [--title N] [--at SECONDS]
                              Detect black bars.
  profiles                    List the output format ids for --profile.
  libs                        Show whether libdvdread, libdvdcss, libaacs and a KEYDB.cfg were found.
  help                        Show this text.

Rip options:
  --title N                   Title to rip (default: the longest).
  --profile ID                Output format (default: mp4-h264; see `dvdtool profiles`).
  --out DIR                   Output folder (default: the current folder).
  --start S  --end S          Trim to this stretch, in seconds.
  --crop L,T,R,B              Crop margins, in pixels.
  --watermark TEXT            Burn in a text watermark.
  --brightness B              Brightness, from -1 to 1.
  --rotate DEGREES            Rotate by 90, 180 or 270 degrees.
  --crf N  --height N  --fps N
                              Override the profile's quality, maximum height and frame rate.
  --hw                        Use hardware (VideoToolbox) encoding.
  --audio 0,1  --subs 0,2     Tracks to keep, by position in `scan` (the first is 0). Subtitles need MKV.
  --merge 1,2,3               Join these titles, in order, into one file.
  --plex TITLE [--year Y] [--extra]
                              Name and place the file for Plex; --extra files it under "Other".
  --skip N                    DVD: leave out up to N unreadable sectors instead of stopping.

Global options:
  --keydb PATH                Blu-ray: the KEYDB.cfg to use for AACS-encrypted discs (you supply it).

Diagnostics:
  navwalk <disc> [--title N] [--cell C] [--steps K] [--sequential --until SECTOR]
                              Follow the video blocks' navigation pointers and show any gaps.
  sectormap <disc> [--title N] --from SECTOR --to SECTOR
                              Show what each sector of a range is.
  hold <disc> [SECONDS]       Load a disc like the app, idle, read again, idle: checks that the drive is let go.
"""

// MARK: - Helpers

func printError(_ text: String) {
    try? FileHandle.standardError.write(contentsOf: Data(text.utf8))
}

func fail(_ message: String) -> Never {
    printError(message + "\n")
    exit(1)
}

func option(_ name: String, in args: [String]) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func intOption(_ name: String, in args: [String]) -> Int? { option(name, in: args).flatMap { Int($0) } }
func doubleOption(_ name: String, in args: [String]) -> Double? { option(name, in: args).flatMap { Double($0) } }

// MARK: - Commands that need no disc

// Piping into `head` must not kill the program before it has detached the disc image it mounted.
signal(SIGPIPE, SIG_IGN)

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else {
    printError(usage + "\n")
    exit(1)
}

if ["help", "--help", "-h"].contains(command) {
    print(usage)
    exit(0)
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

// MARK: - Commands that work on a disc

guard ["scan", "rip", "crop", "navwalk", "sectormap", "hold"].contains(command) else {
    fail("unknown command '\(command)'; run `dvdtool help` for the list")
}
guard args.count >= 2 else { fail("usage: dvdtool \(command) <disc|VIDEO_TS|iso> ...") }

let disc: DVDDisc
do { disc = try DiscSource.open(URL(fileURLWithPath: args[1])) } catch { fail("error: \(error.localizedDescription)") }
defer { disc.close() }

func requireTitle(_ number: Int) -> DVDTitle {
    guard let title = disc.titles.first(where: { $0.number == number }) else { fail("no title \(number)") }
    return title
}

/// The title named by `--title`, or the longest one.
func selectedTitle() -> DVDTitle {
    requireTitle(intOption("--title", in: args) ?? disc.mainTitle?.number ?? 1)
}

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
    let title = selectedTitle()
    let steps = intOption("--steps", in: args) ?? 60
    let cell = intOption("--cell", in: args) ?? 1
    let until = intOption("--until", in: args) ?? Int.max
    do {
        for line in try disc.navigationWalk(title: title, steps: steps, cell: cell, sequential: args.contains("--sequential"), until: until) { print(line) }
    } catch { fail("error: \(error.localizedDescription)") }

case "sectormap":
    // A diagnostic: what each sector of a range is. Reads them all, so keep the range to places known to be readable.
    guard let from = intOption("--from", in: args), let to = intOption("--to", in: args), to >= from else {
        fail("usage: dvdtool sectormap <disc> [--title N] --from SECTOR --to SECTOR")
    }
    let title = selectedTitle()
    do {
        for line in try disc.sectorMap(title: title, from: from, to: to) { print(line) }
    } catch { fail("error: \(error.localizedDescription)") }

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
    let title = selectedTitle()
    let at = doubleOption("--at", in: args) ?? 5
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
        naming = PlexNaming(title: title, year: intOption("--year", in: args))
    }
    let asExtra = args.contains("--extra")
    let skipLimit = intOption("--skip", in: args) ?? 0

    var settings = profile.settings
    if let crf = intOption("--crf", in: args) { settings.crf = crf }
    if let height = intOption("--height", in: args) { settings.resolution = .maxHeight(height) }
    if let fps = doubleOption("--fps", in: args) { settings.frameRate = fps }
    if args.contains("--hw") { settings.hardwareAcceleration = true }

    func item(for number: Int) -> RipItem {
        let title = requireTitle(number)
        var edit = EditOptions()
        if let start = doubleOption("--start", in: args) { edit.trimStart = start }
        if let end = doubleOption("--end", in: args) { edit.trimEnd = end }
        if let v = option("--crop", in: args) {
            let n = v.split(separator: ",").compactMap { Int($0) }
            if n.count == 4 { edit.crop = CropMargins(left: n[0], top: n[1], right: n[2], bottom: n[3]) }
        }
        if let text = option("--watermark", in: args) { edit.watermark.text = text }
        if let brightness = doubleOption("--brightness", in: args) { edit.brightness = brightness }
        if let degrees = intOption("--rotate", in: args), let rotation = Rotation(rawValue: degrees) { edit.rotation = rotation }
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

    var lastPercent = -1
    let progress: (Double) -> Void = { p in
        let percent = Int(p * 100)
        if percent != lastPercent { lastPercent = percent; printError("\r  \(percent)%") }
    }
    let onSkip: (Int) -> Void = { printError("\n  skipped an unreadable sector (\($0) so far)\n") }

    /// Prints what a rip wants said (a stretch that was left out, sectors that were passed over) and returns the file.
    func finish(_ result: RipResult) -> URL {
        if let text = result.warning { printError("\nWARNING: \(text)\n") }
        if let text = result.passedOverNote { printError("\nNote: \(text)\n") }
        return result.url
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
                url = finish(try await ripper.ripMerged(items, profile: profile, settings: settings, outputDir: outDir,
                                                        naming: naming, skipLimit: skipLimit, onSkip: onSkip,
                                                        cancel: cancelToken, progress: progress))
            } else {
                guard let n = intOption("--title", in: args) ?? disc.mainTitle?.number else { fail("no title") }
                url = finish(try await ripper.rip(item(for: n), profile: profile, settings: settings, outputDir: outDir,
                                                  naming: naming, asExtra: asExtra, skipLimit: skipLimit, onSkip: onSkip,
                                                  cancel: cancelToken, progress: progress))
            }
            print("\n→ \(url.path)")
        } catch {
            var text = "\nerror: \(error.localizedDescription)\n"
            if let advice = (error as? DVDError)?.advice, !advice.isEmpty { text += "\nWhat to try:\n" + advice.map { "  - " + $0 }.joined(separator: "\n") + "\n" }
            printError(text)
            exit(2)
        }
        semaphore.signal()
    }
    semaphore.wait()

default:
    fail("unknown command \(command)")
}
