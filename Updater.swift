// Check for Updates (same as Telly FM's and YabaiBar's): asks GitHub for the newest release of hertn/tvsnap. When it's newer, TVSnap
// shows the release notes, downloads the disk image, copies the app out, checks it is really TVSnap, swaps itself and restarts.
// Checks by itself at launch and once a day, in case the app stays open for days.
import AppKit
import SwiftUI

final class Updater: NSObject {
    static let repo = "hertn/tvsnap"
    static let api = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
    let mine = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    var allowed: () -> Bool = { true }   // no settings screen in TVSnap: always on
    var beforeQuit: () -> Void = {}

    static func newer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    func start() {
        Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { [weak self] _ in self?.run(quiet: true) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { self.run(quiet: true) }
    }

    @objc func check(_ sender: Any?) { run(quiet: false) }

    /// quiet = automatic: says nothing unless there's a newer version the person hasn't skipped or put off
    func run(quiet: Bool) {
        if quiet && !allowed() { return }
        URLSession.shared.dataTask(with: Updater.api) { d, _, _ in
            let j = d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let tag = (j?["tag_name"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "v"))
            let assets = (j?["assets"] as? [[String: Any]]) ?? []
            let asset = assets.first { a in
                guard let u = (a["browser_download_url"] as? String).flatMap(URL.init(string:)) else { return false }
                return u.scheme == "https" && u.host == "github.com" && u.path.hasPrefix("/\(Updater.repo)/") && u.pathExtension == "dmg"
            }
            let dmg = (asset?["browser_download_url"] as? String).flatMap(URL.init(string:))
            let notes = (j?["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                let d = UserDefaults.standard
                if let dmg = dmg, !tag.isEmpty, Updater.newer(tag, than: self.mine) {
                    let skipped = d.string(forKey: "updateSkipped") == tag
                    let later = (d.object(forKey: "updateLater") as? Date).map { $0 > Date() } ?? false
                    if !quiet || (!skipped && !later) { self.show(Update(version: tag, dmg: dmg, notes: notes)) }
                } else if !quiet {
                    j?["tag_name"] == nil ? self.say("Couldn't check for updates", "Check your internet connection and try again.")
                                          : self.say("You're up to date!", "TVSnap \(self.mine) is the newest version.")
                }
            }
        }.resume()
    }

    func say(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert(); a.messageText = title; a.informativeText = text; a.runModal()
    }

    // MARK: the update window (the usual Mac layout: offer with release notes, then a progress window)

    private var window: NSWindow?
    private var task: URLSessionDownloadTask?
    private var progressWatch: NSKeyValueObservation?
    let state = UpdateState()

    func show(_ u: Update) {
        // already downloading or installing: bring that window forward instead of starting over
        if window?.isVisible == true, [UpdateState.Phase.downloading, .preparing, .ready, .installing].contains(state.phase) {
            NSApp.activate(ignoringOtherApps: true); window?.makeKeyAndOrderFront(nil); return
        }
        state.update = u; state.phase = .offer
        let w = window ?? NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Software Update"
        w.isReleasedWhenClosed = false
        w.contentViewController = NSHostingController(rootView: UpdateView(state: state, updater: self))
        window = w
        w.center()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func skip() { UserDefaults.standard.set(state.update?.version, forKey: "updateSkipped"); close() }
    func later() { UserDefaults.standard.set(Date().addingTimeInterval(24 * 3600), forKey: "updateLater"); close() }
    func close() { task?.cancel(); task = nil; window?.close() }

    func download() {
        guard let u = state.update else { return }
        state.phase = .downloading
        state.done = 0; state.total = 0
        let t = URLSession.shared.downloadTask(with: u.dmg) { tmp, resp, _ in
            // the temp file is deleted when this returns: keep it
            var kept: URL?
            if let tmp = tmp, (resp as? HTTPURLResponse)?.statusCode == 200 {
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent("TVSnap-\(u.version)-\(UUID().uuidString).dmg")
                if (try? FileManager.default.moveItem(at: tmp, to: dest)) != nil { kept = dest }
            }
            DispatchQueue.main.async {
                guard self.state.phase == .downloading else { return }   // cancelled
                guard let dmg = kept else { self.state.phase = .failed("The download didn't finish. Check your internet connection and try again."); return }
                self.state.phase = .preparing
                DispatchQueue.global().async {
                    let r = self.prepare(dmg, u.version)
                    DispatchQueue.main.async {
                        switch r {
                        case .success(let staged): self.state.staged = staged; self.state.phase = .ready
                        case .failure(let e): self.state.phase = .failed(e.message)
                        }
                    }
                }
            }
        }
        progressWatch = t.progress.observe(\.fractionCompleted) { [weak self] p, _ in
            DispatchQueue.main.async { self?.state.done = p.completedUnitCount; self?.state.total = p.totalUnitCount }
        }
        task = t
        t.resume()
    }

    /// test hook (TVSNAP_TEST_UPDATE): prepare and swap without the window
    func install(_ dmg: URL, _ tag: String) -> String? {
        switch prepare(dmg, tag) {
        case .success(let staged): return swap(staged)
        case .failure(let e): return e.message
        }
    }

    func installAndRelaunch() {
        guard let staged = state.staged else { return }
        state.phase = .installing
        if let problem = swap(staged) { state.phase = .failed(problem) }
    }

    struct Problem: Error { let message: String }

    /// Unpacks and checks the download: it must be TVSnap, the version GitHub named, signed and intact.
    func prepare(_ dmg: URL, _ tag: String) -> Result<(app: URL, work: URL), Problem> {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("TVSnap-update-\(UUID().uuidString)")
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        // mount quietly (no Finder window), copy the app out, eject
        let mnt = work.appendingPathComponent("mnt")
        guard sh("/usr/bin/hdiutil attach -nobrowse -readonly -noautoopen -mountpoint \(q(mnt.path)) \(q(dmg.path))").status == 0 else {
            return .failure(Problem(message: "The download was damaged."))
        }
        let copied = sh("/usr/bin/ditto \(q(mnt.appendingPathComponent("TVSnap.app").path)) \(q(work.appendingPathComponent("TVSnap.app").path))").status == 0
        _ = sh("/usr/bin/hdiutil detach -quiet \(q(mnt.path)) || /usr/bin/hdiutil detach -force -quiet \(q(mnt.path))")
        guard copied else { return .failure(Problem(message: "The download was damaged.")) }
        let new = work.appendingPathComponent("TVSnap.app")
        let info = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == "com.hertn.tvsnap",
              info?["CFBundleShortVersionString"] as? String == tag,
              sh("/usr/bin/codesign --verify --deep --strict -R='identifier \"com.hertn.tvsnap\"' \(q(new.path))").status == 0
        else { return .failure(Problem(message: "The download isn't a proper copy of TVSnap \(tag).")) }
        guard fm.isWritableFile(atPath: Bundle.main.bundleURL.deletingLastPathComponent().path) else {
            return .failure(Problem(message: "TVSnap can't replace itself in \(Bundle.main.bundleURL.deletingLastPathComponent().path)."))
        }
        return .success((new, work))
    }

    /// Hands over to a small script that swaps the apps once this one has quit (putting the old one back if the
    /// swap fails) and opens the new one. Returns what went wrong, or nil when the restart is under way.
    func swap(_ staged: (app: URL, work: URL)) -> String? {
        let app = Bundle.main.bundleURL, old = staged.work.appendingPathComponent("old.app")
        let script = """
        while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done
        mv \(q(app.path)) \(q(old.path)) || { open \(q(app.path)); exit 1; }
        if mv \(q(staged.app.path)) \(q(app.path)); then rm -rf \(q(staged.work.path)); else mv \(q(old.path)) \(q(app.path)); fi
        xattr -dr com.apple.quarantine \(q(app.path)) 2>/dev/null
        open \(q(app.path))
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        guard (try? p.run()) != nil else { return "TVSnap couldn't start the installer." }
        DispatchQueue.main.async { self.beforeQuit(); NSApp.terminate(nil) }
        return nil
    }

}

struct Update { let version: String, dmg: URL, notes: String }

final class UpdateState: ObservableObject {
    enum Phase: Equatable { case offer, downloading, preparing, ready, installing, failed(String) }
    @Published var phase = Phase.offer
    @Published var update: Update?
    @Published var done: Int64 = 0
    @Published var total: Int64 = 0
    var staged: (app: URL, work: URL)?
}

struct UpdateView: View {
    @ObservedObject var state: UpdateState
    let updater: Updater

    var body: some View {
        Group {
            if state.phase == .offer { offer } else { progress }
        }
        .padding(20)
    }

    var icon: some View { Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64) }

    var notes: AttributedString {
        let text = state.update?.notes ?? ""
        return (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    var offer: some View {
        HStack(alignment: .top, spacing: 16) {
            icon
            VStack(alignment: .leading, spacing: 10) {
                Text("A new version of TVSnap is available!").font(.headline)
                Text("TVSnap \(state.update?.version ?? "") is now available. You have \(updater.mine). Would you like to install it now?")
                    .fixedSize(horizontal: false, vertical: true)
                Text("Release Notes:").font(.subheadline.weight(.semibold)).padding(.top, 4)
                ScrollView {
                    Text(state.update?.notes.isEmpty == false ? notes : AttributedString("No notes for this version."))
                        .frame(maxWidth: .infinity, alignment: .topLeading).padding(10).textSelection(.enabled)
                }
                .frame(height: 170)
                .background(Color(nsColor: .textBackgroundColor))
                .overlay(Rectangle().strokeBorder(Color.primary.opacity(0.15)))
                HStack {
                    Button("Skip This Version") { updater.skip() }
                    Spacer()
                    Button("Remind Me Later") { updater.later() }
                    Button("Install Update") { updater.download() }.keyboardShortcut(.defaultAction)
                }
                .padding(.top, 6)
            }
        }
        .frame(width: 520)
    }

    var progressText: String {
        let f = ByteCountFormatter()
        switch state.phase {
        case .downloading: return state.total > 0 ? "\(f.string(fromByteCount: state.done)) of \(f.string(fromByteCount: state.total))" : "Starting…"
        case .preparing: return "Checking the update…"
        case .ready: return "Ready to install. TVSnap will restart."
        case .installing: return "Installing…"
        case .failed(let why): return why
        case .offer: return ""
        }
    }

    var progress: some View {
        HStack(alignment: .top, spacing: 16) {
            icon
            VStack(alignment: .leading, spacing: 10) {
                Text(state.phase == .ready ? "Ready to Install" : state.phase == .installing ? "Installing Update…"
                     : { if case .failed = state.phase { return "Update Failed" } else { return "Downloading Update…" } }())
                    .font(.headline)
                if case .failed = state.phase {
                    EmptyView()
                } else if state.phase == .downloading && state.total > 0 {
                    ProgressView(value: Double(state.done), total: Double(max(state.total, 1)))
                } else if state.phase == .ready {
                    ProgressView(value: 1)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                Text(progressText).font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    switch state.phase {
                    case .ready: Button("Install and Relaunch") { updater.installAndRelaunch() }.keyboardShortcut(.defaultAction)
                    case .failed: Button("Close") { updater.close() }.keyboardShortcut(.defaultAction)
                    case .installing: EmptyView()
                    default: Button("Cancel") { updater.close() }.keyboardShortcut(.cancelAction)
                    }
                }
            }
        }
        .frame(width: 380)
    }
}
let updater = Updater()

/// runs a shell command, returns its exit status and output
func sh(_ command: String) -> (status: Int32, out: String) {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", command]
    p.standardOutput = pipe; p.standardError = pipe
    guard (try? p.run()) != nil else { return (-1, "") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

/// single-quote for the shell
func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
