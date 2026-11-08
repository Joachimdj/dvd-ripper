import AppKit
import DVDKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var editing: TitleItem?
    @State private var showSettings = false
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.ffmpegMissing { FFmpegBanner(model: model) }
            if let volume = model.accessDenied.first, model.disc == nil { AccessDeniedBanner(model: model, volume: volume) }
            if let disc = model.disc {
                switch disc.access {
                case .locked(let installed): ProtectedBanner(model: model, libraryInstalled: installed)
                case .needsKeys(let lock): BluRayLockedBanner(model: model, lock: lock, discID: disc.discID)
                case .unsupported(let text): UnsupportedBanner(text: text)
                case .direct, .unlocked: EmptyView()
                }
            }
            content
                .overlay {
                    // Loading another disc while one is open: the list stays visible behind the box.
                    if model.disc != nil, !model.isRipping, model.isLoading || !model.stages.isEmpty {
                        StageBox(model: model).shadow(radius: 14)
                    }
                }
            if model.isRipping {
                Divider()
                StageBox(model: model, compact: true)
            }
            Divider()
            Footer(model: model, showSettings: $showSettings)
        }
        .frame(minWidth: 920, minHeight: 660)
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .background(Color.accentColor.opacity(0.08)).padding(8).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { Task { @MainActor in model.open(url) } }
            }
            return true
        }
        .sheet(item: $editing) { item in EditSheet(model: model, item: item) }
        .sheet(isPresented: $showSettings) { SettingsSheet(model: model) }
        .alert("Some of the disc could not be read", isPresented: Binding(get: { model.noticeMessage != nil },
                                                                           set: { if !$0 { model.noticeMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.noticeMessage ?? "")
        }
        .alert("Something went wrong", isPresented: Binding(get: { model.errorMessage != nil },
                                                            set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .task(id: model.launchSheet) {
            // Launch arguments used for testing: --open <path> loads a disc, --sheet edit|settings opens a sheet.
            guard let sheet = model.launchSheet else { return }
            for _ in 0..<100 where model.items.first?.thumbnail == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
            switch sheet {
            case "edit": editing = model.items.first(where: { $0.selected })
            case "settings": showSettings = true
            default: break
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 14) {
            Menu {
                if model.mountedDiscs.isEmpty {
                    Text("No disc inserted")
                }
                ForEach(model.mountedDiscs, id: \.self) { url in
                    Button("Load “\(url.lastPathComponent.trimmingCharacters(in: .whitespaces))”") { model.open(url) }
                }
                ForEach(model.mountedDiscs, id: \.self) { url in
                    Button("Eject “\(url.lastPathComponent.trimmingCharacters(in: .whitespaces))”") { model.eject(volume: url) }
                }
                Divider()
                Button("Open Disc Folder…") { model.chooseFolder() }
                Button("Open ISO Image…") { model.chooseISO() }
                Divider()
                Button("Refresh") { model.refreshDiscs(autoload: false) }
            } label: {
                Label("Load Disc", systemImage: "opticaldisc")
            }
            .fixedSize()
            .disabled(model.isRipping)

            if model.isLoading {
                ProgressView().controlSize(.small)
                Text("Reading disc…").foregroundStyle(.secondary)
            } else if let disc = model.disc {
                VStack(alignment: .leading, spacing: 1) {
                    Text(disc.name).font(.headline)
                    HStack(spacing: 8) {
                        Text(discSummary(disc)).font(.caption).foregroundStyle(.secondary)
                        if let note = model.driveNote, !model.isRipping {
                            Label(note, systemImage: "hourglass").font(.caption).foregroundStyle(.orange).lineLimit(2)
                        } else if model.previewsPaused {
                            Label("Previews paused: the drive was slow on this disc", systemImage: "pause.circle")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if disc.access == .unlocked {
                            Label(disc.kind == .bluray ? "Unlocked with libaacs" : "Unlocked with libdvdcss", systemImage: "lock.open.fill")
                                .font(.caption).foregroundStyle(.green)
                        }
                    }
                }
                Button { model.ejectDisc() } label: { Image(systemName: "eject") }
                    .buttonStyle(.borderless)
                    .help(disc.isVolume ? "Close this disc and eject it" : "Close this disc")
                    .disabled(model.isRipping)
            }
            Spacer()
            if model.disc != nil {
                Toggle("Hide short titles", isOn: $model.hideShortTitles).toggleStyle(.checkbox)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func discSummary(_ disc: DVDDisc) -> String {
        if disc.kind == .bluray {
            var text = "Blu-ray · \(disc.titles.count) playlists"
            if let video = disc.mainTitle?.bluray?.video { text += " · \(video.height)\(video.interlaced ? "i" : "p")" }
            if !disc.hiddenPlaylists.isEmpty { text += " · \(disc.hiddenPlaylists.count) duplicate or tiny playlists hidden" }
            return text
        }
        return "\(disc.titles.count) titles · \(disc.isPAL ? "PAL" : "NTSC")"
    }

    // MARK: Content

    private var selectionLabel: String {
        let noun = model.disc?.kind == .bluray ? "playlist" : "title"
        var text = "\(model.selectedItems.count) of \(model.items.count) \(noun)s selected"
        let hidden = model.items.count - model.visibleItems.count
        if hidden > 0 { text += " · \(hidden) short \(hidden == 1 ? noun : noun + "s") hidden" }
        return text
    }

    @ViewBuilder private var content: some View {
        if model.disc == nil {
            if model.isLoading || !model.stages.isEmpty {
                StageBox(model: model).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyState(model: model)
            }
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Toggle(isOn: Binding(get: { !model.visibleItems.isEmpty && model.visibleItems.allSatisfy(\.selected) },
                                         set: { model.selectAll($0) })) {
                        Text(selectionLabel)
                    }
                    .toggleStyle(.checkbox)
                    Button("Main title only") { model.selectMainTitle() }.buttonStyle(.link)
                    Spacer()
                }
                .font(.callout)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.quaternary.opacity(0.4))
                Divider()
                if !model.profile.container.isDiscCopy { LanguageBar(model: model); Divider() }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.visibleItems) { item in
                            TitleRow(model: model, item: item) { editing = item }
                            Divider()
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Languages

/// Which languages to keep for sound and subtitles, for the whole disc at once.
struct LanguageBar: View {
    @ObservedObject var model: AppModel

    private func chip(_ name: String, isOn: Bool, toggle: @escaping () -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { _ in toggle() })) {
            HStack(spacing: 4) {
                if isOn { Image(systemName: "checkmark").font(.caption2.bold()) }
                Text(name)
            }
        }
        .toggleStyle(.button)
        .controlSize(.small)
    }

    var body: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Label("Audio", systemImage: "speaker.wave.2").font(.caption).foregroundStyle(.secondary)
                    ForEach(model.audioChoices) { choice in
                        chip(choice.name, isOn: model.audioLanguages.contains(choice.code)) { model.toggleAudioLanguage(choice.code) }
                    }
                    if !model.subtitleChoices.isEmpty {
                        Divider().frame(height: 16).padding(.horizontal, 4)
                        Label("Subtitles", systemImage: "captions.bubble").font(.caption).foregroundStyle(.secondary)
                        ForEach(model.subtitleChoices) { choice in
                            chip(choice.name, isOn: model.subtitleLanguages.contains(choice.code)) { model.toggleSubtitleLanguage(choice.code) }
                        }
                        .disabled(!model.subtitlesAvailable)
                        Button("None") { model.setAllSubtitleLanguages(false) }.buttonStyle(.link).font(.caption)
                            .disabled(!model.subtitlesAvailable)
                    }
                }
            }
            if !model.profile.container.supportsMultipleAudio, model.audioLanguages.count > 1 {
                Label("\(model.profile.name.components(separatedBy: " · ")[0]) keeps one audio track", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.orange)
            } else if !model.profile.container.supportsSubtitles, !model.subtitleChoices.isEmpty {
                Label("Subtitles need MKV", systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }
}

// MARK: - Title row

struct TitleRow: View {
    @ObservedObject var model: AppModel
    @ObservedObject var item: TitleItem
    var edit: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Toggle("", isOn: $item.selected).toggleStyle(.checkbox).labelsHidden().disabled(model.isRipping)

            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.85))
                if let image = item.thumbnail {
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: "film").foregroundStyle(.secondary).font(.title2)
                }
            }
            .frame(width: 128, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title.name).font(.headline)
                Text(item.title.details).font(.subheadline).foregroundStyle(.secondary)
                if item.isEdited {
                    Label("Edited · \(formatDuration(item.trimmedDuration))", systemImage: "scissors")
                        .font(.caption).foregroundStyle(Color.accentColor)
                }
            }
            Spacer(minLength: 12)

            VStack(alignment: .trailing, spacing: 6) {
                audioMenu
                if !item.title.subtitles.isEmpty { subtitleMenu }
            }

            Button(action: edit) { Label("Edit", systemImage: "slider.horizontal.3") }
                .disabled(model.isRipping || model.ripper == nil || model.profile.container.isDiscCopy)
                .help("Trim, crop, adjust colour, add a watermark, take snapshots")

            StatusView(state: item.state, warning: item.warning, incomplete: item.incomplete, failure: item.failure).frame(width: 110, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

extension TitleRow {
    private func summary(_ names: [String], empty: String) -> String {
        var unique: [String] = []
        for name in names where !unique.contains(name) { unique.append(name) }
        if unique.isEmpty { return empty }
        return unique.count <= 2 ? unique.joined(separator: ", ") : "\(unique[0]), \(unique[1]) +\(unique.count - 2)"
    }

    var audioMenu: some View {
        Group {
            if item.title.audio.isEmpty {
                Text("No audio").foregroundStyle(.secondary).font(.callout)
            } else {
                Menu {
                    ForEach(item.title.audio) { stream in
                        Toggle(stream.label, isOn: Binding(get: { item.audioIDs.contains(stream.streamID) },
                                                           set: { _ in item.toggleAudio(stream.streamID) }))
                    }
                } label: {
                    Label(summary(item.title.audio.filter { item.audioIDs.contains($0.streamID) }.map(\.languageName), empty: "Audio"),
                          systemImage: "speaker.wave.2")
                        .lineLimit(1)
                }
                .help("Audio tracks to keep. Each becomes a track you can pick in Plex; the first is the default.")
            }
        }
        .frame(width: 210, alignment: .trailing)
        .disabled(model.isRipping || model.profile.container.isDiscCopy)
    }

    var subtitleMenu: some View {
        Menu {
            ForEach(item.title.subtitles) { stream in
                Toggle(stream.label, isOn: Binding(get: { item.subtitleIDs.contains(stream.streamID) },
                                                   set: { _ in item.toggleSubtitle(stream.streamID) }))
            }
        } label: {
            Label(subtitleLabel, systemImage: "captions.bubble").lineLimit(1)
        }
        .frame(width: 210, alignment: .trailing)
        .disabled(model.isRipping || model.profile.container.isDiscCopy || !model.subtitlesAvailable)
        .help(model.subtitlesAvailable
              ? "Subtitle tracks to keep. They stay selectable in Plex (as picture subtitles, which some players burn in)."
              : "Disc subtitles are pictures; only MKV can store them, and not in a merged file.")
    }

    private var subtitleLabel: String {
        if model.profile.container.isDiscCopy { return "Subtitles" }
        if !model.profile.container.supportsSubtitles { return "Subtitles: MKV only" }
        if model.mergeTitles && model.selectedItems.count > 1 { return "Subtitles: not when merging" }
        return summary(item.title.subtitles.filter { item.subtitleIDs.contains($0.streamID) }.map(\.languageName), empty: "No subtitles")
    }
}

struct StatusView: View {
    let state: RipState
    var warning: String?
    /// The file holds only the start of the film (the rip stopped at too many unreadable sectors).
    var incomplete = false
    var failure: RipFailure?
    @State private var showFailure = ProcessInfo.processInfo.environment["DVDRIPPER_SHOW_FAILURE"] != nil

    var body: some View {
        switch state {
        case .idle:
            EmptyView()
        case .working(let value):
            VStack(alignment: .trailing, spacing: 3) {
                ProgressView(value: value).frame(width: 100)
                Text("\(Int(value * 100))%").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        case .done(let url):
            Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                if incomplete {
                    Label("Incomplete", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(warning ?? "The file holds only the start of the film")
                } else if let warning {
                    Label("Done, with gaps", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(warning)
                } else {
                    Label("Done", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            .buttonStyle(.borderless).help(warning ?? "Show in Finder")
        case .failed(let message):
            // Clicking opens the explanation: what happened, what to try, the technical details.
            Button { showFailure = true } label: {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text("Failed")
                    Image(systemName: "info.circle")
                }
                .foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
            .help("Click to see why. \(message)")
            .popover(isPresented: $showFailure, arrowEdge: .leading) {
                if let failure { FailureDetails(failure: failure) } else {
                    Text(message).padding(16).frame(width: 420, alignment: .leading)
                }
            }
        }
    }
}

// MARK: - Stage box

/// Says which step the app is at while it reads a disc, rips or ejects: the steps so far with what each took, and the one
/// that is running with what it is doing. Some steps take minutes (a drive fetching a disc's keys), and without this the
/// window only shows a spinner.
struct StageBox: View {
    @ObservedObject var model: AppModel
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            Text(model.stageHeading).font(.headline)
            if model.stages.isEmpty {
                // Loading has begun but the engine has not reported its first step yet.
                StageRow(stage: StageEntry(title: "Starting…", detail: nil))
            }
            ForEach(model.stages) { stage in StageRow(stage: stage) }
        }
        .padding(14)
        .frame(maxWidth: compact ? .infinity : 520, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.25)))
        .padding(compact ? EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16) : EdgeInsets())
        .animation(.default, value: model.stages.count)
    }
}

private struct StageRow: View {
    let stage: StageEntry

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if stage.finished != nil {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(stage.title).fontWeight(stage.finished == nil ? .semibold : .regular)
                if stage.finished == nil, let detail = stage.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let seconds = (stage.finished ?? context.date).timeIntervalSince(stage.started)
                Text(seconds < 1 ? "< 1 s" : formatElapsed(seconds))
                    .monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Banners and empty state

struct ProtectedBanner: View {
    @ObservedObject var model: AppModel
    let libraryInstalled: Bool
    private let command = "brew install libdvdread libdvdcss"

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("This disc is copy-protected").font(.headline)
                if libraryInstalled {
                    Text("libdvdread and libdvdcss are installed, but the disc still couldn’t be unlocked. Check that it is clean and the drive is connected, then try again.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("DVD Ripper unlocks discs with the open-source libdvdread and libdvdcss libraries, the ones VLC and HandBrake use. They aren’t installed yet. Run this in Terminal, then check again:")
                        .font(.callout).foregroundStyle(.secondary)
                    Text(command).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                }
            }
            Spacer()
            if !libraryInstalled { Button("Copy command") { model.copyToPasteboard(command) } }
            Button("Check again") { model.reload() }
        }
        .padding(12)
        .background(Color.orange.opacity(0.12))
    }
}

/// The disc is in the drive but macOS has not given the app access to its files, so it cannot even be listed. Without this
/// banner the disc simply never appears, with no message.
struct AccessDeniedBanner: View {
    @ObservedObject var model: AppModel
    let volume: URL

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "hand.raised.fill").foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 4) {
                Text("macOS is not letting DVD Ripper read “\(volume.lastPathComponent.trimmingCharacters(in: .whitespaces))”").font(.headline)
                Text("The disc is in the drive, but the app has not been given access to removable volumes. Answer Allow in the macOS dialog (it can be hidden behind other windows), or switch on Removable Volumes for DVD Ripper under Privacy & Security ▸ Files & Folders. The disc loads by itself when you come back here.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Open Settings") { model.openPrivacySettings() }
            Button("Check again") { model.refreshDiscs(autoload: true) }
        }
        .padding(12)
        .background(Color.red.opacity(0.10))
    }
}

/// An AACS-encrypted Blu-ray that cannot be read yet: libaacs or the key file is missing. DVD Ripper has no keys of its own.
struct BluRayLockedBanner: View {
    @ObservedObject var model: AppModel
    let lock: BluRayLock
    let discID: String?

    private var needsLibrary: Bool { lock == .libraryMissing }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("This Blu-ray is encrypted (AACS)").font(.headline)
                Text(BluRayKeys.message(for: lock)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if needsLibrary {
                    Text(BluRayKeys.installCommand).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                }
                if let discID {
                    Text("Disc ID \(discID)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Spacer()
            if needsLibrary { Button("Copy command") { model.copyToPasteboard(BluRayKeys.installCommand) } }
            Button("Choose KEYDB.cfg…") { model.chooseKeyDatabase() }
            Button("Check again") { model.reload() }
        }
        .padding(12)
        .background(Color.orange.opacity(0.12))
    }
}

/// Ultra HD (AACS 2) and BD+ discs: recognised, and not supported.
struct UnsupportedBanner: View {
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "nosign").foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 4) {
                Text("This disc can’t be ripped").font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(12)
        .background(Color.red.opacity(0.10))
    }
}

struct FFmpegBanner: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 2) {
                Text("ffmpeg is needed to convert video").font(.headline)
                Text("Install it with Homebrew (brew install ffmpeg), then check again, or point DVD Ripper at an existing copy.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Check again") { model.recheckFFmpeg() }
            Button("Locate…") { model.locateFFmpeg() }
        }
        .padding(12)
        .background(Color.yellow.opacity(0.14))
    }
}

struct EmptyState: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "opticaldisc").font(.system(size: 64)).foregroundStyle(.secondary)
            Text("Insert a DVD or Blu-ray to get started").font(.title2)
            Text("Or drop a disc folder (VIDEO_TS or BDMV) or an ISO image here.").foregroundStyle(.secondary)
            HStack {
                if let first = model.mountedDiscs.first {
                    Button("Load “\(first.lastPathComponent.trimmingCharacters(in: .whitespaces))”") { model.open(first) }.buttonStyle(.borderedProminent)
                }
                Button("Open Disc Folder…") { model.chooseFolder() }
                Button("Open ISO Image…") { model.chooseISO() }
            }
            .controlSize(.large)
            .padding(.top, 4)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Footer

struct Footer: View {
    @ObservedObject var model: AppModel
    @Binding var showSettings: Bool
    @State private var showWhy = false

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Text("Output format:")
                Menu {
                    ForEach(model.profileGroups) { group in
                        Section(group.rawValue) {
                            ForEach(OutputProfile.inGroup(group)) { profile in
                                Button {
                                    model.select(profile: profile)
                                } label: {
                                    if profile.id == model.profile.id { Label(profile.name, systemImage: "checkmark") } else { Text(profile.name) }
                                }
                            }
                        }
                    }
                } label: {
                    Text(model.profile.name).frame(minWidth: 230, alignment: .leading)
                }
                .fixedSize()
                .disabled(model.isRipping)

                Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    .help("Encoder, quality, resolution and audio settings")
                    .disabled(model.isRipping || model.profile.container.isDiscCopy)

                Toggle("Merge into one file", isOn: $model.mergeTitles).toggleStyle(.checkbox)
                    .disabled(model.isRipping || model.profile.container.isDiscCopy || model.selectedItems.count < 2)
                    .help("Joins the selected titles in order. Trims, crop and rotation are ignored; other titles are letterboxed to the first title’s size.")
                Spacer()
            }

            plexRow

            HStack(spacing: 12) {
                Text("Save to:")
                Button { model.chooseOutputFolder() } label: {
                    Label(model.outputDir.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), systemImage: "folder")
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 360, alignment: .leading)
                }
                .disabled(model.isRipping)
                Button { NSWorkspace.shared.open(model.outputDir) } label: { Image(systemName: "arrow.up.forward.app") }
                    .help("Open the output folder")
                    .disabled(!FileManager.default.fileExists(atPath: model.outputDir.path))
                Spacer()

                if model.isRipping {
                    VStack(alignment: .trailing, spacing: 3) {
                        HStack(spacing: 8) {
                            ProgressView(value: model.progress).frame(width: 220)
                            Text("\(Int(model.progress * 100))%").monospacedDigit().frame(width: 44, alignment: .trailing)
                        }
                        if let note = model.driveNote {
                            Label(note, systemImage: "hourglass").font(.caption).foregroundStyle(.orange)
                                .lineLimit(3).multilineTextAlignment(.trailing).frame(maxWidth: 380, alignment: .trailing)
                        } else {
                            Text(model.pace ?? "Starting…").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    Button("Cancel") { model.cancelRip() }.controlSize(.large)
                } else {
                    if let summary = model.summary {
                        Text(summary).foregroundStyle(.secondary).lineLimit(1)
                        if let failure = model.lastFailure {
                            Button { showWhy = true } label: { Label("Why?", systemImage: "info.circle") }
                                .buttonStyle(.link)
                                .popover(isPresented: $showWhy, arrowEdge: .top) { FailureDetails(failure: failure) }
                        }
                        if let url = model.lastOutput {
                            Button("Show in Finder") { model.reveal(url) }.buttonStyle(.link)
                        }
                    }
                    Button { model.startRip() } label: {
                        Label(model.profile.container.isDiscCopy ? "Copy Disc" : "Rip Selected", systemImage: "play.fill")
                            .frame(minWidth: 120)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canRip)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// Plex naming: Movies/Title (Year)/Title (Year).mkv
    private var plexRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Toggle("Name for Plex", isOn: $model.plexNaming).toggleStyle(.checkbox)
                    .disabled(model.isRipping || model.profile.container.isAudioOnly || model.profile.container.isDiscCopy)
                    .help("Saves the movie as Movies/Title (Year)/Title (Year).mkv, ready for a Plex movie library. Video formats only.")
                if model.plexApplies {
                    TextField("Movie title", text: $model.plexTitle)
                        .textFieldStyle(.roundedBorder).frame(minWidth: 220, maxWidth: 340).disabled(model.isRipping)
                    TextField("Year", text: $model.plexYear)
                        .textFieldStyle(.roundedBorder).frame(width: 64).disabled(model.isRipping)
                        .onChange(of: model.plexYear) { value in
                            let digits = String(value.filter(\.isNumber).prefix(4))
                            if digits != value { model.plexYear = digits }
                        }
                }
                Spacer()
            }
            if model.plexApplies {
                if let problem = model.plexProblem {
                    Label(problem, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                } else if let preview = model.plexPreview {
                    Label(preview, systemImage: "folder").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }
}
