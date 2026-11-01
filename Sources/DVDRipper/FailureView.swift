import AppKit
import DVDKit
import SwiftUI

/// Everything known about a rip that failed: what the user sees when they click the "Failed" mark.
struct RipFailure: Identifiable {
    let id = UUID()
    let when = Date()
    let disc: String
    let title: String
    let message: String
    let advice: [String]
    let technical: String?
    /// The settings in force, for a bug report.
    let settings: String

    init(error: Error, disc: String, title: String, profile: OutputProfile, skipLimit: Int, trim: String?) {
        self.disc = disc
        self.title = title
        message = error.localizedDescription
        if let dvd = error as? DVDError {
            advice = dvd.advice
            technical = dvd.technicalDetail
        } else {
            advice = []
            technical = String(describing: error)
        }
        settings = ["Format: \(profile.name)", "Skip limit: \(skipLimit)", trim.map { "Trim: \($0)" }].compactMap { $0 }.joined(separator: " · ")
    }

    /// Plain text for the clipboard and the log.
    var report: String {
        var lines = ["DVD Ripper: a rip failed", "When: \(when.formatted(date: .abbreviated, time: .standard))",
                     "Disc: \(disc)", "Title: \(title)", settings, "", message]
        if !advice.isEmpty { lines += ["", "What to try:"] + advice.map { "- " + $0 } }
        if let technical, !technical.isEmpty { lines += ["", "Details:", technical] }
        return lines.joined(separator: "\n")
    }
}

/// A plain-text record of failed rips, `~/Library/Logs/DVD Ripper/failures.log`, so that a failure can be looked at later.
enum FailureLog {
    static var url: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/DVD Ripper/failures.log")
    }

    static func append(_ failure: RipFailure) {
        // Scripted test runs (the DVDRIPPER_OPEN hooks) must not leave anything in the user's Library.
        guard ProcessInfo.processInfo.environment["DVDRIPPER_OPEN"] == nil else { return }
        let text = failure.report + "\n\n" + String(repeating: "-", count: 60) + "\n\n"
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(text.utf8))
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

/// The explanation that opens from the red "Failed" mark (and from "Why?" next to the summary).
struct FailureDetails: View {
    let failure: RipFailure
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Text("This rip failed").font(.headline)
                Spacer()
                Text(failure.when.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            }
            Text("\(failure.title) · \(failure.disc)").font(.subheadline).foregroundStyle(.secondary).lineLimit(2)

            VStack(alignment: .leading, spacing: 4) {
                Text("What happened").font(.subheadline.bold())
                Text(failure.message).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }

            if !failure.advice.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("What to try").font(.subheadline.bold())
                    ForEach(failure.advice, id: \.self) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("•")
                            Text(line).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            if let technical = failure.technical, !technical.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Technical details").font(.subheadline.bold())
                    ScrollView {
                        Text(technical).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 130)
                    .padding(6)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                }
            }

            Text(failure.settings).font(.caption).foregroundStyle(.secondary)

            HStack {
                Button(copied ? "Copied" : "Copy details") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(failure.report, forType: .string)
                    copied = true
                }
                Button("Show log") { NSWorkspace.shared.activateFileViewerSelecting([FailureLog.url]) }
                    .disabled(!FileManager.default.fileExists(atPath: FailureLog.url.path))
                    .help("Failed rips are also written to \(FailureLog.url.path)")
            }
        }
        .padding(16)
        .frame(width: 460)
    }
}
