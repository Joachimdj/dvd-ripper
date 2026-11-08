import AppKit
import DVDKit
import SwiftUI

/// Turns "this much is done" updates into a speed and a time-left estimate, measured over the last 20 seconds so
/// it follows the current pace rather than the average since the start.
struct PaceTracker {
    let total: Double                                   // same unit as `done`
    private var samples: [(time: TimeInterval, done: Double)] = []

    init(total: Double) { self.total = total }

    mutating func add(done: Double, at now: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        samples.append((now, done))
        samples.removeAll { now - $0.time > 20 }
    }

    /// Units finished per second, once there are a few seconds of data.
    var rate: Double? {
        guard let first = samples.first, let last = samples.last, last.time - first.time >= 3, last.done > first.done else { return nil }
        return (last.done - first.done) / (last.time - first.time)
    }

    var remaining: TimeInterval? {
        guard let rate, let done = samples.last?.done else { return nil }
        return max(0, total - done) / rate
    }
}

func formatTimeLeft(_ seconds: TimeInterval) -> String {
    let s = Int(seconds.rounded())
    if s >= 3600 { return "\(s / 3600) h \(String(format: "%02d", s % 3600 / 60)) min" }
    if s >= 90 { return "\(Int((Double(s) / 60).rounded())) min" }
    return "\(max(s, 1)) s"
}

func formatElapsed(_ seconds: TimeInterval) -> String {
    let s = Int(seconds.rounded())
    if s >= 3600 { return "\(s / 3600) h \(String(format: "%02d", s % 3600 / 60)) min" }
    if s >= 60 { return "\(s / 60) min \(s % 60) s" }
    return "\(max(s, 1)) s"
}

/// One step of loading a disc, ripping or ejecting, as the stage box lists it: running until `finished` is set.
struct StageEntry: Identifiable {
    let id = UUID()
    let title: String
    let detail: String?
    let started = Date()
    var finished: Date?
}

struct LanguageChoice: Identifiable, Hashable {
    let code: String      // two-letter code, or "und" when the disc does not say
    let name: String
    var id: String { code }
}

enum RipState: Equatable {
    case idle
    case working(Double)
    case done(URL)
    case failed(String)
}

/// One title on the disc together with what the user chose for it.
@MainActor
final class TitleItem: ObservableObject, Identifiable {
    let title: DVDTitle
    nonisolated let id: Int
    @Published var selected: Bool
    /// Stream ids of the audio and subtitle tracks to keep (the first audio track is the default one).
    @Published var audioIDs: [Int] = []
    @Published var subtitleIDs: [Int] = []
    @Published var edit = EditOptions()
    @Published var thumbnail: NSImage?
    @Published var state: RipState = .idle
    /// What a finished rip had to leave out (unreadable sectors), nil when it was clean.
    @Published var warning: String?
    /// The rip stopped before the end of the film (too many unreadable sectors) and kept what it had read.
    @Published var incomplete = false
    /// Why the rip of this title failed (shown when the red "Failed" mark is clicked).
    @Published var failure: RipFailure?
    var probe: StreamProbe?

    init(title: DVDTitle, selected: Bool) {
        self.title = title
        id = title.number
        self.selected = selected
        audioIDs = title.audio.first.map { [$0.streamID] } ?? []
    }

    /// Flips one audio track on or off; at least one stays on, as a film needs sound.
    func toggleAudio(_ id: Int) {
        var chosen = Set(audioIDs)
        if chosen.contains(id) { if chosen.count > 1 { chosen.remove(id) } } else { chosen.insert(id) }
        audioIDs = title.audio.map(\.streamID).filter(chosen.contains)
    }

    func toggleSubtitle(_ id: Int) {
        var chosen = Set(subtitleIDs)
        if chosen.contains(id) { chosen.remove(id) } else { chosen.insert(id) }
        subtitleIDs = title.subtitles.map(\.streamID).filter(chosen.contains)
    }

    var isShort: Bool { title.duration < 30 }
    var isEdited: Bool { edit.trimStart > 0 || edit.trimEnd != nil || edit.hasVideoChanges }
    var trimmedDuration: TimeInterval { (edit.trimEnd ?? title.duration) - edit.trimStart }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var disc: DVDDisc?
    @Published var items: [TitleItem] = []
    @Published var mountedDiscs: [URL] = []
    /// Discs in a drive that macOS will not let the app read (the removable-volumes permission was refused or never answered).
    @Published var accessDenied: [URL] = []
    @Published var profile: OutputProfile
    @Published var settings: EncodeSettings
    @Published var outputDir: URL
    @Published var mergeTitles = false
    /// Languages to keep, for every title on the disc (individual titles can still be adjusted).
    @Published var audioLanguages: Set<String> = []
    @Published var subtitleLanguages: Set<String> = []
    /// Save as Movies/Title (Year)/Title (Year).ext for a Plex library.
    @Published var plexNaming = false { didSet { defaults.set(plexNaming, forKey: "plexNaming") } }
    @Published var plexTitle = ""
    @Published var plexYear = ""
    @Published var hideShortTitles = true
    /// How many unreadable sectors of a DVD a rip may leave out (0: none; the rip then stops at the first). Each one costs
    /// the drive minutes of retrying, so the default is modest.
    @Published var skipLimit: Int { didSet { defaults.set(skipLimit, forKey: "skipLimit") } }
    /// Eject the disc when a rip has finished without a failure (and was not cancelled). Only a disc in an optical drive is
    /// ejected: an ISO image or a folder stays loaded.
    @Published var ejectWhenDone = true { didSet { defaults.set(ejectWhenDone, forKey: "ejectWhenDone") } }
    /// Set when a rip left sectors out: shown in an alert with where the glitches are.
    @Published var noticeMessage: String?
    /// Set while the drive has been busy with one read for a long time (it is retrying a damaged spot).
    @Published var driveNote: String?
    /// Previews stop being made once the drive turns out to be slow on this disc.
    @Published var previewsPaused = false
    private var driveWatch: Timer?
    /// The most recent failed rip, for the "Why?" button next to the summary.
    @Published var lastFailure: RipFailure?
    private var skippedSoFar = 0
    /// The KEYDB.cfg the user chose for encrypted Blu-rays (DVD Ripper does not come with keys).
    @Published var keyDatabasePath: String? { didSet { defaults.set(keyDatabasePath, forKey: "keydbPath"); BluRayKeys.keyDatabasePath = keyDatabasePath } }
    @Published var isLoading = false
    /// The steps of what is going on (loading a disc, a rip, ejecting), oldest first, for the stage box; empty when idle.
    @Published var stages: [StageEntry] = []
    @Published var stageHeading = ""
    private var stageGeneration = 0
    @Published var isRipping = false
    @Published var progress = 0.0
    @Published var summary: String?
    /// Speed and time left of the running rip, e.g. "12.4× real time · about 9 min left".
    @Published var pace: String?
    @Published var lastOutput: URL?
    @Published var errorMessage: String?
    @Published var ffmpegMissing = false
    /// Sheet to show right after launch (used with --open for screenshots).
    @Published var launchSheet: String?

    private(set) var ripper: Ripper?
    private var lastSource: URL?
    private var tracker = PaceTracker(total: 1)
    private var paceShowsSpeed = true
    private var cancelToken = CancelToken()
    private var activity: NSObjectProtocol?
    private var thumbnailTask: Task<Void, Never>?
    /// Cuts off the preview picture that is being made (see `stopPreviews`).
    private var previewToken = CancelToken()
    /// The test hooks (DVDRIPPER_OPEN and friends) use their own settings, so scripted runs never change
    /// what a person has chosen in the app.
    private let defaults: UserDefaults = ProcessInfo.processInfo.environment["DVDRIPPER_OPEN"] != nil
        ? (UserDefaults(suiteName: "local.dvdripper.tests") ?? .standard) : .standard

    init() {
        let saved = defaults.string(forKey: "profileID").flatMap(OutputProfile.named).flatMap { $0.group == .bluray ? nil : $0 }
            ?? OutputProfile.all[0]
        profile = saved
        settings = saved.settings
        if let path = defaults.string(forKey: "outputDir") {
            outputDir = URL(fileURLWithPath: path)
        } else {
            outputDir = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("DVD Rips")
        }
        plexNaming = defaults.bool(forKey: "plexNaming")
        skipLimit = defaults.object(forKey: "skipLimit") as? Int ?? 10
        ejectWhenDone = defaults.object(forKey: "ejectWhenDone") as? Bool ?? true
        keyDatabasePath = defaults.string(forKey: "keydbPath")
        BluRayKeys.keyDatabasePath = keyDatabasePath
        ffmpegMissing = FFmpegTool.locate("ffmpeg") == nil || FFmpegTool.locate("ffprobe") == nil

        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.closeIfVolumeGone()
                    self?.refreshDiscs(autoload: true)
                }
            }
        }
        // The permission question is answered in a system dialog or in System Settings; coming back to the app is the
        // moment to look again, so the disc loads by itself once access is given.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.accessDenied.isEmpty else { return }
                self.refreshDiscs(autoload: true)
            }
        }
        // An ISO is mounted behind the scenes; detach it when the app quits so nothing is left attached.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.disc?.close() }
        }
        refreshDiscs(autoload: false)
        driveWatch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.watchDrive() }
        }
    }

    /// A drive that retries a damaged spot does not answer for minutes and reads nothing else meanwhile, so a rip that
    /// starts then shows no progress. Say so, and stop making previews (each is a risky read) once it has happened.
    private func watchDrive() {
        let busy = disc?.driveBusySeconds ?? 0
        let note = busy > 10
            ? "The drive has been retrying one read for \(formatElapsed(busy)), probably at a damaged spot. It cannot be hurried; the rip goes on when it answers."
            : nil
        if note != driveNote { driveNote = note }
        if busy > 15, !previewsPaused {
            previewsPaused = true
            stopPreviews()
        }
    }

    /// The format groups that fit the loaded disc (Blu-ray formats first for a Blu-ray; DVD copies only for DVDs).
    var profileGroups: [ProfileGroup] { ProfileGroup.shown(for: disc?.kind) }
    var visibleItems: [TitleItem] { hideShortTitles ? items.filter { !$0.isShort || $0.selected } : items }
    var selectedItems: [TitleItem] { items.filter(\.selected) }
    var canRip: Bool {
        disc != nil && !selectedItems.isEmpty && !isRipping && !(disc?.isProtected ?? false) && ripper != nil && plexProblem == nil
    }

    // MARK: Audio and subtitle languages

    /// Subtitles are bitmaps, which only MKV can hold, and a merged file has no per-title tracks.
    var subtitlesAvailable: Bool { profile.container.supportsSubtitles && !(mergeTitles && selectedItems.count > 1) }

    private func languages(_ codes: [String?]) -> [LanguageChoice] {
        var seen = Set<String>()
        return codes.compactMap { code -> LanguageChoice? in
            let key = code ?? "und"
            return seen.insert(key).inserted ? LanguageChoice(code: key, name: DVDLanguage.name(code)) : nil
        }
    }

    /// Languages that occur on the feature-length titles (menus often carry extra ones). Commentary tracks are chosen per title.
    var audioChoices: [LanguageChoice] {
        let titles = (disc?.titles.filter { $0.duration >= 30 }).flatMap { $0.isEmpty ? nil : $0 } ?? disc?.titles ?? []
        return languages(titles.flatMap { $0.audio }.filter { $0.purpose == .normal }.map(\.language))
    }

    var subtitleChoices: [LanguageChoice] {
        let titles = (disc?.titles.filter { $0.duration >= 30 }).flatMap { $0.isEmpty ? nil : $0 } ?? disc?.titles ?? []
        return languages(titles.flatMap { $0.subtitles }.map(\.language))
    }

    func toggleAudioLanguage(_ code: String) {
        if audioLanguages.contains(code) { if audioLanguages.count > 1 { audioLanguages.remove(code) } } else { audioLanguages.insert(code) }
        applyLanguages()
    }

    func toggleSubtitleLanguage(_ code: String) {
        if subtitleLanguages.contains(code) { subtitleLanguages.remove(code) } else { subtitleLanguages.insert(code) }
        applyLanguages()
    }

    func setAllSubtitleLanguages(_ on: Bool) {
        subtitleLanguages = on ? Set(subtitleChoices.map(\.code)) : []
        applyLanguages()
    }

    /// Picks the tracks of every title from the language choices, and remembers the choices for the next disc.
    func applyLanguages() {
        for item in items {
            var audio = item.title.audio.filter { $0.purpose == .normal && audioLanguages.contains($0.language ?? "und") }.map(\.streamID)
            if audio.isEmpty, let first = item.title.audio.first { audio = [first.streamID] }   // a film needs sound
            item.audioIDs = audio
            item.subtitleIDs = item.title.subtitles.filter { subtitleLanguages.contains($0.language ?? "und") }.map(\.streamID)
        }
        // Keep what was chosen for languages that this disc does not have.
        let available = (audio: Set(audioChoices.map(\.code)), subtitles: Set(subtitleChoices.map(\.code)))
        let keptAudio = Set(defaults.stringArray(forKey: "audioLanguages") ?? []).subtracting(available.audio)
        let keptSubtitles = Set(defaults.stringArray(forKey: "subtitleLanguages") ?? []).subtracting(available.subtitles)
        defaults.set(Array(keptAudio.union(audioLanguages)), forKey: "audioLanguages")
        defaults.set(Array(keptSubtitles.union(subtitleLanguages)), forKey: "subtitleLanguages")
    }

    /// First choices for a new disc: what was kept last time if this disc has those languages, otherwise everything.
    private func chooseInitialLanguages() {
        let audio = Set(audioChoices.map(\.code)), subtitles = Set(subtitleChoices.map(\.code))
        if let stored = defaults.stringArray(forKey: "audioLanguages"), !Set(stored).intersection(audio).isEmpty {
            audioLanguages = Set(stored).intersection(audio)
        } else {
            audioLanguages = audio
        }
        if let stored = defaults.stringArray(forKey: "subtitleLanguages") {
            // An empty list means "no subtitles" was chosen on purpose.
            subtitleLanguages = stored.isEmpty || !Set(stored).intersection(subtitles).isEmpty ? Set(stored).intersection(subtitles) : subtitles
        } else {
            subtitleLanguages = subtitles
        }
        applyLanguages()
    }

    // MARK: Plex naming

    /// Plex naming only makes sense for video files, not audio or disc copies.
    var plexApplies: Bool { plexNaming && !profile.container.isAudioOnly && !profile.container.isDiscCopy }

    var naming: PlexNaming? {
        guard plexApplies else { return nil }
        var year: Int?
        if case .year(let value) = PlexNaming.parseYear(plexYear) { year = value }
        return PlexNaming(title: plexTitle, year: year)
    }

    /// What is missing before ripping with Plex naming, if anything.
    var plexProblem: String? {
        guard let naming else { return nil }
        if !naming.isUsable { return "Enter the movie’s title." }
        if PlexNaming.parseYear(plexYear) == .invalid { return "The year should be four digits, like 2006." }
        return nil
    }

    /// The path the main title will get, for display under the fields.
    var plexPreview: String? {
        guard let naming, plexProblem == nil else { return nil }
        var text = naming.examplePath(fileExtension: profile.fileExtension)
        if selectedItems.count > 1 && !(mergeTitles) { text += "   ·   other titles go in \(PlexNaming.libraryFolderName)/\(naming.movieName)/\(PlexNaming.extrasFolderName)/" }
        return text
    }


    // MARK: Loading

    func refreshDiscs(autoload: Bool) {
        mountedDiscs = DiscSource.mountedDiscs()
        accessDenied = DiscSource.accessDeniedVolumes()
        if autoload, disc == nil, !isLoading, let first = mountedDiscs.first { open(first) }
    }

    /// Opens the System Settings page where the permission for removable volumes is switched on.
    func openPrivacySettings() {
        let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_RemovableVolumes"
        if let url = URL(string: pane), NSWorkspace.shared.open(url) { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security") { NSWorkspace.shared.open(url) }
    }

    func open(_ url: URL) {
        guard !isRipping else { return }
        isLoading = true
        summary = nil
        lastSource = url
        startStages("Reading the disc")
        let report = stageReporter()
        Task {
            do {
                let opened = try await Task.detached { try DiscSource.open(url, stage: report) }.value
                setDisc(opened)
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
            endStages()
        }
    }

    // MARK: Stages (the stage box)

    /// What the first step of a rip is waiting for: the drive reads one thing at a time, so a preview picture that is still
    /// being read (or a drive that is slow to answer) comes first.
    private let waitingForDrive = "Waits for anything else that is still reading the disc, such as a preview picture"

    /// Starts a new list of steps under `heading`.
    private func startStages(_ heading: String) {
        stageGeneration += 1
        stageHeading = heading
        stages = []
    }

    /// A new step begins: the one that was running is finished.
    private func beginStage(_ title: String, detail: String? = nil) {
        let now = Date()
        if let last = stages.indices.last, stages[last].finished == nil { stages[last].finished = now }
        stages.append(StageEntry(title: title, detail: detail))
        if ProcessInfo.processInfo.environment["DVDRIPPER_DEBUG"] != nil {
            try? FileHandle.standardError.write(contentsOf: Data("[stage] \(stageHeading): \(title)\n".utf8))
        }
    }

    /// Everything is done (or has failed): the box goes away, and a step that is reported late is ignored.
    private func endStages() {
        stageGeneration += 1
        stages = []
    }

    /// For the engine, which calls from other threads: the steps are applied on the main thread, in the order they came.
    /// A report that belongs to a list that has ended or been replaced (a late one from the title before) is dropped.
    private func stageReporter() -> StageReport {
        let generation = stageGeneration
        return { [weak self] title, detail in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.stageGeneration == generation else { return }
                    self.beginStage(title, detail: detail)
                }
            }
        }
    }

    private func setDisc(_ new: DVDDisc) {
        stopPreviews()
        disc?.close()
        disc = new
        chooseProfile(for: new.kind)
        let main = new.mainTitle?.number
        items = new.titles.map { TitleItem(title: $0, selected: $0.number == main) }
        mergeTitles = false
        plexTitle = PlexNaming.suggestedTitle(fromDiscName: new.name)
        plexYear = ""
        chooseInitialLanguages()
        progress = 0
        lastOutput = nil
        ripper = try? Ripper(disc: new)
        ffmpegMissing = ripper == nil
        loadThumbnails()
    }

    private func profileKey(_ kind: DiscKind) -> String { kind == .bluray ? "bluRayProfileID" : "profileID" }

    /// Each kind of disc remembers its own format: DVDs start from the last DVD format, Blu-rays from the last Blu-ray
    /// format (the lossless "Original" one the first time). A format that does not fit the disc is replaced.
    private func chooseProfile(for kind: DiscKind) {
        let fits = { (p: OutputProfile) in ProfileGroup.shown(for: kind).contains(p.group) }
        let saved = defaults.string(forKey: profileKey(kind)).flatMap(OutputProfile.named)
        let wanted = saved.flatMap { fits($0) ? $0 : nil }
            ?? (fits(profile) && (kind == .dvd || profile.group == .bluray) ? profile : nil)
            ?? (kind == .bluray ? OutputProfile.named("bd-mkv-copy") : nil)
            ?? OutputProfile.all[0]
        if wanted.id != profile.id { profile = wanted; settings = wanted.settings }
    }

    /// Reads the same disc again, e.g. after installing the libraries that unlock it.
    func reload() {
        guard !isRipping, let url = lastSource else { return }
        closeDisc()
        open(url)
    }

    /// A disc that was ejected (or unmounted) behind the app's back is closed, so the app lets go of the drive: a program
    /// that still holds it open is why macOS would refuse to eject it.
    private func closeIfVolumeGone() {
        guard let disc, disc.isVolume, disc.mountPoint == nil, !isRipping else { return }
        let path = disc.root.standardizedFileURL.path
        let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
        if !mounted.contains(where: { $0.standardizedFileURL.path == path }) { closeDisc() }
    }

    /// Closes the loaded disc (letting go of the drive first) and ejects it when it is a disc in an optical drive.
    /// An image this app mounted is detached; a plain folder is just closed.
    func ejectDisc() {
        guard !isRipping, let disc else { return }
        let volume = disc.isVolume && disc.mountPoint == nil && DiscSource.isOpticalVolume(disc.root) ? disc.root : nil
        closeDisc()
        if let volume { eject(volume: volume) }
    }

    /// Ejects an optical disc that is mounted, loaded or not.
    func eject(volume: URL) {
        if let disc, disc.root.standardizedFileURL.path == volume.standardizedFileURL.path { return ejectDisc() }
        guard DiscSource.isOpticalVolume(volume) else { return }
        startStages("Ejecting")
        beginStage("Ejecting the disc", detail: "The drive lets go of it and opens the tray")
        Task.detached { [weak self] in
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: volume)
            } catch {
                await self?.show("“\(volume.lastPathComponent)” could not be ejected: \(error.localizedDescription)")
            }
            await self?.endStages()
        }
    }

    private func show(_ message: String) { errorMessage = message }

    func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func closeDisc() {
        guard !isRipping else { return }
        stopPreviews()
        disc?.close()
        disc = nil
        items = []
        ripper = nil
        summary = nil
    }

    func recheckFFmpeg() {
        guard let disc else {
            ffmpegMissing = FFmpegTool.locate("ffmpeg") == nil || FFmpegTool.locate("ffprobe") == nil
            return
        }
        ripper = try? Ripper(disc: disc)
        ffmpegMissing = ripper == nil
        if ripper != nil { loadThumbnails() }
    }

    /// Stops the preview pictures: no new ones, and the one being made is cut off now. A preview reads from the drive, and a
    /// drive reads one thing at a time, so one that goes on while a rip starts takes half the drive's speed from it (a
    /// DVD rip ran at 0.6× real time for its first minutes instead of 1.7×).
    private func stopPreviews() {
        thumbnailTask?.cancel()
        previewToken.cancel()
    }

    private func loadThumbnails() {
        stopPreviews()
        previewsPaused = false
        guard let ripper else { return }
        let token = CancelToken()
        previewToken = token
        // The titles that are listed by default first; the short ones (menus, clips) only after. Those that have a picture
        // already (this runs again after a rip) are left alone.
        let list = (items.filter { !$0.isShort } + items.filter(\.isShort)).filter { $0.thumbnail == nil }
        thumbnailTask = Task {
            for item in list where item.title.duration > 1 {
                if Task.isCancelled || token.isCancelled || self.previewsPaused { return }
                let time = min(item.title.duration * 0.1, 90)
                if let data = try? await ripper.previewFrame(title: item.title, at: time, edit: EditOptions(), edited: false, cancel: token) {
                    item.thumbnail = NSImage(data: data)
                }
            }
        }
    }

    /// After a rip: the pictures that were cut off when it started, or never made, are made now. Not when the drive turned
    /// out to be slow on this disc (`previewsPaused`): previews are risky reads there.
    private func resumePreviews() {
        guard disc != nil, ripper != nil, !previewsPaused, !isRipping,
              items.contains(where: { $0.thumbnail == nil && $0.title.duration > 1 }) else { return }
        loadThumbnails()
    }

    func probe(for item: TitleItem) async throws -> StreamProbe {
        if let known = item.probe { return known }
        guard let ripper else { throw DVDError.ffmpegMissing }
        let result = try await ripper.probe(item.title)
        item.probe = result
        return result
    }

    // MARK: Choices

    func select(profile new: OutputProfile) {
        profile = new
        settings = new.settings
        defaults.set(new.id, forKey: profileKey(disc?.kind ?? .dvd))
    }

    func selectAll(_ on: Bool) { visibleItems.forEach { $0.selected = on } }

    func selectMainTitle() {
        let main = disc?.mainTitle?.number
        items.forEach { $0.selected = $0.title.number == main }
    }

    func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = outputDir.deletingLastPathComponent()
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            outputDir = url
            defaults.set(url.path, forKey: "outputDir")
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.message = "Choose a DVD or Blu-ray folder (or a folder that contains VIDEO_TS or BDMV) or a mounted disc"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = URL(fileURLWithPath: "/Volumes")
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func chooseISO() {
        let panel = NSOpenPanel()
        panel.message = "Choose a DVD or Blu-ray ISO image"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ["iso", "img", "dmg", "cdr"].compactMap { .init(filenameExtension: $0) }
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func chooseKeyDatabase() {
        let panel = NSOpenPanel()
        panel.message = "Choose your KEYDB.cfg (the key file for AACS-encrypted Blu-rays; DVD Ripper does not come with one)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        if panel.runModal() == .OK, let url = panel.url {
            keyDatabasePath = url.path
            reload()
        }
    }

    func locateFFmpeg() {
        let panel = NSOpenPanel()
        panel.message = "Choose the ffmpeg program (ffprobe must be in the same folder)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        if panel.runModal() == .OK, let url = panel.url {
            defaults.set(url.path, forKey: FFmpegTool.overrideKey)
            recheckFFmpeg()
        }
    }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    // MARK: Ripping

    func cancelRip() { cancelToken.cancel() }

    /// `done` is seconds of video finished (or, for a disc copy, the fraction finished).
    func ripAdvanced(done: Double) {
        tracker.add(done: done)
        guard let rate = tracker.rate, let remaining = tracker.remaining else {
            pace = skippedSoFar > 0 ? "Reading a damaged part of the disc: \(skippedSoFar) unreadable sector\(skippedSoFar == 1 ? "" : "s") skipped" : "Estimating time left…"
            return
        }
        var parts: [String] = []
        if paceShowsSpeed { parts.append(String(format: rate >= 10 ? "%.0f× real time" : "%.1f× real time", rate)) }
        parts.append("about \(formatTimeLeft(remaining)) left")
        if skippedSoFar > 0 { parts.append("\(skippedSoFar) unreadable sector\(skippedSoFar == 1 ? "" : "s") skipped") }
        pace = parts.joined(separator: " · ")
    }

    func startRip() {
        guard canRip, let disc, let ripper else { return }
        let chosen = selectedItems
        let profile = profile, settings = settings, folder = outputDir
        let merge = mergeTitles && chosen.count > 1 && !profile.container.isDiscCopy
        let naming = self.naming
        // A scripted run (the test hooks) leaves the disc in unless DVDRIPPER_EJECT is set.
        let env = ProcessInfo.processInfo.environment
        let ejectAfter = ejectWhenDone && (env["DVDRIPPER_OPEN"] == nil || env["DVDRIPPER_EJECT"] != nil)
        let subtitlesOn = profile.container.supportsSubtitles && !merge
        // With Plex naming the longest chosen title is the movie; any others become extras.
        let mainItem = chosen.max { $0.trimmedDuration < $1.trimmedDuration }
        stopPreviews()                   // no previews while ripping, and none still running: the drive reads one thing at a time
        cancelToken = CancelToken()
        let token = cancelToken
        isRipping = true
        progress = 0
        summary = nil
        lastOutput = nil
        chosen.forEach { $0.state = .idle }
        // How much work there is, in seconds of video (a disc copy counts as one unit and shows no speed).
        let startedAt = Date()
        let totalSeconds = profile.container.isDiscCopy ? 1.0
            : merge ? chosen.reduce(0) { $0 + $1.title.duration } : chosen.reduce(0) { $0 + $1.trimmedDuration }
        tracker = PaceTracker(total: max(totalSeconds, 1))
        paceShowsSpeed = !profile.container.isDiscCopy
        pace = nil
        skippedSoFar = 0
        noticeMessage = nil
        lastFailure = nil
        chosen.forEach { $0.warning = nil; $0.failure = nil; $0.incomplete = false }
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated],
                                                         reason: "Ripping a disc")

        Task {
            var shouldEject = false
            defer {
                isRipping = false
                pace = nil
                if let activity { ProcessInfo.processInfo.endActivity(activity) }
                activity = nil
                endStages()
                // The drive is let go of first (the rip is over), then the disc comes out; otherwise the previews go on.
                if shouldEject { ejectAfterRip() } else { resumePreviews() }
            }
            var done: [URL] = []
            var mainURL: URL?
            var failures = 0
            var cancelled = false
            var warnings: [String] = []
            /// The files that hold only the start of the film (the disc had too many unreadable sectors).
            var incomplete: [URL] = []
            var passedOver = 0
            var lastReported = -1.0

            @MainActor func report(_ value: Double, to item: TitleItem?, share: Double, base: Double) {
                guard value - lastReported >= 0.005 || value >= 1 else { return }
                lastReported = value
                item?.state = .working(value)
                progress = base + value * share
            }

            do {
                if profile.container.isDiscCopy {
                    startStages("Copying the disc")
                    beginStage(profile.container == .iso ? "Making the ISO image" : "Copying the files",
                               detail: "The progress bar below shows how far it has got")
                    let url = try await Task.detached {
                        let sink: (Double) -> Void = { value in Task { @MainActor in self.progress = value; self.ripAdvanced(done: value) } }
                        return profile.container == .iso
                            ? try DiscCopier.makeISO(disc, into: folder, cancel: token, progress: sink)
                            : try DiscCopier.copyFolder(disc, into: folder, cancel: token, progress: sink)
                    }.value
                    done.append(url)
                } else if merge {
                    let ripItems = chosen.map { RipItem(title: $0.title, edit: $0.edit, audioStreamIDs: $0.audioIDs) }
                    chosen.forEach { $0.state = .working(0) }
                    startStages("Merging \(chosen.count) titles")
                    beginStage("Getting the drive ready", detail: waitingForDrive)
                    let outcome = try await ripper.ripMerged(ripItems, profile: profile, settings: settings, outputDir: folder, naming: naming,
                                                          skipLimit: skipLimit, onSkip: { count in Task { @MainActor in self.skippedSoFar = count } },
                                                          stage: stageReporter(), cancel: token) { value in
                        Task { @MainActor in
                            chosen.forEach { $0.state = .working(value) }
                            self.progress = value
                            self.ripAdvanced(done: value * totalSeconds)
                        }
                    }
                    let url = outcome.url
                    passedOver += outcome.passedOver
                    chosen.forEach { $0.state = .done(url); $0.warning = outcome.warning; $0.incomplete = outcome.stoppedEarly != nil }
                    if outcome.stoppedEarly != nil { incomplete.append(url) }
                    if let text = outcome.warning { warnings.append("The merged file: " + text) }
                    done.append(url)
                    mainURL = url
                } else {
                    var completed = 0.0                      // seconds of video in the titles already finished
                    for (n, item) in chosen.enumerated() {
                        lastReported = -1
                        item.state = .working(0)
                        let before = completed
                        defer { completed += item.trimmedDuration }
                        do {
                            skippedSoFar = 0
                            startStages(chosen.count > 1 ? "Ripping \(item.title.name) (\(n + 1) of \(chosen.count))"
                                                         : "Ripping \(item.title.name)")
                            beginStage("Getting the drive ready", detail: waitingForDrive)
                            let outcome = try await ripper.rip(RipItem(title: item.title, edit: item.edit, audioStreamIDs: item.audioIDs,
                                                                      subtitleStreamIDs: subtitlesOn ? item.subtitleIDs : []),
                                                               profile: profile, settings: settings, outputDir: folder,
                                                               naming: naming, asExtra: naming != nil && item !== mainItem,
                                                               skipLimit: skipLimit, onSkip: { count in Task { @MainActor in self.skippedSoFar = count } },
                                                               stage: stageReporter(), cancel: token) { value in
                                Task { @MainActor in
                                    report(value, to: item, share: 1 / Double(chosen.count), base: Double(n) / Double(chosen.count))
                                    self.ripAdvanced(done: before + value * item.trimmedDuration)
                                }
                            }
                            let url = outcome.url
                            passedOver += outcome.passedOver
                            item.state = .done(url)
                            item.warning = outcome.warning
                            item.incomplete = outcome.stoppedEarly != nil
                            if outcome.stoppedEarly != nil { incomplete.append(url) }
                            if let text = outcome.warning { warnings.append("\(item.title.name): " + text) }
                            done.append(url)
                            if item === mainItem { mainURL = url }
                        } catch DVDError.cancelled {
                            item.state = .idle
                            cancelled = true
                            break
                        } catch {
                            item.state = .failed(error.localizedDescription)
                            recordFailure(error, for: item, profile: profile)
                            failures += 1
                            if case DVDError.copyProtected = error { break }
                            if case DVDError.discLocked = error { break }
                        }
                        progress = Double(n + 1) / Double(chosen.count)
                    }
                }
            } catch DVDError.cancelled {
                cancelled = true
                chosen.forEach { if case .working = $0.state { $0.state = .idle } }
            } catch {
                errorMessage = error.localizedDescription
                for item in chosen {
                    if case .working = item.state {
                        item.state = .failed(error.localizedDescription)
                        recordFailure(error, for: item, profile: profile)
                    }
                }
                failures += 1
            }

            lastOutput = mainURL ?? done.last
            let took = " in " + formatElapsed(Date().timeIntervalSince(startedAt))
            if cancelled {
                summary = done.isEmpty ? "Cancelled." : "Cancelled after \(done.count) finished."
            } else if failures == 0 {
                progress = 1
                if let naming {
                    let extras = done.count - 1
                    summary = "Done: \(naming.movieName)" + (extras > 0 ? " + \(extras) extra\(extras == 1 ? "" : "s")" : "") + took
                } else {
                    summary = (done.count == 1 ? "Done: \(done[0].lastPathComponent)" : "Done: \(done.count) files in \(folder.lastPathComponent)") + took
                }
                if passedOver > 0 {
                    summary = (summary ?? "Done") + " · \(passedOver) sectors the disc marks as not part of the film were passed over unread"
                }
                if !warnings.isEmpty {
                    summary = (summary ?? "Done") + " · with skipped sectors"
                    noticeMessage = warnings.joined(separator: "\n\n") + "\n\nThe unreadable parts could not be recovered. If this disc matters, clean it and rip it again."
                }
                if !incomplete.isEmpty {
                    // Not a finished rip: say so first, keep the disc in, and say what to do about it.
                    let names = incomplete.map(\.lastPathComponent).joined(separator: ", ")
                    summary = "Incomplete: \(names), the disc has too many unreadable sectors"
                    noticeMessage = warnings.joined(separator: "\n\n")
                        + "\n\nWhat to do: wipe the disc clean and rip it again; or open Edit and set the end of the title before the damage; or raise the limit under Preferences ▸ Damaged DVDs (each unreadable sector costs the drive minutes of retrying). The disc is left in the drive."
                } else {
                    NSSound(named: "Glass")?.play()
                    shouldEject = ejectAfter
                }
            } else {
                summary = "\(done.count) done, \(failures) failed."
            }
        }
    }

    /// Ejects the disc after a rip that finished without a failure. Only a disc in an optical drive goes out: an ISO image
    /// or a folder stays loaded, and the previews that the rip cut off are made. The rip's summary line is kept (closing
    /// the disc would clear it), so the window still says what was done.
    private func ejectAfterRip() {
        guard let disc, disc.isVolume, disc.mountPoint == nil, DiscSource.isOpticalVolume(disc.root) else {
            resumePreviews()
            return
        }
        let kept = summary
        ejectDisc()
        summary = kept
    }

    /// Records why a title failed: on the title (the red mark opens it), as the latest failure, and in the log.
    private func recordFailure(_ error: Error, for item: TitleItem, profile: OutputProfile) {
        var trim: String?
        if item.edit.trimStart > 0 || item.edit.trimEnd != nil {
            trim = "\(formatDuration(item.edit.trimStart)) to \(formatDuration(item.edit.trimEnd ?? item.title.duration))"
        }
        let failure = RipFailure(error: error, disc: disc?.name ?? "disc", title: item.title.name, profile: profile,
                                 skipLimit: skipLimit, trim: trim)
        item.failure = failure
        lastFailure = failure
        FailureLog.append(failure)
    }

    // MARK: Snapshots

    enum SnapshotFormat: String, CaseIterable {
        case jpg = "JPG", png = "PNG", bmp = "BMP", gif = "GIF"
        var type: NSBitmapImageRep.FileType {
            switch self {
            case .jpg: return .jpeg
            case .png: return .png
            case .bmp: return .bmp
            case .gif: return .gif
            }
        }
    }

    func saveSnapshot(_ png: Data, title: DVDTitle, at time: TimeInterval, as format: SnapshotFormat) throws -> URL {
        guard let rep = NSBitmapImageRep(data: png),
              let data = rep.representation(using: format.type, properties: format == .jpg ? [.compressionFactor: 0.92] : [:]) else {
            throw DVDError.message("Could not convert the snapshot to \(format.rawValue).")
        }
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let stamp = formatDuration(time).replacingOccurrences(of: ":", with: "-")
        let base = "\(disc?.name ?? "Disc") - \(title.name) - \(stamp)"
        var url = outputDir.appendingPathComponent("\(base).\(format.rawValue.lowercased())")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = outputDir.appendingPathComponent("\(base) \(n).\(format.rawValue.lowercased())")
            n += 1
        }
        try data.write(to: url)
        return url
    }
}
