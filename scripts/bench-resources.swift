// What an app costs the Mac while it runs: how fast it starts and quits, how much CPU and memory it
// uses, and how quiet it is when left alone. Each app is started with the same folder, watched from
// outside for a while, then quit, and the whole process tree is measured: the app and everything it
// started, such as the shell of its terminal.
// Deep Files is a file manager with a terminal in it, so it is set against the two apps it stands
// in for: Finder plus Ghostty, and Finder plus Terminal. Built and run by scripts/bench-resources.sh.
import AppKit
import Darwin

let args = CommandLine.arguments
guard args.count >= 2 else {
    print("usage: bench-resources <folder> [rounds]")
    exit(2)
}
let folder = URL(fileURLWithPath: args[1], isDirectory: true)
let rounds = args.count > 2 ? Int(args[2]) ?? 5 : 5
let env = ProcessInfo.processInfo.environment
// How long each app is watched. Idle CPU is taken over the last third, when the app has long
// finished starting.
let duration = Double(env["DURATION"] ?? "") ?? 90
let idleFrom = duration * 2 / 3
let sampleEvery = 0.25

// MARK: - Process tree sampling

var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)
/// rusage CPU times come in Mach time units, which aren't nanoseconds on Apple silicon.
func seconds(_ machTime: UInt64) -> Double { Double(machTime) * Double(timebase.numer) / Double(timebase.denom) / 1e9 }

/// Every process's parent, from the kernel's process table. sysctl sees processes of every user,
/// such as the root-owned `login` a terminal puts between itself and the shell.
func parents() -> [pid_t: pid_t] {
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
    var size = 0
    guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else { return [:] }
    // Room for processes started between the two calls.
    size += size / 4
    let count = size / MemoryLayout<kinfo_proc>.stride
    var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
    guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [:] }
    var map: [pid_t: pid_t] = [:]
    for p in procs.prefix(size / MemoryLayout<kinfo_proc>.stride) { map[p.kp_proc.p_pid] = p.kp_eproc.e_ppid }
    return map
}

/// The root and all its descendants that are alive now.
func tree(_ roots: [pid_t]) -> [pid_t] {
    let parent = parents()
    var children: [pid_t: [pid_t]] = [:]
    for (child, p) in parent { children[p, default: []].append(child) }
    var out: [pid_t] = []
    var queue = roots.filter { parent[$0] != nil }
    while let p = queue.popLast() {
        out.append(p)
        queue += children[p] ?? []
    }
    return out
}

struct Usage { var footprint: UInt64; var rss: UInt64; var cpu: Double; var idleWakeups: UInt64 }

/// One process's memory and CPU so far. Fails for processes of another user (root's `login`, a
/// megabyte or two), which are left out the same way for every app.
func usage(_ pid: pid_t) -> Usage? {
    var info = rusage_info_v4()
    let ok = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    guard ok == 0 else { return nil }
    return Usage(footprint: info.ri_phys_footprint, rss: info.ri_resident_size,
                 cpu: seconds(info.ri_user_time + info.ri_system_time), idleWakeups: info.ri_pkg_idle_wkups)
}

/// Follows a process tree over time. CPU time and wake-ups are kept per process, so a process that
/// has exited still counts with what it had used when last seen.
final class TreeWatch {
    let roots: [pid_t]
    private var cpu: [pid_t: Double] = [:]
    private var wakeups: [pid_t: UInt64] = [:]
    private(set) var peakFootprint: UInt64 = 0
    private(set) var peakRSS: UInt64 = 0
    private(set) var footprint: UInt64 = 0
    private(set) var processes = 0

    init(_ roots: [pid_t]) { self.roots = roots }

    var cpuTotal: Double { cpu.values.reduce(0, +) }
    var wakeupTotal: UInt64 { wakeups.values.reduce(0, +) }

    func sample() {
        var fp: UInt64 = 0, rss: UInt64 = 0
        let pids = tree(roots)
        processes = pids.count
        for pid in pids {
            guard let u = usage(pid) else { continue }
            fp += u.footprint
            rss += u.rss
            cpu[pid] = u.cpu
            wakeups[pid] = u.idleWakeups
        }
        footprint = fp
        peakFootprint = max(peakFootprint, fp)
        peakRSS = max(peakRSS, rss)
    }
}

// MARK: - Windows

/// Whether the process has a normal window on screen. CGWindowList gives owner and size without
/// Screen Recording access; only the titles need it. Layer 0 leaves out Finder's desktop.
func hasWindow(_ pid: pid_t) -> Bool {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
    return list.contains { w in
        guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
              let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
        return (b["Width"] ?? 0) >= 200 && (b["Height"] ?? 0) >= 150
    }
}

func wait(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

// MARK: - The apps

struct App {
    let name: String
    let bundleID: String
    let url: URL
    /// Launch arguments, for apps that take the folder that way.
    var arguments: [String] = []
    /// Starts a copy of its own instead of using one already running, so the copy the benchmark
    /// quits is never one the user is working in (this script may well run inside Ghostty).
    var ownInstance = false
}

let deepPath = env["DEEP_FILES_APP"] ?? "/Applications/Deep Files.app"
let ghosttyPath = env["GHOSTTY_APP"] ?? "/Applications/Ghostty.app"
let deep = App(name: "Deep Files", bundleID: "com.deepfiles.mac", url: URL(fileURLWithPath: deepPath))
let finder = App(name: "Finder", bundleID: "com.apple.finder", url: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
let terminal = App(name: "Terminal", bundleID: "com.apple.Terminal",
                   url: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"), ownInstance: true)
let ghostty = App(name: "Ghostty", bundleID: "com.mitchellh.ghostty", url: URL(fileURLWithPath: ghosttyPath),
                  arguments: ["--working-directory=\(folder.path)"], ownInstance: true)

guard FileManager.default.fileExists(atPath: deepPath) else {
    print("Deep Files isn't at \(deepPath). Set DEEP_FILES_APP to the app's path.")
    exit(1)
}
var apps = [deep, finder, terminal]
if FileManager.default.fileExists(atPath: ghosttyPath) { apps.insert(ghostty, at: 2) } else {
    print("Ghostty isn't at \(ghosttyPath), so it is left out. Set GHOSTTY_APP to include it.")
}

func running(_ app: App) -> [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID) }

// Deep Files can't start a second copy of itself next to yours, and quitting yours would lose
// your tabs and the shells in them.
if !running(deep).isEmpty {
    print("Quit Deep Files first: the benchmark starts and quits it many times.")
    exit(1)
}

// Finder's "Calculate all sizes" makes it walk every folder in the window to the bottom, work
// Deep Files only does with its own folder-sizes setting on (off by default). With it on, Finder's
// start is timed doing a different job.
let finderViews = UserDefaults(suiteName: "com.apple.finder")?.dictionary(forKey: "StandardViewSettings")
if ["ListViewSettings", "ExtendedListViewSettingsV2"].contains(where: {
    (finderViews?[$0] as? [String: Any])?["calculateAllSizes"] as? Bool == true
}), env["FINDER_SIZES_OK"] == nil {
    print("""
    Finder calculates every folder's size in list view on this Mac, which Deep Files doesn't do by
    default, so the two wouldn't be doing the same work. In Finder: View › Show View Options, turn
    off Calculate all sizes and click Use as Defaults, then run again. FINDER_SIZES_OK=1 runs anyway.
    """)
    exit(1)
}

/// Starts the app showing the folder and returns its process once macOS has launched it.
func launch(_ app: App) -> NSRunningApplication? {
    let config = NSWorkspace.OpenConfiguration()
    config.activates = true
    config.createsNewApplicationInstance = app.ownInstance
    config.arguments = app.arguments
    var launched: NSRunningApplication?
    var done = false
    let finished: (NSRunningApplication?, Error?) -> Void = { a, e in
        launched = a
        if let e { print("  \(app.name) didn't start: \(e.localizedDescription)") }
        done = true
    }
    if app.arguments.isEmpty {
        NSWorkspace.shared.open([folder], withApplicationAt: app.url, configuration: config, completionHandler: finished)
    } else {
        NSWorkspace.shared.openApplication(at: app.url, configuration: config, completionHandler: finished)
    }
    let start = Date()
    while !done, Date().timeIntervalSince(start) < 30 { wait(0.002) }
    return launched
}

/// Quits one running app and waits until its whole tree is gone. Returns the seconds that took,
/// or nil if it was still there after 30 s.
@discardableResult
func quit(_ app: NSRunningApplication) -> Double? {
    let pids = tree([app.processIdentifier])
    let start = Date()
    app.terminate()
    while Date().timeIntervalSince(start) < 30 {
        let alive = parents()
        if !pids.contains(where: { alive[$0] != nil }) { return Date().timeIntervalSince(start) }
        wait(0.01)
    }
    return nil
}

/// Finder brings back the windows it had open when it quit, whatever the system setting says.
/// Closing the test folder's window first keeps every Finder run starting the same way.
func closeFinderWindow() {
    // Finder can't filter its windows by folder in one go, so each one's folder is compared.
    let script = """
    tell application "Finder"
        repeat with i from (count Finder windows) to 1 by -1
            try
                if POSIX path of ((target of Finder window i) as alias) is "\(folder.path)/" then close Finder window i
            end try
        end repeat
    end tell
    """
    var error: NSDictionary?
    NSAppleScript(source: script)?.executeAndReturnError(&error)
    if let error { print("  couldn't close Finder's window: \(error[NSAppleScript.errorMessage] ?? error)") }
    wait(0.5)
}

// MARK: - One run

struct Run {
    var window: Double?
    var ready: Double?
    var cpuToReady: Double?
    var peakFootprint: UInt64 = 0
    var peakRSS: UInt64 = 0
    var footprintAtEnd: UInt64 = 0
    var idleCPU: Double = 0       // share of one core
    var idleWakeups: Double = 0   // per second
    var processes = 0
    var quit: Double?
}

/// Starts the app with the folder, watches it for `duration` seconds and quits it.
func measure(_ app: App) -> Run? {
    // Finder is always running: it is quit first, so its start is timed like the others'.
    if app.bundleID == finder.bundleID {
        for f in running(finder) where quit(f) == nil {
            print("  Finder didn't quit, so it can't be timed from its start")
            return nil
        }
    }
    wait(2)
    var run = Run()
    let start = Date()
    func t() -> Double { Date().timeIntervalSince(start) }
    guard let instance = launch(app) else { return nil }
    let pid = instance.processIdentifier
    let watch = TreeWatch([pid])

    // "Ready" is the start of the first 2 s, once a window is up, in which each 0.5 s slice used
    // under 10% of a core: under 0.05 s of CPU.
    var samples: [(at: Double, cpu: Double)] = []
    var idleStart: (at: Double, cpu: Double, wakeups: UInt64)?
    var nextSample = 0.0
    while t() < duration {
        if run.window == nil, hasWindow(pid) { run.window = t() }
        if t() >= nextSample {
            nextSample += sampleEvery
            watch.sample()
            let now = t(), cpu = watch.cpuTotal
            if run.ready == nil, run.window != nil {
                samples.append((now, cpu))
                // Every other sample of the last 2 s: the 0.5 s slices.
                let recent = samples.filter { now - $0.at <= 2.1 }
                let slices = Array(stride(from: recent.count - 1, through: 0, by: -2).map { recent[$0] }.reversed())
                if slices.count >= 5, now - slices[0].at >= 1.9,
                   zip(slices, slices.dropFirst()).allSatisfy({ $1.cpu - $0.cpu < 0.05 }) {
                    run.ready = slices[0].at
                    run.cpuToReady = slices[0].cpu
                }
            }
            if idleStart == nil, now >= idleFrom { idleStart = (now, cpu, watch.wakeupTotal) }
        }
        wait(0.005)
    }
    watch.sample()
    run.peakFootprint = watch.peakFootprint
    run.peakRSS = watch.peakRSS
    run.footprintAtEnd = watch.footprint
    run.processes = watch.processes
    if let i = idleStart {
        let span = t() - i.at
        run.idleCPU = (watch.cpuTotal - i.cpu) / span
        run.idleWakeups = Double(watch.wakeupTotal - i.wakeups) / span
    }
    if app.bundleID == finder.bundleID { closeFinderWindow() }
    run.quit = quit(instance)
    return run
}

// MARK: - The report

func sysctlString(_ name: String) -> String {
    var size = 0
    sysctlbyname(name, nil, &size, nil, 0)
    var buf = [CChar](repeating: 0, count: size)
    sysctlbyname(name, &buf, &size, nil, 0)
    return String(cString: buf)
}
func version(_ app: App) -> String {
    Bundle(url: app.url)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
}
func appSize(_ app: App) -> UInt64 {
    var total: UInt64 = 0
    let e = FileManager.default.enumerator(at: app.url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
    while let f = e?.nextObject() as? URL {
        total += UInt64((try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
    }
    return total
}
func loadAverage() -> Double {
    var l = [Double](repeating: 0, count: 3)
    getloadavg(&l, 3)
    return l[0]
}

var memSize: UInt64 = 0
var len = MemoryLayout<UInt64>.size
sysctlbyname("hw.memsize", &memSize, &len, nil, 0)
print("\(sysctlString("machdep.cpu.brand_string")), \(memSize >> 30) GB, macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
print(apps.map { "\($0.name) \(version($0))" }.joined(separator: ", "))
print("Folder: \(folder.path). Median of \(rounds) runs after a warm-up, \(Int(duration)) s each, apps taking turns.")
print("Every app is started and quit for each run. Finder is quit too, and comes back at the end; Terminal and Ghostty run as copies of their own.")
print()

var results: [String: [Run]] = [:]
for round in 0...rounds {
    for app in apps {
        let load = loadAverage()
        guard let r = measure(app) else { continue }
        if round > 0 { results[app.name, default: []].append(r) }
        func s(_ x: Double?) -> String { x.map { String(format: "%.2f s", $0) } ?? "–" }
        print("  \(round == 0 ? "warm-up" : "run \(round)") \(app.name): window \(s(r.window)), ready \(s(r.ready)), "
            + "CPU to ready \(s(r.cpuToReady)), peak \(r.peakFootprint >> 20) MiB (RSS \(r.peakRSS >> 20)), "
            + "end \(r.footprintAtEnd >> 20) MiB, idle \(String(format: "%.1f", r.idleCPU * 100))% "
            + "\(String(format: "%.1f", r.idleWakeups)) wake-ups/s, \(r.processes) processes, quit \(s(r.quit)), load \(String(format: "%.1f", load))")
    }
}
// Finder is part of macOS: never leave it quit.
if running(finder).isEmpty { NSWorkspace.shared.openApplication(at: finder.url, configuration: NSWorkspace.OpenConfiguration()) }

func median(_ xs: [Double]) -> Double? {
    guard !xs.isEmpty else { return nil }
    let s = xs.sorted()
    return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
}
/// The median of one measure for an app, or for the sum of two apps run on their own.
func value(_ names: [String], _ f: (Run) -> Double?) -> Double? {
    var sum = 0.0
    for n in names {
        guard let m = median((results[n] ?? []).compactMap(f)) else { return nil }
        sum += m
    }
    return sum
}

let columns: [(title: String, names: [String])] = [("Deep Files", ["Deep Files"])]
    + (apps.contains { $0.name == "Ghostty" } ? [("Finder + Ghostty", ["Finder", "Ghostty"])] : [])
    + [("Finder + Terminal", ["Finder", "Terminal"])]
let mib = { (b: UInt64) in Double(b) / 1_048_576 }

/// Times of two apps don't add up: they start side by side. Those rows show the slower one.
func row(_ label: String, sum: Bool = true, _ f: @escaping (Run) -> Double?, _ fmt: (Double) -> String) {
    var cells: [String] = []
    for c in columns {
        if sum {
            cells.append(value(c.names, f).map(fmt) ?? "–")
        } else {
            let each = c.names.compactMap { value([$0], f) }
            cells.append(each.count == c.names.count ? fmt(each.max()!) : "–")
        }
    }
    print("| \(label) | " + cells.joined(separator: " | ") + " |")
}

print()
print("| | " + columns.map(\.title).joined(separator: " | ") + " |")
print("|---|" + columns.map { _ in "--:" }.joined(separator: "|") + "|")
row("Window with the folder", sum: false, { $0.window }) { String(format: "%.2f s", $0) }
row("Ready (CPU settled)", sum: false, { $0.ready }) { String(format: "%.1f s", $0) }
row("CPU time until ready", { $0.cpuToReady }) { String(format: "%.2f s", $0) }
row("Peak memory (footprint, all processes)", { mib($0.peakFootprint) }) { String(format: "%.0f MiB", $0) }
row("Peak memory (RSS, all processes)", { mib($0.peakRSS) }) { String(format: "%.0f MiB", $0) }
row("Memory at \(Int(duration)) s (footprint, all processes)", { mib($0.footprintAtEnd) }) { String(format: "%.0f MiB", $0) }
row("Idle CPU, \(Int(idleFrom)) to \(Int(duration)) s after launch", { $0.idleCPU * 100 }) { String(format: "%.1f %% of a core", $0) }
row("Idle wake-ups, \(Int(idleFrom)) to \(Int(duration)) s", { $0.idleWakeups }) { String(format: "%.1f /s", $0) }
row("Processes", { Double($0.processes) }) { String(format: "%.0f", $0) }
row("Quit", sum: false, { $0.quit }) { String(format: "%.2f s", $0) }
var sizes: [String] = []
for c in columns {
    let total = c.names.compactMap { n in apps.first { $0.name == n } }.map(appSize).reduce(0, +)
    sizes.append(String(format: "%.0f MB", Double(total) / 1e6))
}
print("| App size on disk | " + sizes.joined(separator: " | ") + " |")
print()
print("Each app ran on its own. For two apps, memory, CPU time, wake-ups and processes are their sums; window, ready and quit are the slower of the two, since they would start side by side.")
