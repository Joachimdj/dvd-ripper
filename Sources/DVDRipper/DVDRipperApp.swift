import AppKit
import DVDKit
import SwiftUI

@main
struct DVDRipperApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("DVD Ripper") {
            ContentView(model: model)
                .onOpenURL { model.open($0) }
                .task { await TestHooks.run(on: model) }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Disc Folder…") { model.chooseFolder() }.keyboardShortcut("o")
                Button("Open ISO Image…") { model.chooseISO() }.keyboardShortcut("o", modifiers: [.command, .shift])
                Divider()
                Button("Close Disc") { model.closeDisc() }.disabled(model.disc == nil || model.isRipping)
                Button("Eject Disc") { model.ejectDisc() }.keyboardShortcut("e").disabled(model.disc == nil || model.isRipping)
            }
        }
        Settings { PreferencesView(model: model) }
    }
}

/// Environment variables that drive the app without clicking, for testing and screenshots.
/// (Environment rather than arguments: AppKit treats extra arguments as files to open.)
///
///   DVDRIPPER_OPEN=<path>          load a disc, folder or ISO at launch
///   DVDRIPPER_SHEET=edit|settings  open that sheet once the disc has loaded
///   DVDRIPPER_RIP=1                rip the selected titles, print a report, quit
///     DVDRIPPER_RIP_DELAY=<s> waits that long after the disc has loaded before the rip starts, so that the preview
///     pictures are being made when it does (they must be cut off, not left to share the drive with the rip)
///     DVDRIPPER_ALL=1 selects every title, DVDRIPPER_MERGE=1 merges them,
///     DVDRIPPER_PROFILE=<id> picks the format (see `dvdtool profiles`), DVDRIPPER_OUT=<folder>,
///     DVDRIPPER_PLEX_TITLE=<title> and DVDRIPPER_PLEX_YEAR=<year> turn on Plex naming
///   DVDRIPPER_AUDIO_LANGS=da,en and DVDRIPPER_SUB_LANGS=en choose the languages to keep (two-letter codes)
///   DVDRIPPER_START=<s> and DVDRIPPER_END=<s> trim the first selected title
///   DVDRIPPER_KEYDB=<KEYDB.cfg> and DVDRIPPER_AACS_LIBRARY=<libaacs.dylib> point Blu-ray decryption at a test key file
///     and library (read by DVDKit; the tests use a stand-in library, never real keys or the user's own discs)
///   DVDRIPPER_SKIP=<n> sets how many unreadable sectors a rip may leave out, and DVDRIPPER_FAKE_BAD_SECTORS=1:700,1:701
///     (title set:sector) makes those sectors unreadable through libdvdread, to test the skipping on a disc that is fine
///   DVDRIPPER_FAKE_SLOW_READ=1:300:25 makes the first read of sector 300 (title set 1) take 25 s, like a drive retrying a damaged spot
///   DVDRIPPER_EJECT=1 lets a scripted rip eject the disc when it has finished, as the app does (scripted runs leave it in
///     otherwise); use it with DVDRIPPER_STAY=1, since the eject goes on after the report is printed
///   DVDRIPPER_STAY=1 keeps the app open after a scripted rip, and DVDRIPPER_SHOW_FAILURE=1 opens the explanation of a
///     failed title (both for screenshots)
///   DVDRIPPER_DEBUG=1 prints what was decided about copy protection, and each step the stage box shows ("[stage] …")
@MainActor
enum TestHooks {
    static func run(on model: AppModel) async {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["DVDRIPPER_OPEN"] else { return }
        model.launchSheet = env["DVDRIPPER_SHEET"]
        model.open(URL(fileURLWithPath: path))

        for _ in 0..<300 where model.items.isEmpty { try? await Task.sleep(nanoseconds: 100_000_000) }
        if let id = env["DVDRIPPER_PROFILE"], let profile = OutputProfile.named(id) { model.select(profile: profile) }
        if let crf = env["DVDRIPPER_CRF"].flatMap({ Int($0) }) { model.settings.crf = crf }
        if let list = env["DVDRIPPER_AUDIO_LANGS"] {
            model.audioLanguages = Set(list.split(separator: ",").map(String.init))
            model.applyLanguages()
        }
        if let list = env["DVDRIPPER_SUB_LANGS"] {
            model.subtitleLanguages = Set(list.split(separator: ",").map(String.init))
            model.applyLanguages()
        }
        guard env["DVDRIPPER_RIP"] != nil else { return }
        if let delay = env["DVDRIPPER_RIP_DELAY"].flatMap(Double.init), delay > 0 {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        if let folder = env["DVDRIPPER_OUT"] { model.outputDir = URL(fileURLWithPath: folder) }
        model.hideShortTitles = false
        if env["DVDRIPPER_ALL"] != nil { model.selectAll(true) }
        if let value = env["DVDRIPPER_TITLE"], let number = Int(value) {
            model.items.forEach { $0.selected = $0.title.number == number }
        }
        if let first = model.selectedItems.first {
            if let start = env["DVDRIPPER_START"].flatMap(Double.init) { first.edit.trimStart = start }
            if let end = env["DVDRIPPER_END"].flatMap(Double.init) { first.edit.trimEnd = end }
        }
        if let skip = env["DVDRIPPER_SKIP"].flatMap({ Int($0) }) { model.skipLimit = skip }
        model.mergeTitles = env["DVDRIPPER_MERGE"] != nil
        model.plexNaming = env["DVDRIPPER_PLEX_TITLE"] != nil          // the hooks' own settings must not leak between runs
        if let title = env["DVDRIPPER_PLEX_TITLE"] {
            model.plexNaming = true
            model.plexTitle = title
            model.plexYear = env["DVDRIPPER_PLEX_YEAR"] ?? ""
        }

        var samples: [String] = []
        var paceSamples: [String] = []
        var trace: [String] = []                       // (seconds since the start, percent) twice a second
        var notes: [String] = []
        let began = Date()
        var nextTrace = 0.0
        model.startRip()
        while model.isRipping {
            let elapsed = Date().timeIntervalSince(began)
            if elapsed >= nextTrace, trace.count < 80 {
                trace.append(String(format: "%.1fs:%d%%", elapsed, Int(model.progress * 100)))
                nextTrace += 0.5
            }
            let now = model.items.compactMap { item -> String? in
                if case .working(let p) = item.state { return "\(item.title.name) \(Int(p * 100))%" }
                return nil
            }.joined(separator: ", ")
            if !now.isEmpty, samples.last != now, samples.count < 6 { samples.append(now) }
            if let text = model.pace, paceSamples.last != text, paceSamples.count < 40 { paceSamples.append(text) }
            if let note = model.driveNote, notes.last != note, notes.count < 5 { notes.append(note) }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        print("progress samples: \(samples)")
        print("pace samples: \(paceSamples)")
        print("progress trace: \(trace)")
        print("drive notes: \(notes)")
        print("previews paused: \(model.previewsPaused)")
        print("summary: \(model.summary ?? "-")")
        if let notice = model.noticeMessage { print("notice: \(notice)") }
        for item in model.items where item.selected { print("\(item.title.name): \(item.state)") }
        fflush(stdout)
        if env["DVDRIPPER_STAY"] == nil { NSApp.terminate(nil) }
    }
}
