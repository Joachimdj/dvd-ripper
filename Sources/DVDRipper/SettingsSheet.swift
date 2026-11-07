import DVDKit
import SwiftUI

/// Encoder, quality, resolution and audio parameters for the chosen output format.
struct SettingsSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private var audioOnly: Bool { model.profile.container.isAudioOnly }
    private var copyingVideo: Bool { model.settings.videoCodec == .copy }
    private let frameRates: [Double?] = [nil, 23.976, 24, 25, 29.97, 30, 50, 59.94]

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if !audioOnly {
                    Section("Video") {
                        Picker("Encoder", selection: $model.settings.videoCodec) {
                            ForEach(availableVideoCodecs) { Text($0.rawValue).tag($0) }
                        }
                        if !copyingVideo {
                            Picker("Rate control", selection: $model.settings.useBitrate) {
                                Text("Constant quality").tag(false)
                                Text("Bitrate").tag(true)
                            }
                            .pickerStyle(.segmented)
                            if model.settings.useBitrate {
                                Stepper("Bitrate: \(model.settings.videoBitrate) kbps", value: $model.settings.videoBitrate,
                                        in: 300...20000, step: 100)
                            } else {
                                HStack {
                                    Text("Quality")
                                    Slider(value: Binding(get: { Double(32 - model.settings.crf) },
                                                          set: { model.settings.crf = 32 - Int($0) }), in: 0...18, step: 1)
                                    Text(qualityLabel).foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
                                }
                            }
                            if [.h264, .hevc].contains(model.settings.videoCodec) {
                                Toggle("Hardware acceleration (VideoToolbox)", isOn: $model.settings.hardwareAcceleration)
                                    .help("Much faster, slightly larger files for the same quality")
                            }
                            Picker("Resolution", selection: $model.settings.resolution) {
                                ForEach(resolutionChoices, id: \.self) { Text($0.title).tag($0) }
                            }
                            Picker("Aspect ratio", selection: $model.settings.aspect) {
                                ForEach(AspectChoice.allCases) { Text($0.rawValue).tag($0) }
                            }
                            Picker("Frame rate", selection: $model.settings.frameRate) {
                                ForEach(frameRates, id: \.self) { Text($0.map { String(format: "%g fps", $0) } ?? "Same as source").tag($0) }
                            }
                        }
                    }
                }
                Section("Audio") {
                    Picker("Encoder", selection: $model.settings.audioCodec) {
                        ForEach(AudioCodec.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if !model.settings.audioCodec.isLossless {
                        Picker("Bitrate", selection: $model.settings.audioBitrate) {
                            ForEach([64, 96, 128, 160, 192, 224, 256, 320, 384, 448, 512, 640], id: \.self) { Text("\($0) kbps").tag($0) }
                        }
                        Picker("Sample rate", selection: $model.settings.sampleRate) {
                            Text("Same as source").tag(Int?.none)
                            Text("44.1 kHz").tag(Int?.some(44100))
                            Text("48 kHz").tag(Int?.some(48000))
                        }
                        Picker("Channels", selection: $model.settings.channels) {
                            Text("Same as source").tag(Int?.none)
                            Text("Mono").tag(Int?.some(1))
                            Text("Stereo").tag(Int?.some(2))
                            Text("5.1").tag(Int?.some(6))
                        }
                    }
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Text(model.profile.name).foregroundStyle(.secondary)
                Spacer()
                Button("Reset to defaults") { model.settings = model.profile.settings }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
            .padding(12)
        }
        .frame(width: 520, height: audioOnly ? 330 : 620)
    }

    private var availableVideoCodecs: [VideoCodec] {
        // The container decides which encoders make sense; "copy" keeps the MPEG-2 picture untouched.
        switch model.profile.container {
        case .mp4, .mov, .m4a: return [.h264, .hevc, .mpeg4, .copy]
        case .mkv: return [.h264, .hevc, .vp9, .mpeg4, .mpeg2, .copy]
        case .webm: return [.vp9]
        case .avi: return [.mpeg4, .h264, .mpeg2]
        case .flv: return [.h264]
        case .mpeg: return [.mpeg2]
        case .asf, .wmv: return [.wmv2, .mpeg4]
        case .threeGP: return [.mpeg4, .h264]
        case .vob: return [.mpeg2]
        default: return VideoCodec.allCases
        }
    }

    private var resolutionChoices: [Resolution] {
        var list = Resolution.choices
        if case .custom = model.settings.resolution { list.append(model.settings.resolution) }
        return list
    }

    private var qualityLabel: String {
        switch model.settings.crf {
        case ...17: return "Best"
        case 18...20: return "High"
        case 21...24: return "Good"
        case 25...28: return "Small"
        default: return "Smallest"
        }
    }
}

struct PreferencesView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section("Converter") {
                LabeledContent("ffmpeg") {
                    Text(FFmpegTool.locate("ffmpeg")?.path ?? "Not found").foregroundStyle(.secondary).textSelection(.enabled)
                }
                LabeledContent("ffprobe") {
                    Text(FFmpegTool.locate("ffprobe")?.path ?? "Not found").foregroundStyle(.secondary).textSelection(.enabled)
                }
                Button("Choose ffmpeg…") { model.locateFFmpeg() }
            }
            Section("Output") {
                LabeledContent("Save to") { Text(model.outputDir.path).foregroundStyle(.secondary) }
                Button("Choose folder…") { model.chooseOutputFolder() }
            }
            Section("After a rip") {
                Toggle("Eject the disc when the rip is finished", isOn: $model.ejectWhenDone)
                Text("Only a disc in the drive, and only when every title was ripped without a failure; a cancelled or failed rip leaves it in. An ISO image or a folder stays loaded.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Damaged DVDs") {
                Stepper("Skip up to \(model.skipLimit) unreadable sector\(model.skipLimit == 1 ? "" : "s") per rip", value: $model.skipLimit, in: 0...200)
                Text("When the drive cannot read part of a DVD, the rip can go on without those sectors (a short glitch in picture or sound, listed when the rip ends) instead of stopping. Each unreadable sector costs the drive minutes of retrying. 0 stops at the first.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Encrypted Blu-rays") {
                let status = BluRayLibraries.status()
                LabeledContent("libaacs") {
                    Text(status.libaacs ?? "Not installed (brew install libaacs)").foregroundStyle(.secondary).textSelection(.enabled)
                }
                LabeledContent("Key file") {
                    Text(model.keyDatabasePath ?? status.keyDatabase ?? "None found").foregroundStyle(.secondary).textSelection(.enabled)
                }
                Button("Choose KEYDB.cfg…") { model.chooseKeyDatabase() }
                Text("DVD Ripper does not come with keys. Which discs you may unlock is for you to judge.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 670)
    }
}
