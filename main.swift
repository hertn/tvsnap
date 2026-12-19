// TVSnap: pick an Android TV, press Capture, and the TV's screen lands in the chosen folder (Desktop by default).
// A gallery shows every "TV *.png" in that folder to browse, select and trash, with a filmstrip in the big view.
// Talks to TVs with the adb binary bundled in Contents/Resources: classic network debugging on port 5555,
// or Android 11+ Wireless debugging after pairing with a code.
import SwiftUI
import AppKit
import ImageIO
import Network

struct TV: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var address: String  // "host:port"; a port other than 5555 means Wireless debugging (port can change)
    var host: String { address.split(separator: ":").first.map(String.init) ?? address }
}

// MARK: - adb

enum ADB {
    static let path = Bundle.main.path(forResource: "adb", ofType: nil)
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Android/sdk/platform-tools/adb").path

    struct Result { let code: Int32; let out: Data; let err: String
        var text: String { String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        var all: String { text + " " + err }
    }

    /// Starts the adb server with no pipes attached; a server launched from a piped
    /// command keeps the pipe open and the read would never finish.
    static func startServer() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["start-server"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    static func run(_ args: [String], timeout: TimeInterval = 20) -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let o = Pipe(), e = Pipe()
        p.standardOutput = o
        p.standardError = e
        do { try p.run() } catch { return Result(code: -1, out: Data(), err: error.localizedDescription) }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        var errData = Data()
        let g = DispatchGroup()
        g.enter()
        DispatchQueue.global().async { errData = e.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        let out = o.fileHandleForReading.readDataToEndOfFile()
        g.wait()
        p.waitUntilExit()
        killer.cancel()
        return Result(code: p.terminationStatus, out: out, err: String(decoding: errData, as: UTF8.self))
    }

    /// Current "ip:port" a paired (Wireless debugging) TV advertises over mDNS; the port changes on reboot.
    static func mdnsAddress(host: String) -> String? {
        run(["mdns", "services"], timeout: 5).text.split(separator: "\n")
            .filter { $0.contains("_adb-tls-connect") }
            .compactMap { $0.split(whereSeparator: { $0 == " " || $0 == "\t" }).last.map(String.init) }
            .first { $0.hasPrefix(host + ":") }
    }

    enum Failure: Error { case unauthorized, unreachable, other(String) }

    /// Connects and checks the TV answers. Retries once, because an idle link can go "offline".
    static func connect(_ address: String) -> Failure? {
        startServer()
        for attempt in 0..<2 {
            if attempt == 1 { _ = run(["disconnect", address], timeout: 5) }
            _ = run(["connect", address], timeout: 8)
            let s = run(["-s", address, "get-state"], timeout: 5)
            if s.text == "device" { return nil }
            if s.all.contains("unauthorized") { return .unauthorized }
        }
        return .unreachable
    }

    /// The TV's own name, nil when it can't be read.
    static func name(_ address: String) -> String? {
        for cmd in [["settings", "get", "global", "device_name"], ["getprop", "ro.product.model"]] {
            let r = run(["-s", address, "shell"] + cmd, timeout: 8)
            if r.code == 0, !r.text.isEmpty, r.text != "null" { return r.text }
        }
        return nil
    }
}

/// A shell kept open on one TV, so a capture command reaches the TV in a few milliseconds
/// instead of the ~300 ms a fresh adb connection takes.
final class Session {
    private(set) var address: String
    private let lock = NSLock()      // guards the fields below
    private let startLock = NSLock() // one start at a time
    private var proc: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var waiters: [Int: CheckedContinuation<Int32?, Never>] = [:]
    private var counter = 0

    init(address: String) { self.address = address }
    deinit { stop() }

    private var running: Bool { lock.lock(); defer { lock.unlock() }; return proc?.isRunning ?? false }

    func stop() {
        lock.lock(); let p = proc; proc = nil; input = nil; lock.unlock()
        if p?.isRunning == true { p?.terminate() }
    }

    /// Opens the shell if needed. Blocking; call off the main thread.
    func start() -> ADB.Failure? {
        startLock.lock(); defer { startLock.unlock() }
        if running { return nil }
        if !address.hasSuffix(":5555"), let a = ADB.mdnsAddress(host: String(address.split(separator: ":")[0])) { address = a }
        if let f = ADB.connect(address) { return f }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ADB.path)
        p.arguments = ["-s", address, "shell"]
        let i = Pipe(), o = Pipe()
        p.standardInput = i
        p.standardOutput = o
        p.standardError = FileHandle.nullDevice
        o.fileHandleForReading.readabilityHandler = { [weak self] h in self?.received(h.availableData) }
        p.terminationHandler = { [weak self] _ in self?.died() }
        do { try p.run() } catch { return .other(error.localizedDescription) }
        lock.lock(); proc = p; input = i.fileHandleForWriting; buffer = Data(); lock.unlock()
        return nil
    }

    private func received(_ d: Data) {
        lock.lock()
        buffer.append(d)
        var done: [(Int, Int32)] = []
        while let nl = buffer.firstIndex(of: 10) {
            let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...nl)
            let parts = line.split(separator: " ")
            if parts.count == 3, parts[0] == "tvsnap", let n = Int(parts[1]), let c = Int32(parts[2]) { done.append((n, c)) }
        }
        lock.unlock()
        for (n, c) in done { finish(n, c) }
    }

    private func died() {
        lock.lock(); let ids = Array(waiters.keys); proc = nil; input = nil; lock.unlock()
        for n in ids { finish(n, nil) }
    }

    private func finish(_ n: Int, _ code: Int32?) {
        lock.lock(); let w = waiters.removeValue(forKey: n); lock.unlock()
        w?.resume(returning: code)
    }

    /// Captures the screen now and returns it as PNG.
    func capture() async -> Swift.Result<Data, ADB.Failure> {
        if !running, let f = start() { return .failure(f) }
        lock.lock(); counter += 1; let n = counter; lock.unlock()
        let file = "/data/local/tmp/tvsnap-\(n).raw"
        // Run in the background on the TV so presses in quick succession each capture right away.
        let cmd = Data("(screencap \(file); echo \"tvsnap \(n) $?\") &\n".utf8)
        let code: Int32? = await withCheckedContinuation { c in
            lock.lock(); waiters[n] = c; let inp = input; lock.unlock()
            if let inp { do { try inp.write(contentsOf: cmd) } catch { finish(n, nil) } } else { finish(n, nil) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) { self.finish(n, nil) }
        }
        guard let code else { stop(); return .failure(.unreachable) }
        guard code == 0 else { return .failure(.other("The TV refused the screenshot (code \(code))")) }
        let r = ADB.run(["-s", address, "exec-out", "cat \(file); rm -f \(file)"], timeout: 60)
        guard let png = Raw.png(r.out) else { return .failure(.other("The TV sent an unreadable image")) }
        return .success(png)
    }
}

// MARK: - Network scan

enum Scan {
    /// Every other address on the Mac's Wi-Fi/Ethernet networks.
    /// shortcut: assumes /24 home networks; bigger subnets need a smarter scan.
    static func hosts() -> [String] {
        var result = Set<String>()
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let i = p.pointee
            guard String(cString: i.ifa_name).hasPrefix("en"),  // skip VPN and loopback interfaces
                  let a = i.ifa_addr, a.pointee.sa_family == UInt8(AF_INET),
                  i.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            let me = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            guard me >> 24 != 169 else { continue }  // link-local, no real network
            let base = me & 0xFFFF_FF00
            for n in UInt32(1)...254 where base | n != me {
                let h = base | n
                result.insert("\(h >> 24 & 255).\(h >> 16 & 255).\(h >> 8 & 255).\(h & 255)")
            }
        }
        return result.sorted()
    }

    static func portOpen(_ host: String, _ port: UInt16 = 5555) async -> Bool {
        await withCheckedContinuation { cont in
            let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            let lock = NSLock()
            var done = false
            func finish(_ ok: Bool) {
                lock.lock(); defer { lock.unlock() }
                guard !done else { return }
                done = true
                conn.cancel()
                cont.resume(returning: ok)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .waiting, .cancelled: finish(false)
                default: break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { finish(false) }
        }
    }
}

// MARK: - Store

@MainActor
final class Store: ObservableObject {
    @Published var shots: [URL] = []
    @Published var status = ""
    @Published var pending = 0
    @Published var scanning = false
    @Published var copiedEdit = UserDefaults.standard.data(forKey: "copiedEdit").flatMap { try? JSONDecoder().decode(Adjust.self, from: $0) } {
        didSet { UserDefaults.standard.set(copiedEdit.flatMap { try? JSONEncoder().encode($0) }, forKey: "copiedEdit") }
    }  // what Paste Edits applies: the last edit saved with Done, or Copy Edits; kept across launches
    @Published var pasting = false
    @Published var rev = 0  // bumped when a shot's pixels change in place (edit, revert), so views reload it
    @Published private(set) var undoTrash: [[TrashedShot]] = []  // one entry per delete, newest last
    @Published var showTVs = false
    @Published var tvs: [TV] = [] { didSet { save() } }
    @Published var selectedID: UUID? { didSet { UserDefaults.standard.set(selectedID?.uuidString, forKey: "selected"); warmUp() } }
    @Published var folder: URL { didSet { UserDefaults.standard.set(folder.path, forKey: "folder"); reload() } }
    private var sessions: [UUID: Session] = [:]

    var selected: TV? { tvs.first { $0.id == selectedID } ?? tvs.first }

    init() {
        let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        folder = UserDefaults.standard.string(forKey: "folder").map { URL(fileURLWithPath: $0) } ?? desktop
        if let d = UserDefaults.standard.data(forKey: "tvs"), let t = try? JSONDecoder().decode([TV].self, from: d) { tvs = t }
        selectedID = UserDefaults.standard.string(forKey: "selected").flatMap(UUID.init) ?? tvs.first?.id
        status = tvs.isEmpty ? "Add a TV to start" : "Press Space or click the shutter"
    }

    private func save() {
        if let d = try? JSONEncoder().encode(tvs) { UserDefaults.standard.set(d, forKey: "tvs") }
        for id in sessions.keys where !tvs.contains(where: { $0.id == id }) { sessions.removeValue(forKey: id)?.stop() }
        if selectedID == nil || !tvs.contains(where: { $0.id == selectedID }) { selectedID = tvs.first?.id }
    }

    private func session(_ tv: TV) -> Session {
        if let s = sessions[tv.id], s.address == tv.address || !tv.address.hasSuffix(":5555") { return s }
        sessions[tv.id]?.stop()
        let s = Session(address: tv.address)
        sessions[tv.id] = s
        return s
    }

    /// Opens the selected TV's shell ahead of time so the first press is instant too.
    func warmUp() {
        guard let tv = selected else { return }
        let s = session(tv)
        Task.detached { _ = s.start() }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Save Here"
        panel.message = "Choose where TVSnap saves screenshots"
        if panel.runModal() == .OK, let url = panel.url { folder = url }
    }

    func reload() {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        // Names start with the timestamp ("TV 2026-11-28 at 18.03.59 - Bedroom.png"), so name order = time order.
        shots = all.filter { $0.lastPathComponent.hasPrefix("TV ") && $0.pathExtension.lowercased() == "png" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func capture() {
        guard let tv = selected else { return }
        let s = session(tv)
        let stamp = Self.stamp.string(from: Date())  // the moment of the press, not when the file arrives
        pending += 1
        status = "Capturing \(tv.name)…"
        Task.detached {
            let result = await s.capture()
            await MainActor.run { self.done(tv, s, stamp, result) }
        }
    }

    private func done(_ tv: TV, _ s: Session, _ stamp: String, _ result: Swift.Result<Data, ADB.Failure>) {
        pending -= 1
        if s.address != tv.address, let i = tvs.firstIndex(where: { $0.id == tv.id }) { tvs[i].address = s.address }  // paired TV got a new port
        switch result {
        case .success(let png):
            let safe = tv.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            var url = folder.appendingPathComponent("TV \(stamp) - \(safe).png")
            var n = 2
            while FileManager.default.fileExists(atPath: url.path) {
                url = folder.appendingPathComponent("TV \(stamp) - \(safe) \(n).png"); n += 1
            }
            do {
                try png.write(to: url)
                if pending == 0 { status = "Saved to \(folder.lastPathComponent)" }
                reload()
                NotificationCenter.default.post(name: .tvsnapSaved, object: url)
            }
            catch { fail("Could not save: \(error.localizedDescription)") }
        case .failure(.unauthorized): fail("Allow this Mac on \(tv.name) (a prompt is on the TV), then try again")
        case .failure(.unreachable): fail("Can't reach \(tv.name). Is it on?")
        case .failure(.other(let msg)): fail(msg)
        }
        reload()
    }

    private func fail(_ msg: String) { status = msg; NSSound.beep() }

    static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return f
    }()

    /// Adds one TV by IP (port 5555 unless given). Used by manual add, the scan and pairing.
    func add(_ input: String) async -> Bool {
        let s = input.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, !s.contains(" ") else { return false }
        let address = s.contains(":") ? s : s + ":5555"
        if tvs.contains(where: { $0.address == address }) { status = "Already in the list"; return true }
        status = "Connecting to \(address)…"
        let (failure, name) = await Task.detached { () -> (ADB.Failure?, String?) in
            let f = ADB.connect(address)
            return (f, f == nil ? ADB.name(address) : nil)
        }.value
        if case .unreachable = failure { status = "No TV answered at \(address). Is debugging on?"; return false }
        let host = address.split(separator: ":").first.map(String.init) ?? address
        tvs.append(TV(name: name ?? "Android TV (\(host))", address: address))
        status = name == nil ? "Added. Allow this Mac on the TV (a prompt is on screen)" : "Added \(name!)"
        return true
    }

    /// Wireless debugging: pair with the code the TV shows, then find its connect port over mDNS.
    func pair(_ input: String, code: String) async -> Bool {
        let address = input.trimmingCharacters(in: .whitespaces)
        let code = code.trimmingCharacters(in: .whitespaces)
        guard address.contains(":"), !code.isEmpty else {
            status = "Type the IP address & port and the code from the TV's pairing screen"; return false
        }
        status = "Pairing with \(address)…"
        let r = await Task.detached { () -> ADB.Result in ADB.startServer(); return ADB.run(["pair", address, code], timeout: 20) }.value
        guard r.all.contains("Successfully paired") else {
            status = "Pairing failed. Check the code and port (the code changes each time)"; NSSound.beep(); return false
        }
        let host = String(address.split(separator: ":")[0])
        status = "Paired. Finding the TV…"
        for _ in 0..<12 {
            if let a = await Task.detached(operation: { ADB.mdnsAddress(host: host) }).value { return await add(a) }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        status = "Paired. Now type the IP address & port shown on the Wireless debugging screen and click Add"
        return true
    }

    func scan() {
        guard !scanning else { return }
        scanning = true
        status = "Looking for TVs…"
        Task {
            let hosts = Scan.hosts()
            let open = await withTaskGroup(of: String?.self) { g -> [String] in
                for h in hosts { g.addTask { await Scan.portOpen(h) ? h : nil } }
                var r: [String] = []
                for await h in g { if let h { r.append(h) } }
                return r.sorted()
            }
            var added = 0
            for h in open where !tvs.contains(where: { $0.host == h }) {
                if await add(h) { added += 1 }
            }
            scanning = false
            if open.isEmpty { status = "No TVs found. Turn on USB debugging on the TV (see setup steps)" }
            else if added == 0 { status = "No new TVs found" }
            else { status = "Found \(added) new TV\(added == 1 ? "" : "s")" + (status.contains("Allow") ? ". Allow this Mac on the TV" : "") }
        }
    }

    /// Moves files to the Trash (recoverable), remembering where they went so Undo can put them back.
    func trash(_ urls: [URL]) {
        var failed = 0
        var moved: [TrashedShot] = []
        for u in urls {
            var out: NSURL?
            do { try FileManager.default.trashItem(at: u, resultingItemURL: &out); if let t = out as URL? { moved.append(TrashedShot(original: u, inTrash: t)) } }
            catch { failed += 1 }
        }
        if !moved.isEmpty { undoTrash.append(moved) }
        if failed > 0 { fail("Could not move \(failed) file\(failed == 1 ? "" : "s") to the Trash") }
        else { status = "Moved \(urls.count) to Trash" }
        reload()
    }

    /// Puts the last deleted shots back where they were and selects them.
    func undoDelete(_ b: Browse) {
        guard let last = undoTrash.popLast() else { return }
        var back: [URL] = []
        for t in last { if (try? FileManager.default.moveItem(at: t.inTrash, to: t.original)) != nil { back.append(t.original) } }
        reload()
        if back.count < last.count { fail("Could not put back \(last.count - back.count) file\(last.count - back.count == 1 ? "" : "s"). Was the Trash emptied?") }
        else { status = "Put back \(back.count) from Trash" }
        guard let first = shots.first(where: back.contains) else { return }
        b.sel.current = first
        b.sel.urls = b.big ? [first] : Set(back)
    }

    func saveEdit(_ url: URL, _ a: Adjust) {
        guard a != Originals.settings(url) else { return }
        do {
            try Originals.save(url, a)
            status = "Saved edit"
            if a != Adjust() { copiedEdit = a }
        } catch { fail("Could not save the edit: \(error.localizedDescription)") }
        changed(url)
    }

    func copyEdits(_ url: URL) {
        copiedEdit = Originals.settings(url)
        status = "Copied edits"
    }

    /// Applies the copied edit to each shot, replacing any edit it had, off the main thread so a big batch doesn't freeze the window.
    func pasteEdits(_ urls: [URL]) {
        guard let e = copiedEdit, !urls.isEmpty, !pasting else { return }
        pasting = true
        status = "Applying edits to \(urls.count)…"
        Task.detached {
            var failed = 0
            for u in urls where Originals.settings(u) != e {
                do { try Originals.save(u, e) } catch { failed += 1 }
            }
            let failedCount = failed
            await MainActor.run {
                urls.forEach { thumbCache.removeObject(forKey: $0 as NSURL) }
                self.rev += 1
                self.pasting = false
                if failedCount > 0 { self.fail("Could not edit \(failedCount) of \(urls.count)") }
                else { self.status = "Pasted edits to \(urls.count)" }
            }
        }
    }

    func revert(_ url: URL) {
        do { try Originals.revert(url); status = "Reverted to original" } catch { fail("Could not revert: \(error.localizedDescription)") }
        changed(url)
    }

    private func changed(_ url: URL) {
        thumbCache.removeObject(forKey: url as NSURL)
        rev += 1
    }

    func stopAll() { sessions.values.forEach { $0.stop() } }
}

// MARK: - Browsing state (lives in Store so menu commands and views share it)

/// Selection: click selects one, Cmd-click toggles, Shift-click selects a range; `current` is the shot in the big view.
struct Selection {
    var urls = Set<URL>()
    var current: URL?
}

struct TrashedShot { let original, inTrash: URL }

final class Browse: ObservableObject {
    @Published var sel = Selection()
    @Published var big = false
    @Published var info = false  // Info sidebar
    @Published var edit = false  // editor open on sel.current
    @Published var flash = false
}

extension Store {
    func click(_ url: URL, _ b: Browse) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if b.sel.urls.contains(url) { b.sel.urls.remove(url) } else { b.sel.urls.insert(url) }
            b.sel.current = url
        } else if flags.contains(.shift), let c = b.sel.current, let i = shots.firstIndex(of: c), let j = shots.firstIndex(of: url) {
            b.sel.urls.formUnion(shots[min(i, j)...max(i, j)])
        } else {
            b.sel.urls = [url]
            b.sel.current = url
        }
    }

    func open(_ url: URL, _ b: Browse) { b.sel.urls = [url]; b.sel.current = url; b.big = true }

    func step(_ d: Int, _ b: Browse) {
        guard !shots.isEmpty else { return }
        let i = b.sel.current.flatMap { shots.firstIndex(of: $0) } ?? (d > 0 ? -1 : shots.count)
        let j = min(max(i + d, 0), shots.count - 1)
        b.sel.urls = [shots[j]]
        b.sel.current = shots[j]
    }

    /// What Delete acts on: the selection, or the shot on screen in the big view.
    func targets(_ b: Browse) -> [URL] {
        if !b.sel.urls.isEmpty { return Array(b.sel.urls) }
        if b.big, let c = b.sel.current { return [c] }
        return []
    }

    func delete(_ targets: [URL], _ b: Browse) {
        guard !targets.isEmpty else { return }
        let first = targets.compactMap { shots.firstIndex(of: $0) }.min() ?? 0
        trash(targets)
        if shots.isEmpty { b.sel = Selection(); b.big = false; return }
        // Land on the shot that took the place of the first deleted one, so a run of bad ones can be cleared quickly.
        let next = shots[min(first, shots.count - 1)]
        b.sel.current = next
        b.sel.urls = b.big ? [next] : []
    }
}

// MARK: - Views

let thumbCache = NSCache<NSURL, NSImage>()
let shutterSound = NSSound(contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Shutter.aif", byReference: true)

func loadImage(_ url: URL, maxPixels: Int) -> NSImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
              kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceThumbnailMaxPixelSize: maxPixels,
          ] as CFDictionary) else { return nil }
    return NSImage(cgImage: cg, size: .zero)
}

func label(_ url: URL) -> String {
    String(url.deletingPathExtension().lastPathComponent.dropFirst(3))  // drop "TV "
}

struct Thumb: View {
    let url: URL
    var fill = false
    @EnvironmentObject var store: Store
    @State private var image: NSImage?
    var body: some View {
        ZStack {
            Rectangle().fill(Color(white: 0.12))
            if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: fill ? .fill : .fit) }
        }
        .clipped()
        .task(id: "\(url.path)#\(store.rev)") {
            if let c = thumbCache.object(forKey: url as NSURL) { image = c; return }
            let u = url
            image = await Task.detached { loadImage(u, maxPixels: 480) }.value
            if let image { thumbCache.setObject(image, forKey: url as NSURL) }
        }
    }
}

struct BigImage: View {
    let url: URL
    var doubleClick: () -> Void
    @EnvironmentObject var store: Store
    @State private var image: NSImage?
    var body: some View {
        ZStack {
            Color.backdrop
            ZoomImage(image: image, key: url.path, doubleClick: doubleClick,
                      showInFinder: { NSWorkspace.shared.activateFileViewerSelecting([url]) })
        }
        .task(id: "\(url.path)#\(store.rev)") {
            let u = url
            image = await Task.detached { NSImage(contentsOf: u) }.value
        }
    }
}

/// iPhone-camera shutter: white ring with a white disc that squeezes while pressed.
struct ShutterStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Shutter(pressed: configuration.isPressed) }
    struct Shutter: View {
        let pressed: Bool
        @Environment(\.isEnabled) var enabled
        @State private var hover = false
        var body: some View {
            ZStack {
                Circle().strokeBorder(Color.white, lineWidth: 4).frame(width: 66, height: 66)
                Circle().fill(Color.white).frame(width: 52, height: 52)
                    .scaleEffect(pressed ? 0.84 : (hover ? 0.95 : 1))
            }
            .opacity(enabled ? 1 : 0.35)
            .contentShape(Circle())
            .animation(.easeOut(duration: 0.12), value: pressed)
            .animation(.easeOut(duration: 0.12), value: hover)
            .onHover { hover = $0 }
        }
    }
}

struct ShotCell: View {
    let url: URL
    let selected: Bool
    var current = false
    var caption = true
    @State private var hover = false
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Thumb(url: url)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : (current ? Color.white : Color.white.opacity(hover ? 0.25 : 0.08)),
                                  lineWidth: selected || current ? 3 : 1))
                .overlay(alignment: .topTrailing) {
                    if selected && caption {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 18))
                            .symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor)
                            .padding(7)
                    }
                }
                .opacity(caption || selected || current ? 1 : 0.55)
            if caption {
                Text(label(url)).font(.callout).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .accessibilityElement()
        .accessibilityLabel(label(url))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

struct ContentView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var b: Browse
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
            ZStack {
                if store.shots.isEmpty {
                    empty
                } else if b.edit, let cur = b.sel.current, store.shots.contains(cur) {
                    EditorView(url: cur) { b.edit = false }.id(cur)
                } else if b.big, let cur = b.sel.current, store.shots.contains(cur) {
                    bigView(cur)
                } else {
                    grid
                }
                Color.white.opacity(b.flash ? 0.55 : 0).allowsHitTesting(false)  // shutter flash
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Beside the picture, not over it, so the picture shrinks to fit and nothing is hidden.
                if b.info && !b.edit && !store.shots.isEmpty {
                    InfoPanel(url: infoURL).transition(.move(edge: .trailing))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: b.info)
            if !b.edit { cameraBar }
        }
        .background(Color.panel)
        .background(shortcuts)
        .frame(minWidth: 720, minHeight: 500)
        .navigationTitle("TVSnap")
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .sheet(isPresented: $store.showTVs) { TVsSheet().environmentObject(store) }
        .onAppear {
            store.reload()
            if store.tvs.isEmpty { store.showTVs = true; store.scan() } else { store.warmUp() }  // first run: go straight to finding TVs
            // Start in the big view on the newest shot.
            b.big = true
            b.sel.current = store.shots.first
            b.sel.urls = store.shots.first.map { [$0] } ?? []
        }
        .onReceive(NotificationCenter.default.publisher(for: .tvsnapSaved)) { n in
            // In the big view, jump to the shot just taken. The very first shot also opens the big view.
            guard let url = n.object as? URL, !b.edit, b.big || store.shots.count == 1 else { return }
            store.open(url, b)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.reload()
            store.warmUp()
        }
        .onReceive(NotificationCenter.default.publisher(for: .tvsnapCaptured)) { _ in shutterFeedback() }
        .onChange(of: store.shots) { shots in
            b.sel.urls.formIntersection(shots)
            if let c = b.sel.current, !shots.contains(c) { b.sel.current = nil; b.edit = false }
        }
    }

    /// The shot the Info sidebar describes: the one on screen, or the only one selected.
    var infoURL: URL? {
        if b.big { return b.sel.current }
        return b.sel.urls.count == 1 ? b.sel.urls.first : nil
    }

    var subtitle: String {
        if b.big, let c = b.sel.current, let i = store.shots.firstIndex(of: c) { return "\(i + 1) of \(store.shots.count) · \(store.status)" }
        if b.sel.urls.count > 0 { return "\(b.sel.urls.count) selected · \(store.status)" }
        return store.status
    }

    @ToolbarContentBuilder var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            if b.big && !b.edit {
                Button { b.big = false } label: { Label("All Screenshots", systemImage: "square.grid.2x2") }
                    .help("Back to all screenshots (Esc)")
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if b.big && !b.edit {
                Button { b.edit = true } label: { Label("Edit", systemImage: "slider.horizontal.3") }
                    .help("Crop, rotate and adjust this screenshot (⌘E)")
            }
            Button { b.info.toggle() } label: { Label("Info", systemImage: b.info ? "info.circle.fill" : "info.circle") }
                .disabled(b.edit)
                .help("Show info about the screenshot (⌘I)")
            Button { store.chooseFolder() } label: { Label(store.folder.lastPathComponent, systemImage: "folder") }
                .labelStyle(.titleAndIcon)
                .help("Save screenshots to \(store.folder.path)")
            Button { store.showTVs = true } label: { Label("Manage TVs", systemImage: "tv") }
                .help("Add, rename or remove TVs (⇧⌘T)")
            if store.copiedEdit != nil && !b.edit {
                Button { store.pasteEdits(store.targets(b)) } label: { Label("Paste Edits", systemImage: "doc.on.clipboard") }
                    .disabled(store.pasting || store.targets(b).isEmpty)
                    .help("Apply your last edit to the selected screenshots (⇧⌘V)")
            }
            Button { store.delete(store.targets(b), b) } label: { Label("Move to Trash", systemImage: "trash") }
                .disabled(b.edit || store.targets(b).isEmpty)
                .help("Move the selected screenshots to the Trash (⌫)")
        }
    }

    var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: store.tvs.isEmpty ? "tv" : "camera.viewfinder")
                .font(.system(size: 44, weight: .light)).foregroundColor(.secondary)
            Text(store.tvs.isEmpty ? "Add your TV to take screenshots" : "Press the shutter or Space to grab your TV's screen")
                .font(.title3).foregroundColor(.secondary)
            if store.tvs.isEmpty { Button("Add TV…") { store.showTVs = true }.controlSize(.large) }
        }
    }

    var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 16)], spacing: 18) {
                ForEach(store.shots, id: \.self) { url in
                    ShotCell(url: url, selected: b.sel.urls.contains(url))
                        .onTapGesture {
                            if NSApp.currentEvent?.clickCount == 2 { store.open(url, b) } else { store.click(url, b) }
                        }
                        .contextMenu {
                            Button("Open") { store.open(url, b) }
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(b.sel.urls.contains(url) ? Array(b.sel.urls) : [url]) }
                            Divider()
                            Button(b.sel.urls.contains(url) && b.sel.urls.count > 1 ? "Move \(b.sel.urls.count) to Trash" : "Move to Trash") {
                                store.delete(b.sel.urls.contains(url) ? Array(b.sel.urls) : [url], b)
                            }
                        }
                }
            }
            .padding(20)
        }
    }

    func bigView(_ cur: URL) -> some View {
        VStack(spacing: 0) {
            BigImage(url: cur) { b.big = false }.frame(maxWidth: .infinity, maxHeight: .infinity)
            // Filmstrip: where you are in the whole set; click, Cmd-click and Shift-click work like the grid.
            GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 6) {
                        ForEach(store.shots, id: \.self) { url in
                            ShotCell(url: url, selected: b.sel.urls.contains(url) && b.sel.urls.count > 1, current: url == cur, caption: false)
                                .frame(height: 58)
                                .id(url)
                                .onTapGesture { store.click(url, b) }
                        }
                    }
                    // Half the strip's width at each end, so even the first and last shot can sit in the centre:
                    // the strip moves under a fixed current shot, like Photos and Lightroom.
                    .padding(.horizontal, max(12, geo.size.width / 2 - 58 * 16 / 9 / 2)).padding(.vertical, 8)
                }
                .onAppear { proxy.scrollTo(cur, anchor: .center) }
                // No animation: the highlight changes at once, so an animated scroll would show it jump off centre first.
                .onChange(of: cur) { c in proxy.scrollTo(c, anchor: .center) }
            }
            }
            .frame(height: 74)
        }
    }

    /// Camera-style bar: latest shot on the left, shutter in the middle, TV switcher on the right.
    var cameraBar: some View {
        HStack {
            Group {
                if let latest = store.shots.first {
                    Button { store.open(latest, b) } label: {
                        Thumb(url: latest, fill: true).frame(width: 52, height: 52)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.2)))
                            .overlay { if store.pending > 0 { ProgressView().controlSize(.small) } }
                    }
                    .buttonStyle(.plain)
                    .help("Open the latest screenshot")
                    .accessibilityLabel("Latest screenshot")
                } else if store.pending > 0 {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: store.captureNow) { EmptyView() }
                .buttonStyle(ShutterStyle())
                .disabled(store.tvs.isEmpty)
                .help("Take a screenshot (Space)")
                .accessibilityLabel("Take Screenshot")

            Group {
                if !store.tvs.isEmpty {
                    Menu {
                        Picker("TV", selection: $store.selectedID) {
                            ForEach(store.tvs) { Text($0.name).tag(Optional($0.id)) }
                        }
                        .pickerStyle(.inline).labelsHidden()
                        Divider()
                        Button("Manage TVs…") { store.showTVs = true }
                    } label: {
                        Label(store.selected?.name ?? "TV", systemImage: "tv")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
                    .help("Which TV to capture")
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 24)
        .frame(height: 96)
        .background(Color(white: 0.11))
    }

    func shutterFeedback() {
        shutterSound?.stop()
        shutterSound?.play()
        guard !reduceMotion else { return }
        b.flash = true
        DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.35)) { b.flash = false } }
    }

    /// Plain-key shortcuts for the main window only (the TVs sheet's text fields keep their keys).
    var shortcuts: some View {
        Group { if !b.edit {
            Button("") { store.step(-1, b) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { store.step(1, b) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("") { store.delete(store.targets(b), b) }.keyboardShortcut(.delete, modifiers: [])
            Button("") { b.sel.urls = Set(store.shots) }.keyboardShortcut("a", modifiers: .command)
            Button("") { if b.sel.current != nil { b.big = true } }.keyboardShortcut(.return, modifiers: [])
            Button("") { b.big = false }.keyboardShortcut(.escape, modifiers: [])
        } }
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }
}

extension Notification.Name {
    static let tvsnapCaptured = Notification.Name("tvsnapCaptured")
    static let tvsnapSaved = Notification.Name("tvsnapSaved")
}

extension Store {
    /// Capture plus camera feedback (sound and flash) at the moment of the press.
    func captureNow() {
        guard selected != nil else { return }
        capture()
        NotificationCenter.default.post(name: .tvsnapCaptured, object: nil)
    }
}

struct TVsSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State private var ip = ""
    @State private var pairAddress = ""
    @State private var pairCode = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("TVs").font(.title2.weight(.semibold))
            if store.tvs.isEmpty {
                Text("No TVs yet. Click Find TVs, or type a TV's IP address.").foregroundColor(.secondary)
            } else {
                List {
                    ForEach($store.tvs) { $tv in
                        HStack {
                            Image(systemName: "tv").foregroundColor(.secondary)
                            TextField("Name", text: $tv.name).textFieldStyle(.plain)
                            Text(tv.address).foregroundColor(.secondary).font(.callout.monospacedDigit())
                            Button { store.tvs.removeAll { $0.id == tv.id } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless).help("Remove this TV").accessibilityLabel("Remove \(tv.name)")
                        }
                    }
                }
                .frame(minHeight: 110)
            }
            HStack {
                Button { store.scan() } label: { Label("Find TVs", systemImage: "magnifyingglass") }
                    .disabled(store.scanning)
                if store.scanning { ProgressView().controlSize(.small) }
                Spacer()
                TextField("IP address, e.g. 192.168.1.20", text: $ip).frame(width: 230)
                    .onSubmit { ip.trimmingCharacters(in: .whitespaces).isEmpty ? dismiss() : addIP() }
                Button("Add", action: addIP).disabled(ip.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text(store.status).font(.callout).foregroundColor(.secondary)
            DisclosureGroup("Pair with a code (Wireless debugging)") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("For TVs that only offer Wireless debugging: on the TV open Developer options › Wireless debugging › Pair device with pairing code, then type what it shows.")
                        .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        TextField("IP address & port, e.g. 192.168.1.20:37099", text: $pairAddress)
                        TextField("Code", text: $pairCode).frame(width: 90)
                            .onSubmit(pair)
                        Button("Pair", action: pair).disabled(pairAddress.isEmpty || pairCode.isEmpty)
                    }
                }
                .padding(.top, 6)
            }
            DisclosureGroup("How to set up a TV (once)") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("1. On the TV, open Settings › Device Preferences › About (or System › About).")
                    Text("2. Select Build (or Android TV OS build) 7 times until it says you're a developer.")
                    Text("3. Go back to Developer options and turn on USB debugging (and Network debugging if listed).")
                    Text("4. Click Find TVs here and choose Allow on the TV. Tick Always allow from this computer.")
                    Text("No luck? Use Pair with a code above.")
                }
                .font(.callout).foregroundColor(.secondary).padding(.top, 4)
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(width: 620)
    }

    func addIP() {
        let s = ip
        Task { if await store.add(s) { ip = "" } }
    }

    func pair() {
        let a = pairAddress, c = pairCode
        Task { if await store.pair(a, code: c) { pairAddress = ""; pairCode = "" } }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var store: Store?
    func applicationDidFinishLaunching(_ n: Notification) {
        signal(SIGPIPE, SIG_IGN)  // a dropped TV shell must not kill the app
        updater.start()
        // test hook for the self-install: TVSNAP_TEST_UPDATE=<dmg>:<version>
        if let t = ProcessInfo.processInfo.environment["TVSNAP_TEST_UPDATE"], let i = t.lastIndex(of: ":") {
            unsetenv("TVSNAP_TEST_UPDATE")   // or the relaunched copy (open inherits it) installs again, forever
            if let problem = updater.install(URL(fileURLWithPath: String(t[..<i])), String(t[t.index(after: i)...])) { NSLog("update test: \(problem)") }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ n: Notification) { store?.stopAll() }
}

@main
struct TVSnapApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = Store()
    @StateObject private var browse = Browse()
    var body: some Scene {
        WindowGroup("TVSnap") {
            ContentView().environmentObject(store).environmentObject(browse)
                .preferredColorScheme(.dark)  // media review backdrop, like Photos and Camera
                .onAppear { delegate.store = store }
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
            // the standard About panel, minus the "(build)" it adds after the version
            CommandGroup(replacing: .appInfo) {
                Button("About TVSnap") { NSApp.orderFrontStandardAboutPanel(options: [.version: ""]) }
                Button("Check for Updates…") { updater.check(nil) }
            }
            // Every command is in the menu bar; the sheet's text fields keep Space and Delete while it is open.
            CommandMenu("Capture") {
                Button("Take Screenshot") { store.captureNow() }
                    .keyboardShortcut(.space, modifiers: [])
                    .disabled(store.tvs.isEmpty || store.showTVs || browse.edit)
                Divider()
                Picker("TV", selection: $store.selectedID) {
                    ForEach(store.tvs) { Text($0.name).tag(Optional($0.id)) }
                }
                Button("Manage TVs…") { store.showTVs = true }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                Button("Choose Save Folder…") { store.chooseFolder() }
                    .disabled(store.showTVs)
            }
            CommandGroup(replacing: .undoRedo) {
                Button(store.undoTrash.isEmpty ? "Undo" : "Undo Move to Trash") { store.undoDelete(browse) }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(store.showTVs || browse.edit || store.undoTrash.isEmpty)
            }
            CommandGroup(after: .pasteboard) {
                Divider()
                Button("Move to Trash") { store.delete(store.targets(browse), browse) }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(store.showTVs || browse.edit || store.targets(browse).isEmpty)
            }
            CommandMenu("Image") {
                Button("Edit") { browse.big = true; browse.edit = true }
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(store.showTVs || browse.edit || browse.sel.current == nil)
                Divider()
                Button("Copy Edits") { if let c = browse.sel.current { store.copyEdits(c) } }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(store.showTVs || browse.edit || !(browse.sel.current.map(Originals.isEdited) ?? false))
                Button(store.targets(browse).count > 1 ? "Paste Edits to \(store.targets(browse).count) Screenshots" : "Paste Edits") { store.pasteEdits(store.targets(browse)) }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                    .disabled(store.showTVs || browse.edit || store.pasting || store.copiedEdit == nil || store.targets(browse).isEmpty)
                Divider()
                Button(browse.info ? "Hide Info" : "Show Info") { browse.info.toggle() }
                    .keyboardShortcut("i", modifiers: .command)
                    .disabled(store.showTVs || browse.edit)
            }
        }
    }
}
