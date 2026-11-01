import AppKit
import DVDKit
import SwiftUI

struct EditSheet: View {
    @ObservedObject var model: AppModel
    @ObservedObject var item: TitleItem
    @Environment(\.dismiss) private var dismiss

    @State private var edit: EditOptions
    @State private var position: Double
    @State private var original: NSImage?
    @State private var output: NSImage?
    @State private var outputData: Data?
    @State private var loadingOriginal = false
    @State private var loadingOutput = false
    @State private var detecting = false
    @State private var tab = Tab.trim
    @State private var note: String?
    @State private var frameSize = CGSize(width: 720, height: 576)

    enum Tab: String, CaseIterable, Identifiable {
        case trim = "Trim", crop = "Crop", effects = "Effects", watermark = "Watermark"
        var id: String { rawValue }
    }

    private struct PreviewKey: Hashable {
        var position: Double
        var edit: EditOptions
    }

    init(model: AppModel, item: TitleItem) {
        self.model = model
        self.item = item
        _edit = State(initialValue: item.edit)
        let start = item.edit.trimStart > 0 ? item.edit.trimStart : min(item.title.duration * 0.1, 60)
        _position = State(initialValue: start)
    }

    private var duration: TimeInterval { item.title.duration }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                PreviewPane(title: "Original", image: original, loading: loadingOriginal, crop: edit.crop, frameSize: frameSize)
                PreviewPane(title: "Output preview", image: output, loading: loadingOutput, crop: nil, frameSize: frameSize)
            }
            .frame(height: 290)
            .padding(12)

            HStack(spacing: 10) {
                Text(formatDuration(position)).monospacedDigit().frame(width: 56, alignment: .trailing)
                Slider(value: $position, in: 0...max(1, duration - 0.5))
                Text(formatDuration(duration)).monospacedDigit().foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
            }
            .padding(.horizontal, 12)

            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(12)

            ScrollView {
                Group {
                    switch tab {
                    case .trim: trimTab
                    case .crop: cropTab
                    case .effects: effectsTab
                    case .watermark: watermarkTab
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
            }
            .frame(height: 170)

            Divider()
            HStack {
                Text(item.title.name).font(.headline)
                if let note { Text(note).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                Menu("Snapshot") {
                    ForEach(AppModel.SnapshotFormat.allCases, id: \.self) { format in
                        Button("Save frame as \(format.rawValue)") { snapshot(format) }
                    }
                }
                .fixedSize()
                .help("Saves the output preview frame to your output folder")
                Button("Reset All") { edit = EditOptions() }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { item.edit = edit; dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
            .padding(12)
        }
        .frame(width: 880)
        .task(id: PreviewKey(position: position, edit: baseEdit)) { await loadOriginal() }
        .task(id: PreviewKey(position: position, edit: previewEdit)) { await loadOutput() }
    }

    // MARK: Tabs

    private var trimTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Start").frame(width: 40, alignment: .leading)
                TimecodeField(seconds: $edit.trimStart, maximum: duration)
                Button("Set to current") { edit.trimStart = min(position, (edit.trimEnd ?? duration) - 1) }
                Spacer().frame(width: 20)
                Text("End").frame(width: 30, alignment: .leading)
                TimecodeField(seconds: Binding(get: { edit.trimEnd ?? duration },
                                               set: { edit.trimEnd = $0 >= duration - 0.05 ? nil : max($0, edit.trimStart + 1) }),
                              maximum: duration)
                Button("Set to current") { edit.trimEnd = position >= duration - 0.05 ? nil : max(position, edit.trimStart + 1) }
            }
            HStack(spacing: 12) {
                Text("Length: \(formatDuration((edit.trimEnd ?? duration) - edit.trimStart))").foregroundStyle(.secondary)
                if !item.title.chapters.isEmpty {
                    Menu("Jump to chapter") {
                        ForEach(item.title.chapters, id: \.number) { chapter in
                            Button("Chapter \(chapter.number) · \(formatDuration(chapter.start))") { position = chapter.start }
                        }
                    }
                    .fixedSize()
                }
                Button("Reset trim") { edit.trimStart = 0; edit.trimEnd = nil }
            }
        }
    }

    private var cropTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Remove black edges or unwanted areas. Values are in pixels of the picture shown above.")
                .font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 22) {
                cropStepper("Left", $edit.crop.left, limit: Int(frameSize.width) / 2 - 8)
                cropStepper("Right", $edit.crop.right, limit: Int(frameSize.width) / 2 - 8)
                cropStepper("Top", $edit.crop.top, limit: Int(frameSize.height) / 2 - 8)
                cropStepper("Bottom", $edit.crop.bottom, limit: Int(frameSize.height) / 2 - 8)
            }
            HStack {
                Button { Task { await detectBars() } } label: {
                    if detecting { ProgressView().controlSize(.small) } else { Text("Detect black bars") }
                }
                .disabled(detecting || model.ripper == nil)
                Button("Reset crop") { edit.crop = CropMargins() }
            }
        }
    }

    private func cropStepper(_ name: String, _ value: Binding<Int>, limit: Int) -> some View {
        Stepper(value: value, in: 0...max(0, limit), step: 2) {
            Text("\(name): \(value.wrappedValue) px").monospacedDigit()
        }
    }

    private var effectsTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            slider("Brightness", $edit.brightness, -0.5...0.5, format: "%+.2f")
            slider("Contrast", $edit.contrast, 0.5...1.8, format: "%.2f")
            slider("Saturation", $edit.saturation, 0...2.5, format: "%.2f")
            slider("Hue", $edit.hue, -180...180, format: "%+.0f°")
            HStack(spacing: 18) {
                Picker("Rotate", selection: $edit.rotation) {
                    ForEach(Rotation.allCases) { Text($0.title).tag($0) }
                }
                .frame(width: 280)
                Toggle("Deinterlace", isOn: $edit.deinterlace).toggleStyle(.checkbox)
                Button("Reset effects") {
                    edit.brightness = 0; edit.contrast = 1; edit.saturation = 1; edit.hue = 0; edit.rotation = .none
                }
            }
        }
    }

    private func slider(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, format: String) -> some View {
        HStack {
            Text(name).frame(width: 80, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: format, value.wrappedValue)).monospacedDigit().frame(width: 54, alignment: .trailing)
        }
    }

    private var watermarkTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $edit.watermark.kind) {
                Text("Text").tag(Watermark.Kind.text)
                Text("Image").tag(Watermark.Kind.image)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 200)

            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    if edit.watermark.kind == .text {
                        TextField("Watermark text", text: $edit.watermark.text).frame(width: 300)
                        HStack(spacing: 14) {
                            Stepper("Size: \(edit.watermark.fontSize) pt", value: $edit.watermark.fontSize, in: 12...120, step: 2)
                            ColorPicker("Colour", selection: watermarkColor).fixedSize()
                        }
                    } else {
                        HStack {
                            Text(edit.watermark.imageURL?.lastPathComponent ?? "No image chosen").lineLimit(1).frame(maxWidth: 200, alignment: .leading)
                            Button("Choose…") { chooseWatermarkImage() }
                        }
                        slider("Scale", Binding(get: { Double(edit.watermark.imageScale) }, set: { edit.watermark.imageScale = Int($0) }),
                               10...200, format: "%.0f%%")
                            .frame(width: 320)
                    }
                    slider("Opacity", Binding(get: { edit.watermark.opacity * 100 }, set: { edit.watermark.opacity = $0 / 100 }),
                           10...100, format: "%.0f%%")
                        .frame(width: 320)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Position").font(.callout).foregroundStyle(.secondary)
                    Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(0..<3, id: \.self) { row in
                            GridRow {
                                ForEach(0..<3, id: \.self) { column in
                                    let position = WatermarkPosition(rawValue: row * 3 + column)!
                                    Button { edit.watermark.position = position } label: {
                                        Image(systemName: edit.watermark.position == position ? "circle.inset.filled" : "circle")
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                        }
                    }
                    Stepper("Margin: \(edit.watermark.margin) px", value: $edit.watermark.margin, in: 0...120, step: 4)
                }
                Button("Remove watermark") { edit.watermark = Watermark() }
            }
        }
    }

    private var watermarkColor: Binding<Color> {
        Binding(get: { Color(hex: edit.watermark.colorHex) }, set: { edit.watermark.colorHex = $0.hexString })
    }

    private func chooseWatermarkImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .gif, .bmp, .tiff, .heic]
        panel.canChooseDirectories = false
        if panel.runModal() == .OK { edit.watermark.imageURL = panel.url }
    }

    // MARK: Previews

    /// Edit state that changes the plain (left) picture.
    private var baseEdit: EditOptions {
        var base = EditOptions()
        base.deinterlace = edit.deinterlace
        return base
    }

    /// Edit state that changes the output (right) picture; trim does not.
    private var previewEdit: EditOptions {
        var preview = edit
        preview.trimStart = 0
        preview.trimEnd = nil
        return preview
    }

    private func loadOriginal() async {
        guard let ripper = model.ripper else { note = "ffmpeg is needed for previews."; return }
        try? await Task.sleep(nanoseconds: 200_000_000)
        if Task.isCancelled { return }
        loadingOriginal = true
        defer { loadingOriginal = false }
        do {
            let probe = try await model.probe(for: item)
            let data = try await ripper.previewFrame(title: item.title, at: position, edit: baseEdit, edited: false, probe: probe)
            if Task.isCancelled { return }
            if let image = NSImage(data: data) {
                original = image
                frameSize = image.size
            }
            note = nil
        } catch {
            if !Task.isCancelled { note = error.localizedDescription }
        }
    }

    private func loadOutput() async {
        guard let ripper = model.ripper else { return }
        try? await Task.sleep(nanoseconds: 250_000_000)
        if Task.isCancelled { return }
        loadingOutput = true
        defer { loadingOutput = false }
        do {
            let probe = try await model.probe(for: item)
            let data = try await ripper.previewFrame(title: item.title, at: position, edit: previewEdit, edited: true, probe: probe)
            if Task.isCancelled { return }
            output = NSImage(data: data)
            outputData = data
        } catch {
            if !Task.isCancelled { note = error.localizedDescription }
        }
    }

    private func detectBars() async {
        guard let ripper = model.ripper else { return }
        detecting = true
        defer { detecting = false }
        do {
            let probe = try await model.probe(for: item)
            let found = try await ripper.detectCrop(title: item.title, at: position, probe: probe)
            edit.crop = found
            note = found.isEmpty ? "No black bars found here. Try another scene." : nil
        } catch {
            note = error.localizedDescription
        }
    }

    private func snapshot(_ format: AppModel.SnapshotFormat) {
        guard let data = outputData else { note = "Wait for the preview to load."; return }
        do {
            let url = try model.saveSnapshot(data, title: item.title, at: position, as: format)
            note = "Saved \(url.lastPathComponent)"
            model.reveal(url)
        } catch {
            note = error.localizedDescription
        }
    }
}

// MARK: - Pieces

struct PreviewPane: View {
    let title: String
    let image: NSImage?
    let loading: Bool
    let crop: CropMargins?
    let frameSize: CGSize

    var body: some View {
        VStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            ZStack {
                Color.black
                if let image { Image(nsImage: image).resizable().scaledToFit() }
                if let crop, !crop.isEmpty, image != nil { CropOverlay(crop: crop, frameSize: frameSize) }
                if loading { ProgressView().controlSize(.small).padding(6).background(.regularMaterial, in: Capsule()) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}

struct CropOverlay: View {
    let crop: CropMargins
    let frameSize: CGSize

    var body: some View {
        GeometryReader { geo in
            let scale = min(geo.size.width / frameSize.width, geo.size.height / frameSize.height)
            let w = frameSize.width * scale, h = frameSize.height * scale
            let ox = (geo.size.width - w) / 2, oy = (geo.size.height - h) / 2
            let l = CGFloat(crop.left) * scale, t = CGFloat(crop.top) * scale
            let r = CGFloat(crop.right) * scale, b = CGFloat(crop.bottom) * scale
            let inner = CGRect(x: ox + l, y: oy + t, width: max(1, w - l - r), height: max(1, h - t - b))
            ZStack {
                Path { p in
                    p.addRect(CGRect(x: ox, y: oy, width: w, height: h))
                    p.addRect(inner)
                }
                .fill(Color.black.opacity(0.6), style: FillStyle(eoFill: true))
                Path(inner).stroke(Color.yellow, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
            }
        }
        .allowsHitTesting(false)
    }
}

/// A time field that shows h:mm:ss and accepts "90", "1:30" or "1:02:03".
struct TimecodeField: View {
    @Binding var seconds: Double
    var maximum: Double
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("0:00", text: $text)
            .frame(width: 84)
            .multilineTextAlignment(.center)
            .focused($focused)
            .onSubmit(commit)
            .onChange(of: focused) { if !$0 { commit() } }
            .onChange(of: seconds) { if !focused { text = formatDuration($0) } }
            .onAppear { text = formatDuration(seconds) }
    }

    private func commit() {
        guard text != formatDuration(seconds) else { return }
        let parts = text.split(separator: ":").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        if !parts.isEmpty, !parts.contains(where: { $0 == nil }) {
            let value = parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
            seconds = min(max(0, value), maximum)
        }
        text = formatDuration(seconds)
    }
}

extension Color {
    init(hex: String) {
        var value: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&value)
        self.init(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }

    var hexString: String {
        let color = NSColor(self).usingColorSpace(.sRGB) ?? .white
        return String(format: "%02X%02X%02X", Int(round(color.redComponent * 255)), Int(round(color.greenComponent * 255)),
                      Int(round(color.blueComponent * 255)))
    }
}
