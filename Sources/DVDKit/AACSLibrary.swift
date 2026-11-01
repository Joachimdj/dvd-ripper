import CryptoKit
import Foundation

/// Where DVD Ripper looks for the key file of encrypted Blu-rays, and what it tells the user about it.
/// It never contains, fetches or invents keys: a KEYDB.cfg is something the owner of the discs supplies.
public enum BluRayKeys {
    /// A key file chosen in the app (or with `dvdtool --keydb`). Takes precedence over the default places.
    public static var keyDatabasePath: String?

    /// Where DVD Ripper looks for KEYDB.cfg. libaacs itself reads `~/Library/Preferences/aacs/KEYDB.cfg` and
    /// `/Library/Preferences/aacs/KEYDB.cfg` on macOS; `~/.config/aacs/` is where other platforms keep it and is found too.
    public static var defaultLocations: [String] {
        let home = NSHomeDirectory()
        return ["\(home)/Library/Preferences/aacs/KEYDB.cfg", "\(home)/.config/aacs/KEYDB.cfg", "/Library/Preferences/aacs/KEYDB.cfg"]
    }

    /// The key file that will be used, if there is one: DVDRIPPER_KEYDB (tests), the chosen file, then the default places.
    public static func keyDatabase() -> URL? {
        let fm = FileManager.default
        // DVDRIPPER_KEYDB (tests) replaces the search: that file, or none when it is empty or missing.
        if let test = ProcessInfo.processInfo.environment["DVDRIPPER_KEYDB"] {
            return !test.isEmpty && fm.fileExists(atPath: test) ? URL(fileURLWithPath: test) : nil
        }
        var candidates: [String] = []
        if let chosen = keyDatabasePath, !chosen.isEmpty { candidates.append(chosen) }
        candidates += defaultLocations
        return candidates.first { fm.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    public static var installCommand: String { "brew install libaacs" }

    public static func message(for lock: BluRayLock) -> String {
        let places = "~/Library/Preferences/aacs/KEYDB.cfg (or ~/.config/aacs/KEYDB.cfg)"
        switch lock {
        case .libraryMissing:
            return "This Blu-ray is encrypted with AACS. DVD Ripper reads such discs through the open-source libaacs library and a key file (KEYDB.cfg) that you supply. libaacs is not installed: run “\(installCommand)”, put your KEYDB.cfg at \(places) (or choose it in the app), then check again."
        case .keyDatabaseMissing:
            return "This Blu-ray is encrypted with AACS. libaacs is installed, but it found no key file. DVD Ripper does not come with keys: put your KEYDB.cfg at \(places) (or choose it in the app), then check again."
        case .keyNotFound(let discID):
            let id = discID.map { " (disc ID \($0))" } ?? ""
            return "This Blu-ray is encrypted with AACS and libaacs found no usable key for it\(id). Your KEYDB.cfg needs an entry for this disc, or device keys together with a drive that can supply the disc’s volume ID. DVD Ripper does not supply keys."
        case .failed(let why):
            return "This Blu-ray is encrypted with AACS and could not be unlocked: \(why)"
        }
    }

    static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined() }

    /// The disc ID that KEYDB.cfg entries are filed under: the SHA-1 of AACS/Unit_Key_RO.inf.
    static func discID(root: URL) -> String? {
        guard let folder = DVDFiles.find(root, "AACS"), let file = DVDFiles.find(folder, "Unit_Key_RO.inf"),
              let data = try? Data(contentsOf: file) else { return nil }
        return hex(Array(Insecure.SHA1.hash(data: data)))
    }
}

/// libaacs, loaded at run time when it is installed (`brew install libaacs`).
///
/// libaacs holds the AACS logic: it reads the disc's AACS files, finds the disc's keys in KEYDB.cfg (or derives them
/// with device keys and the drive), and decrypts the 6144-byte aligned units of the .m2ts files. Nothing is linked or
/// bundled here; without the library this file does nothing and only unencrypted discs can be read.
final class AACSLibrary {
    private typealias OpenFn = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafeMutablePointer<Int32>?) -> OpaquePointer?
    private typealias OldOpenFn = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> OpaquePointer?
    private typealias CloseFn = @convention(c) (OpaquePointer?) -> Void
    private typealias InitFn = @convention(c) () -> OpaquePointer?
    private typealias OpenDeviceFn = @convention(c) (OpaquePointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Int32
    private typealias SelectFn = @convention(c) (OpaquePointer?, UInt32) -> Void
    private typealias DecryptFn = @convention(c) (OpaquePointer?, UnsafeMutablePointer<UInt8>?) -> Int32
    private typealias ErrorFn = @convention(c) (Int32) -> UnsafePointer<CChar>?

    private let initFn: InitFn?
    private let openDeviceFn: OpenDeviceFn?
    private let openFn: OpenFn?
    private let oldOpenFn: OldOpenFn?
    private let closeFn: CloseFn
    private let selectFn: SelectFn?
    private let decryptFn: DecryptFn
    private let errorFn: ErrorFn?
    let path: String

    private static let lock = NSLock()
    private static var loaded: AACSLibrary?

    /// Loads the library on first success; a failed attempt is retried next time, so installing it while the app runs is enough.
    static func load() -> AACSLibrary? {
        lock.lock()
        defer { lock.unlock() }
        if loaded == nil { loaded = AACSLibrary() }
        return loaded
    }

    static var searchedFolders: [String] { ["/opt/homebrew/lib", "/usr/local/lib", "/opt/local/lib"] }

    private init?() {
        // DVDRIPPER_AACS_LIBRARY (tests) replaces the search: only that file is tried, and an empty value means none.
        var candidates: [String] = []
        if let test = ProcessInfo.processInfo.environment["DVDRIPPER_AACS_LIBRARY"] {
            candidates = test.isEmpty ? [] : [test]
        } else {
            for folder in Self.searchedFolders {
                candidates += ["libaacs.0.dylib", "libaacs.dylib", "libaacs.1.dylib"].map { "\(folder)/\($0)" }
            }
        }
        // The library writes its progress and complaints to stderr. That is for DVDRIPPER_DEBUG; a setting of the
        // user's own (AACS_DEBUG_MASK) is left alone.
        if ProcessInfo.processInfo.environment["DVDRIPPER_DEBUG"] == nil { setenv("AACS_DEBUG_MASK", "0", 0) }
        guard let (handle, path) = candidates.lazy.compactMap({ candidate -> (UnsafeMutableRawPointer, String)? in
            guard FileManager.default.fileExists(atPath: candidate), let handle = dlopen(candidate, RTLD_NOW | RTLD_LOCAL) else { return nil }
            return (handle, candidate)
        }).first else { return nil }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            guard let address = dlsym(handle, name) else { return nil }
            return unsafeBitCast(address, to: type)
        }
        // aacs_init + aacs_open_device is the current way to open a disc; aacs_open2 and aacs_open are deprecated but older.
        initFn = symbol("aacs_init", as: InitFn.self)
        openDeviceFn = symbol("aacs_open_device", as: OpenDeviceFn.self)
        openFn = symbol("aacs_open2", as: OpenFn.self)
        oldOpenFn = symbol("aacs_open", as: OldOpenFn.self)
        guard (initFn != nil && openDeviceFn != nil) || openFn != nil || oldOpenFn != nil,
              let close = symbol("aacs_close", as: CloseFn.self),
              let decrypt = symbol("aacs_decrypt_unit", as: DecryptFn.self) else { return nil }
        closeFn = close
        decryptFn = decrypt
        selectFn = symbol("aacs_select_title", as: SelectFn.self)
        errorFn = symbol("aacs_error_str", as: ErrorFn.self)
        self.path = path
    }

    /// Opens the disc's AACS data. `root` is the folder that holds AACS/ and BDMV/. On failure the error code
    /// libaacs reported is returned (0 when the library did not say).
    func open(root: URL, keyDatabase: URL?) -> (session: AACSSession?, error: Int32) {
        var code: Int32 = 0
        var handle: OpaquePointer?
        func withPaths<R>(_ body: (UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> R) -> R {
            root.path.withCString { disc in
                if let keyDatabase { return keyDatabase.path.withCString { body(disc, $0) } }
                return body(disc, nil)
            }
        }
        if let initFn, let openDeviceFn {
            handle = initFn()
            if let created = handle {
                code = withPaths { openDeviceFn(created, $0, $1) }
                if code != 0 {
                    closeFn(created)
                    handle = nil
                }
            }
        } else if let openFn {
            handle = withPaths { openFn($0, $1, &code) }
        } else if let oldOpenFn {
            handle = withPaths { oldOpenFn($0, $1) }
        }
        guard let handle else { return (nil, code == 0 ? -1_000 : code) }
        return (AACSSession(library: self, handle: handle), 0)
    }

    /// What libaacs says about an error code, when it can say.
    func describe(_ code: Int32) -> String? {
        errorFn?(code).map { String(cString: $0) }
    }

    fileprivate var canSelectTitles: Bool { selectFn != nil }
    fileprivate func close(_ handle: OpaquePointer) { closeFn(handle) }
    fileprivate func select(_ handle: OpaquePointer, title: UInt32) { selectFn?(handle, title) }
    fileprivate func decrypt(_ handle: OpaquePointer, _ unit: UnsafeMutablePointer<UInt8>) -> Bool { decryptFn(handle, unit) != 0 }
}

/// One opened disc, and the decryption of its aligned units. libaacs handles are not thread-safe, so every call takes the lock.
final class AACSSession {
    static let unitSize = 6144

    private enum Selection: Equatable { case libraryDefault, title(UInt32) }

    private let library: AACSLibrary
    private let handle: OpaquePointer
    private let lock = NSLock()
    private var current: Selection?
    /// For each clip, the title selection that decrypts it: the CPS unit (and so the unit key) a clip belongs to depends on the title.
    private var selectionForClip: [String: Selection] = [:]

    fileprivate init(library: AACSLibrary, handle: OpaquePointer) {
        self.library = library
        self.handle = handle
    }

    deinit { library.close(handle) }

    /// Every aligned unit holds 32 source packets of 192 bytes; the transport stream sync byte follows each 4-byte header.
    /// Wrongly decrypted data fails this, so it is the proof that a key worked (the library's own return value is not relied on).
    static func looksDecrypted(_ unit: UnsafeBufferPointer<UInt8>) -> Bool {
        guard unit.count >= unitSize else { return false }
        for k in 0..<32 where unit[k * 192 + 4] != 0x47 { return false }
        return true
    }

    /// Whether the unit carries the "encrypted" flag (the copy permission bits of its first source packet).
    static func isEncrypted(_ unit: UnsafeBufferPointer<UInt8>) -> Bool { unit.count >= 1 && unit[0] & 0xC0 != 0 }

    /// Decrypts every flagged unit in `bytes` (a whole number of units from `clip`). Returns false when a unit could
    /// not be turned into valid transport stream data.
    func decrypt(_ bytes: UnsafeMutableBufferPointer<UInt8>, clip: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        for u in 0..<(bytes.count / Self.unitSize) {
            let start = u * Self.unitSize
            let unit = UnsafeMutableBufferPointer(rebasing: bytes[start..<start + Self.unitSize])
            guard Self.isEncrypted(UnsafeBufferPointer(unit)) else { continue }
            if selectionForClip[clip] == nil {
                guard let found = findSelection(for: unit) else { return false }
                selectionForClip[clip] = found
            }
            choose(selectionForClip[clip]!)
            _ = library.decrypt(handle, unit.baseAddress!)
            guard Self.looksDecrypted(UnsafeBufferPointer(unit)) else { return false }
            unit[0] &= 0x3F
        }
        return true
    }

    /// Without a selected title libaacs finds the right CPS unit itself, so that is the normal case. Selecting a title
    /// pins one; to go back, libaacs says to select 0xFFFF.
    private func choose(_ selection: Selection) {
        guard current != selection else { return }
        switch selection {
        case .title(let title): library.select(handle, title: title)
        case .libraryDefault: if current != nil { library.select(handle, title: 0xFFFF) }
        }
        current = selection
    }

    /// Finds the title selection that decrypts this unit: the library's own choice first, then, as a fallback, the first
    /// playback title (0) and the first few title numbers (a disc whose titles use different CPS units).
    private func findSelection(for unit: UnsafeMutableBufferPointer<UInt8>) -> Selection? {
        let candidates: [Selection] = library.canSelectTitles
            ? [.libraryDefault] + (0...8).map { Selection.title(UInt32($0)) } : [.libraryDefault]
        for candidate in candidates {
            choose(candidate)
            var trial = Array(unit)
            _ = trial.withUnsafeMutableBufferPointer { library.decrypt(handle, $0.baseAddress!) }
            if trial.withUnsafeBufferPointer({ Self.looksDecrypted($0) }) { return candidate }
        }
        return nil
    }
}

/// Whether libaacs and a key file can be found (for the command line and diagnostics).
public enum BluRayLibraries {
    public static func status() -> (libaacs: String?, keyDatabase: String?) {
        (AACSLibrary.load()?.path, BluRayKeys.keyDatabase()?.path)
    }
}
