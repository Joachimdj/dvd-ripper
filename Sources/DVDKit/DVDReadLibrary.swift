import Foundation

/// libdvdread, loaded at runtime when it is installed (`brew install libdvdread libdvdcss`).
///
/// libdvdread reads a DVD's title sets block by block and, when libdvdcss is present, hands CSS-scrambled
/// blocks back unscrambled: the same arrangement VLC and HandBrake use. Nothing is linked or bundled here;
/// without the libraries this file does nothing and discs are read straight from their files.
final class DVDReadLibrary {
    private typealias OpenFn = @convention(c) (UnsafePointer<CChar>) -> OpaquePointer?
    private typealias CloseFn = @convention(c) (OpaquePointer?) -> Void
    private typealias OpenFileFn = @convention(c) (OpaquePointer?, Int32, Int32) -> OpaquePointer?
    private typealias FileSizeFn = @convention(c) (OpaquePointer?) -> Int
    private typealias ReadBlocksFn = @convention(c) (OpaquePointer?, Int32, Int, UnsafeMutablePointer<UInt8>?) -> Int

    private let openReader: OpenFn
    private let closeReader: CloseFn
    private let openFile: OpenFileFn
    private let closeFile: CloseFn
    private let fileSize: FileSizeFn
    private let readBlocks: ReadBlocksFn

    /// Where libdvdread and libdvdcss were found, for diagnostics.
    let libdvdreadPath: String
    let libdvdcssPath: String?

    private static let lock = NSLock()
    private static var loaded: DVDReadLibrary?

    /// Loads the libraries on first success. A failed attempt is retried next time, so installing them while
    /// the app is running is enough (no restart).
    static func load() -> DVDReadLibrary? {
        lock.lock()
        defer { lock.unlock() }
        if loaded == nil { loaded = DVDReadLibrary() }
        return loaded
    }

    private init?() {
        let folders = ["/opt/homebrew/lib", "/usr/local/lib", "/opt/local/lib"]
        func firstLoadable(_ names: [String], global: Bool) -> (UnsafeMutableRawPointer, String)? {
            for folder in folders {
                for name in names {
                    let path = "\(folder)/\(name)"
                    if FileManager.default.fileExists(atPath: path),
                       let handle = dlopen(path, RTLD_NOW | (global ? RTLD_GLOBAL : RTLD_LOCAL)) { return (handle, path) }
                }
            }
            return nil
        }

        // libdvdcss first, kept global: libdvdread looks it up by bare name, and Homebrew's folder is not on
        // dyld's default search path for a GUI app.
        let css = firstLoadable(["libdvdcss.2.dylib", "libdvdcss.dylib"], global: true)
        guard let (handle, path) = firstLoadable(["libdvdread.8.dylib", "libdvdread.dylib", "libdvdread.4.dylib"], global: false) else {
            return nil
        }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            guard let address = dlsym(handle, name) else { return nil }
            return unsafeBitCast(address, to: type)
        }
        guard let open = symbol("DVDOpen", as: OpenFn.self),
              let close = symbol("DVDClose", as: CloseFn.self),
              let openFile = symbol("DVDOpenFile", as: OpenFileFn.self),
              let closeFile = symbol("DVDCloseFile", as: CloseFn.self),
              let size = symbol("DVDFileSize", as: FileSizeFn.self),
              let read = symbol("DVDReadBlocks", as: ReadBlocksFn.self) else { return nil }
        openReader = open
        closeReader = close
        self.openFile = openFile
        self.closeFile = closeFile
        fileSize = size
        readBlocks = read
        libdvdreadPath = path
        libdvdcssPath = css?.1
    }

    func makeReader(path: String) -> DVDReader? {
        guard let reader = openReader(path) else { return nil }
        return DVDReader(library: self, path: path, reader: reader)
    }

    // MARK: Used by DVDReader (which serializes the calls)

    fileprivate func openReader(path: String) -> OpaquePointer? { openReader(path) }
    fileprivate func open(_ reader: OpaquePointer, title: Int, menu: Bool) -> OpaquePointer? {
        // dvd_read_domain_t: 2 = menu VOBs, 3 = title VOBs
        openFile(reader, Int32(title), menu ? 2 : 3)
    }
    fileprivate func close(file: OpaquePointer) { closeFile(file) }
    fileprivate func close(reader: OpaquePointer) { closeReader(reader) }
    fileprivate func blocks(in file: OpaquePointer) -> Int { fileSize(file) }
    fileprivate func read(_ file: OpaquePointer, sector: Int, count: Int, into buffer: UnsafeMutablePointer<UInt8>) -> Int {
        readBlocks(file, Int32(sector), count, buffer)
    }
}

/// One opened disc (a mounted DVD, a folder or an ISO image) read through libdvdread.
/// libdvdread handles are not thread-safe, so every call takes the lock.
///
/// While libdvdread has a drive open, macOS will neither eject the disc nor unmount an image: a program that holds the
/// device open vetoes it. So the handle is not kept: after `idleSeconds` without a read it is closed, and the next read
/// opens it again (libdvdread then fetches the disc's keys once more, which takes a moment).
final class DVDReader {
    private static let idleSeconds: TimeInterval = 8

    /// Test hook: DVDRIPPER_FAKE_SLOW_READ="1:300:25" makes the first read that covers sector 300 of title set 1 take 25 s, as a
    /// drive does that retries a damaged spot.
    private static let fakeSlow: (vts: Int, sector: Int, seconds: Double)? = {
        let n = (ProcessInfo.processInfo.environment["DVDRIPPER_FAKE_SLOW_READ"] ?? "").split(separator: ":").compactMap { Double($0) }
        return n.count == 3 ? (Int(n[0]), Int(n[1]), n[2]) : nil
    }()
    private static let slowLock = NSLock()
    private static var slowDone = false

    private let library: DVDReadLibrary
    private let path: String
    private var reader: OpaquePointer?
    private let lock = NSLock()
    private var files: [Int: OpaquePointer] = [:]
    private var lastUse = Date()
    private var timer: DispatchSourceTimer?
    private let busyLock = NSLock()
    private var busyStart: Date?

    /// How long the drive call in progress has been running; nil when none is. (A drive that is retrying a damaged spot
    /// takes minutes to answer, and nothing else can read meanwhile: this lets the app say so.)
    var secondsBusy: TimeInterval? {
        busyLock.lock()
        defer { busyLock.unlock() }
        return busyStart.map { -$0.timeIntervalSinceNow }
    }

    private func markBusy(_ on: Bool) {
        busyLock.lock()
        busyStart = on ? Date() : nil
        busyLock.unlock()
    }

    fileprivate init(library: DVDReadLibrary, path: String, reader: OpaquePointer) {
        self.library = library
        self.path = path
        self.reader = reader
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in self?.releaseIfIdle() }
        timer.resume()
        self.timer = timer
    }

    deinit {
        timer?.cancel()
        closeAll()
    }

    /// Lets go of the drive now. Later reads reopen it.
    func release() {
        lock.lock()
        closeAll()
        lock.unlock()
    }

    private func releaseIfIdle() {
        lock.lock()
        defer { lock.unlock() }
        if reader != nil, Date().timeIntervalSince(lastUse) > Self.idleSeconds { closeAll() }
    }

    /// Caller holds the lock.
    private func closeAll() {
        files.values.forEach { library.close(file: $0) }
        files = [:]
        if let reader { library.close(reader: reader) }
        reader = nil
    }

    /// Caller holds the lock.
    private func file(title: Int, menu: Bool) -> OpaquePointer? {
        lastUse = Date()
        if reader == nil { reader = library.openReader(path: path) }
        guard let reader else { return nil }
        let key = title * 2 + (menu ? 1 : 0)
        if let known = files[key] { return known }
        guard let opened = library.open(reader, title: title, menu: menu) else { return nil }
        files[key] = opened
        return opened
    }

    /// Size in sectors of a title set's VOB data (or of its menu VOB; title 0 is the disc's own menu).
    func sectors(title: Int, menu: Bool = false) -> Int? {
        lock.lock()
        markBusy(true)
        defer { markBusy(false); lock.unlock() }
        guard let file = file(title: title, menu: menu) else { return nil }
        let n = library.blocks(in: file)
        return n > 0 ? n : nil
    }

    /// Unscrambled sectors, or nil when the data can't be read. Returns fewer than `count` near the end.
    func read(title: Int, menu: Bool = false, sector: Int, count: Int) -> Data? {
        lock.lock()
        markBusy(true)
        defer { markBusy(false); lock.unlock() }
        guard let file = file(title: title, menu: menu), count > 0 else { return nil }
        if let slow = Self.fakeSlow, !menu, slow.vts == title, slow.sector >= sector, slow.sector < sector + count {
            Self.slowLock.lock()
            let first = !Self.slowDone
            Self.slowDone = true
            Self.slowLock.unlock()
            if first { Thread.sleep(forTimeInterval: slow.seconds) }
        }
        var buffer = [UInt8](repeating: 0, count: count * sectorSize)
        let n = buffer.withUnsafeMutableBufferPointer { library.read(file, sector: sector, count: count, into: $0.baseAddress!) }
        lastUse = Date()
        guard n > 0 else { return nil }
        return Data(buffer.prefix(n * sectorSize))
    }
}

/// Whether the unlocking libraries can be found (for the command line and diagnostics).
public enum DVDLibraries {
    public static func status() -> (libdvdread: String?, libdvdcss: String?) {
        guard let library = DVDReadLibrary.load() else {
            let folders = ["/opt/homebrew/lib", "/usr/local/lib", "/opt/local/lib"]
            let css = folders.map { "\($0)/libdvdcss.2.dylib" }.first { FileManager.default.fileExists(atPath: $0) }
            return (nil, css)
        }
        return (library.libdvdreadPath, library.libdvdcssPath)
    }
}
