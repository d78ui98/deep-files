// Times how long Finder and Deep Files take to show a folder on screen, measured the same way for
// both from outside the apps: the folder is opened, and the window's list is watched through the
// Accessibility interface until the first files appear and then until every file is listed.
// The README's core benchmark (bench-vs-finder.sh) leaves out drawing; this one includes it.
// Built and run by scripts/bench-ui.sh.
import AppKit
import ApplicationServices

let args = CommandLine.arguments
guard args.count >= 2 else {
    print("usage: bench-ui <work-dir> [rounds]")
    exit(2)
}
let work = URL(fileURLWithPath: args[1], isDirectory: true)
let rounds = args.count > 2 ? Int(args[2]) ?? 5 : 5
let debug = ProcessInfo.processInfo.environment["BENCH_UI_DEBUG"] != nil
// A folder that hasn't fully listed by then counts as a failure, not as a time.
let timeout = 120.0

// Accessibility access belongs to the terminal app this runs in; without it every query fails.
guard AXIsProcessTrusted() else {
    print("""
    This needs Accessibility access for your terminal app.
    Open System Settings → Privacy & Security → Accessibility, turn on your terminal, then run again.
    """)
    exit(1)
}

struct App {
    let name: String
    let bundleID: String
    let url: URL
}

let deepPath = ProcessInfo.processInfo.environment["DEEP_FILES_APP"] ?? "/Applications/Deep Files.app"
let apps = [
    App(name: "Finder", bundleID: "com.apple.finder", url: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")),
    App(name: "Deep Files", bundleID: "com.deepfiles.mac", url: URL(fileURLWithPath: deepPath)),
]
guard FileManager.default.fileExists(atPath: deepPath) else {
    print("Deep Files isn't at \(deepPath). Set DEEP_FILES_APP to the app's path.")
    exit(1)
}
// With "folders opened from other apps open in a new window" off, Deep Files opens the folder as a
// tab of a window you already have, and closing the test window would close yours.
if UserDefaults(suiteName: "com.deepfiles.mac")?.object(forKey: "externalInNewWindow") as? Bool == false {
    print("Turn on Settings › General › Folders opened from other apps open in a new window, then run again.")
    exit(1)
}

// MARK: - Accessibility helpers

func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
}
func text(_ el: AXUIElement, _ name: String) -> String? { attr(el, name) as? String }
func elements(_ el: AXUIElement, _ name: String) -> [AXUIElement] { attr(el, name) as? [AXUIElement] ?? [] }
// Asks for the length only, so a list of 100,000 rows isn't copied on every check.
func count(_ el: AXUIElement, _ name: String) -> Int {
    var n: CFIndex = 0
    return AXUIElementGetAttributeValueCount(el, name as CFString, &n) == .success ? n : -1
}
func press(_ el: AXUIElement) { AXUIElementPerformAction(el, kAXPressAction as CFString) }

func width(_ el: AXUIElement) -> CGFloat {
    guard let v = attr(el, kAXSizeAttribute) else { return 0 }
    var size = CGSize.zero
    AXValueGetValue(v as! AXValue, .cgSize, &size)
    return size.width
}

/// The window's file list: the widest table or outline, at least 40% of the window wide. The
/// sidebar is also an outline, but a narrow one. Column headers can't tell them apart: Deep Files
/// draws its own header, so its table has none.
func fileList(in window: AXUIElement) -> AXUIElement? {
    var queue = [window]
    var seen = 0
    var best: (el: AXUIElement, width: CGFloat)?
    while !queue.isEmpty, seen < 3000 {
        let el = queue.removeFirst()
        seen += 1
        let role = text(el, kAXRoleAttribute)
        if role == kAXTableRole || role == kAXOutlineRole {
            let w = width(el)
            if w > (best?.width ?? 0) { best = (el, w) }
            continue  // its rows are files, not more containers
        }
        queue += elements(el, kAXChildrenAttribute)
    }
    guard let b = best, b.width >= width(window) * 0.4 else { return nil }
    return b.el
}

func dump(_ el: AXUIElement, _ depth: Int = 0) {
    guard depth < 12 else { return }
    let role = text(el, kAXRoleAttribute) ?? "?"
    let extra = role == kAXTableRole || role == kAXOutlineRole
        ? " rows=\(count(el, kAXRowsAttribute)) width=\(Int(width(el)))" : ""
    print(String(repeating: "  ", count: depth) + role + (text(el, kAXTitleAttribute).map { " “\($0)”" } ?? "") + extra)
    if role == kAXTableRole || role == kAXOutlineRole { return }
    for c in elements(el, kAXChildrenAttribute) { dump(c, depth + 1) }
}

/// Presses a menu item by its English titles, e.g. View › as List.
func pressMenu(_ app: AXUIElement, _ menu: String, _ item: String) -> Bool {
    guard let bar = attr(app, kAXMenuBarAttribute) else { return false }
    for top in elements(bar as! AXUIElement, kAXChildrenAttribute) where text(top, kAXTitleAttribute) == menu {
        for m in elements(top, kAXChildrenAttribute) {
            for i in elements(m, kAXChildrenAttribute) where text(i, kAXTitleAttribute) == item {
                press(i)
                return true
            }
        }
    }
    return false
}

func wait(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

func pid(of app: App) -> pid_t? {
    NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).first?.processIdentifier
}

// MARK: - The test folders

/// Folders of empty files: 300 stands for an everyday folder, and 10,000 is the same folder as in
/// bench-vs-finder.sh.
func makeFolder(_ n: Int) -> URL {
    let dir = work.appendingPathComponent("files-\(n)", isDirectory: true)
    let fm = FileManager.default
    if !fm.fileExists(atPath: dir.path) {
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 1...n { fm.createFile(atPath: dir.appendingPathComponent("file-\(i).txt").path, contents: nil) }
    }
    return dir
}

/// What a full list shows: the folder's items without hidden ones (Finder adds a hidden .DS_Store).
func visibleItems(_ dir: URL) -> Int {
    (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles).count) ?? 0
}

// MARK: - One measurement

struct Result { let first: Double; let all: Double }

/// Opens the folder in the app and returns when the first files and all of them were listed,
/// in milliseconds from the open request. The window it opened is closed again.
func measure(_ app: App, _ dir: URL, expected: Int, warmUp: Bool) -> Result? {
    guard let pid = pid(of: app) else { print("  \(app.name) isn't running"); return nil }
    let ax = AXUIElementCreateApplication(pid)
    // A busy app may answer late: that wait is part of what's measured, but not forever.
    AXUIElementSetMessagingTimeout(ax, 5)
    let before = elements(ax, kAXWindowsAttribute)

    let config = NSWorkspace.OpenConfiguration()
    config.activates = true
    let start = DispatchTime.now().uptimeNanoseconds
    func ms() -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 }
    NSWorkspace.shared.open([dir], withApplicationAt: app.url, configuration: config)

    var window: AXUIElement?
    var list: AXUIElement?
    var first: Double?
    var switchedView = false
    defer { if let w = window { close(w, ax) } }

    while ms() < timeout * 1000 {
        if window == nil {
            window = elements(ax, kAXWindowsAttribute).first { w in !before.contains { CFEqual($0, w) } }
        }
        if let w = window, list == nil {
            list = fileList(in: w)
            // The list is watched in list view. Finder remembers the view per folder, so the
            // warm-up round sets it once for each test folder.
            if list == nil, ms() > 1500, warmUp, !switchedView {
                switchedView = true
                if app.bundleID == "com.apple.finder" { _ = pressMenu(ax, "View", "as List") }
            }
            if list == nil, ms() > 10_000 {
                print("  \(app.name): no file list found in the window. Switch it to list (Details) view.")
                if debug { dump(w) }
                return nil
            }
        }
        if let l = list {
            let n = count(l, kAXRowsAttribute)
            if n > 0, first == nil { first = ms() }
            if n >= expected, let f = first { return Result(first: f, all: ms()) }
        }
        wait(0.002)
    }
    print("  \(app.name): \(dir.lastPathComponent) wasn't fully listed after \(Int(timeout)) s")
    if debug, let w = window { dump(w) }
    return nil
}

/// Closes only the window the test opened, then waits until it's gone.
func close(_ window: AXUIElement, _ ax: AXUIElement) {
    if let b = attr(window, kAXCloseButtonAttribute) { press(b as! AXUIElement) }
    for _ in 0..<200 {
        if !elements(ax, kAXWindowsAttribute).contains(where: { CFEqual($0, window) }) { break }
        wait(0.01)
    }
    // Lets both apps settle before the next open.
    wait(1)
}

// MARK: - The run

/// Deep Files is started before timing, because Finder is always already running:
/// starting an app isn't what's compared.
func ensureRunning(_ app: App) {
    if pid(of: app) != nil { return }
    print("Starting \(app.name)…")
    NSWorkspace.shared.openApplication(at: app.url, configuration: NSWorkspace.OpenConfiguration())
    for _ in 0..<300 where pid(of: app) == nil { wait(0.1) }
    wait(3)
}
apps.forEach(ensureRunning)

func sysctlString(_ name: String) -> String {
    var size = 0
    sysctlbyname(name, nil, &size, nil, 0)
    var buf = [CChar](repeating: 0, count: size)
    sysctlbyname(name, &buf, &size, nil, 0)
    return String(cString: buf)
}
let deepVersion = Bundle(url: apps[1].url)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
print("\(sysctlString("machdep.cpu.brand_string")), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
print("Deep Files \(deepVersion) at \(deepPath). \(rounds) rounds after a warm-up; times in ms from asking the app to open the folder.")
print()

func median(_ xs: [Double]) -> Double {
    let s = xs.sorted()
    return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
}
func fmt(_ x: Double) -> String { x >= 1000 ? String(format: "%.2f s", x / 1000) : String(format: "%.0f ms", x) }

var rows: [String] = []
for n in [300, 10_000] {
    let dir = makeFolder(n)
    let expected = visibleItems(dir)
    print("\(dir.lastPathComponent) (\(expected) items)")
    var results: [String: [Result]] = [:]
    // The warm-up round isn't counted: it fills the disk cache for both apps and sets Finder's view.
    // After it, the apps take turns, so neither always goes first on a fresh cache.
    for round in 0...rounds {
        for app in apps {
            guard let r = measure(app, dir, expected: expected, warmUp: round == 0) else { continue }
            if round > 0 { results[app.name, default: []].append(r) }
            print("  \(round == 0 ? "warm-up" : "round \(round)") \(app.name): first files \(fmt(r.first)), all \(fmt(r.all))")
        }
    }
    func cell(_ name: String, _ key: KeyPath<Result, Double>) -> String {
        guard let rs = results[name], !rs.isEmpty else { return "failed" }
        let xs = rs.map { $0[keyPath: key] }
        return "\(fmt(median(xs))) (best \(fmt(xs.min()!)))"
    }
    rows.append("| \(n) files | first files | \(cell("Finder", \.first)) | \(cell("Deep Files", \.first)) |")
    rows.append("| | all listed | \(cell("Finder", \.all)) | \(cell("Deep Files", \.all)) |")
    print()
}

print("Median of \(rounds) rounds (best in brackets):")
print()
print("| Folder | Shown | Finder | Deep Files |")
print("|---|---|--:|--:|")
rows.forEach { print($0) }
