import AppKit
import GhosttyKit

// The terminal under the folder view (the Dolphin-style terminal panel, rusty-deep).
//
// It is a real Ghostty terminal: libghostty draws it with Metal and runs the shell, and it reads the
// user's own Ghostty config (~/.config/ghostty/config). This file is the glue Ghostty's own Mac app
// has in Ghostty.App.swift and SurfaceView_AppKit.swift, cut down to one surface per tab: the app
// runtime (one per process), and a view per terminal that passes it the keys, the mouse and its size.

// MARK: - The runtime (one per process)

final class GhosttyRuntime {
    static let shared = GhosttyRuntime()

    /// nil when libghostty could not start; the panel then says so instead of a terminal.
    private(set) var app: ghostty_app_t?
    private var config: ghostty_config_t?

    private init() {
        // Ghostty's resources travel inside our bundle (build.sh copies them): the shell
        // integration there is what reports the shell's folder back (OSC 7), which the folder view
        // follows. A Ghostty resources dir already set by the user wins.
        if getenv("GHOSTTY_RESOURCES_DIR") == nil,
           let res = Bundle.main.resourceURL?.appendingPathComponent("ghostty"),
           FileManager.default.fileExists(atPath: res.appendingPathComponent("shell-integration").path) {
            setenv("GHOSTTY_RESOURCES_DIR", res.path, 1)
        }
        guard ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS else {
            NSLog("Deep Files: ghostty_init failed")
            return
        }
        guard let cfg = ghostty_config_new() else { return }
        ghostty_config_load_default_files(cfg)
        ghostty_config_load_recursive_files(cfg)
        ghostty_config_finalize(cfg)
        config = cfg

        var rt = ghostty_runtime_config_s(
            userdata: nil,
            supports_selection_clipboard: false,
            wakeup_cb: { _ in
                // any thread: the tick runs on the main one
                DispatchQueue.main.async { GhosttyRuntime.shared.tick() }
            },
            action_cb: { app, target, action in GhosttyRuntime.handle(target: target, action: action) },
            read_clipboard_cb: { userdata, location, state, mimes, count, list in
                GhosttyRuntime.readClipboard(userdata, location: location, state: state, mimes: mimes, count: count, list: list)
            },
            confirm_read_clipboard_cb: { userdata, confirm, state, _ in
                GhosttyRuntime.confirmReadClipboard(userdata, confirm: confirm, state: state)
            },
            write_clipboard_cb: { _, location, content, count, confirm in
                GhosttyRuntime.writeClipboard(location: location, content: content, count: count, confirm: confirm)
            },
            close_surface_cb: { userdata, processAlive in
                guard let view = TerminalView.from(userdata) else { return }
                DispatchQueue.main.async { view.onExit?(processAlive) }
            }
        )
        guard let app = ghostty_app_new(&rt, cfg) else {
            NSLog("Deep Files: ghostty_app_new failed")
            return
        }
        self.app = app
        ghostty_app_set_focus(app, NSApp.isActive)
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            if let a = GhosttyRuntime.shared.app { ghostty_app_set_focus(a, true) }
        }
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            if let a = GhosttyRuntime.shared.app { ghostty_app_set_focus(a, false) }
        }
        center.addObserver(forName: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil, queue: .main) { _ in
            if let a = GhosttyRuntime.shared.app { ghostty_app_keyboard_changed(a) }
        }
    }

    func tick() {
        if let app { ghostty_app_tick(app) }
    }

    /// reload_config (⌘⇧R in the user's config): the config files read again and given to every
    /// terminal. `soft`: the config already loaded, applied again.
    func reloadConfig(soft: Bool) {
        guard let app, let old = config else { return }
        if soft { return ghostty_app_update_config(app, old) }
        guard let cfg = ghostty_config_new() else { return }
        ghostty_config_load_default_files(cfg)
        ghostty_config_load_recursive_files(cfg)
        ghostty_config_finalize(cfg)
        // libghostty copies what it needs: the old config can go once the new one is in
        ghostty_app_update_config(app, cfg)
        config = cfg
        ghostty_config_free(old)
    }

    // MARK: actions

    /// Ghostty asks the app to do something. A file manager's panel has no windows, tabs or splits
    /// of its own to open, so those are declined (false) and Ghostty carries on without them.
    private static func handle(target: ghostty_target_s, action: ghostty_action_s) -> Bool {
        let view: TerminalView? = target.tag == GHOSTTY_TARGET_SURFACE
            ? target.target.surface.flatMap { TerminalView.from(ghostty_surface_userdata($0)) }
            : nil
        switch action.tag {
        case GHOSTTY_ACTION_PWD:
            guard let view else { return false }
            let path = String(cString: action.action.pwd.pwd)
            DispatchQueue.main.async { view.pwdChanged(path) }
            return true
        case GHOSTTY_ACTION_SET_TITLE:
            guard let view else { return false }
            let title = String(cString: action.action.set_title.title)
            DispatchQueue.main.async { view.title = title }
            return true
        case GHOSTTY_ACTION_MOUSE_SHAPE:
            guard let view else { return false }
            let shape = action.action.mouse_shape
            DispatchQueue.main.async { view.setCursorShape(shape) }
            return true
        case GHOSTTY_ACTION_MOUSE_VISIBILITY:
            let visible = action.action.mouse_visibility == GHOSTTY_MOUSE_VISIBLE
            DispatchQueue.main.async { NSCursor.setHiddenUntilMouseMoves(!visible) }
            return true
        case GHOSTTY_ACTION_OPEN_URL:
            let u = action.action.open_url
            let data = Data(bytes: u.url, count: Int(u.len))
            guard let s = String(data: data, encoding: .utf8) else { return false }
            DispatchQueue.main.async {
                // a path the shell printed opens as a file, anything with a scheme as a link
                let url = s.hasPrefix("/") ? URL(fileURLWithPath: s) : URL(string: s)
                if let url { NSWorkspace.shared.open(url) }
            }
            return true
        case GHOSTTY_ACTION_RING_BELL:
            DispatchQueue.main.async { NSSound.beep() }
            return true
        case GHOSTTY_ACTION_RENDER, GHOSTTY_ACTION_CELL_SIZE, GHOSTTY_ACTION_COLOR_CHANGE, GHOSTTY_ACTION_CONFIG_CHANGE:
            // the Metal layer draws itself on macOS; a config change is applied by libghostty itself
            return true
        case GHOSTTY_ACTION_QUIT:
            // Ghostty's ⌘Q (a default key of its config) comes to the app, not to a terminal: the
            // terminal took the key before the menu bar could, so Deep Files quits here
            DispatchQueue.main.async { NSApp.terminate(nil) }
            return true
        case GHOSTTY_ACTION_QUIT_TIMER:
            // quit-after-last-window-closed: Deep Files keeps its own rule for that
            return true
        case GHOSTTY_ACTION_RELOAD_CONFIG:
            let soft = action.action.reload_config.soft
            DispatchQueue.main.async { GhosttyRuntime.shared.reloadConfig(soft: soft) }
            return true
        default:
            // Splits, zoom, tabs, a new window: what Ghostty.app's own windows do, done by the window
            // the terminal is in (TerminalView.onAction). Unhandled, the key goes on to the shell.
            guard let view else { return false }
            if Thread.isMainThread { return view.onAction?(action) ?? false }
            DispatchQueue.main.async { _ = view.onAction?(action) }
            return true
        }
    }

    // MARK: clipboard

    /// Ghostty wants the clipboard (a paste). Only text is offered: it is a shell, not an image viewer.
    private static func readClipboard(
        _ userdata: UnsafeMutableRawPointer?, location: ghostty_clipboard_e, state: UnsafeMutableRawPointer,
        mimes: UnsafePointer<UnsafePointer<CChar>>, count: Int, list: Bool
    ) -> ghostty_clipboard_read_result_e {
        guard location == GHOSTTY_CLIPBOARD_STANDARD,
              let view = TerminalView.from(userdata), let surface = view.surface else {
            return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED
        }
        let wanted = (0..<count).map { String(cString: mimes[$0]) }
        let text = NSPasteboard.general.string(forType: .string)
        var contents: [(String, Data)] = []
        if let text, wanted.contains(where: { $0.hasPrefix("text/plain") }) {
            contents.append(("text/plain", Data(text.utf8)))
        }
        if contents.isEmpty && !list { return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }
        complete(surface, contents: contents, available: text == nil ? [] : ["text/plain"], state: state)
        return GHOSTTY_CLIPBOARD_READ_STARTED
    }

    /// A paste Ghostty finds unsafe (several lines, or a terminal asking to read the clipboard) is
    /// shown first, as Ghostty.app does, and goes in only when the user says so.
    private static func confirmReadClipboard(
        _ userdata: UnsafeMutableRawPointer?, confirm: UnsafePointer<ghostty_clipboard_confirm_s>, state: UnsafeMutableRawPointer
    ) {
        guard let view = TerminalView.from(userdata), let surface = view.surface else { return }
        let c = confirm.pointee
        var reps: [(String, Data)] = []
        if let contents = c.contents {
            for i in 0..<c.contents_len {
                let item = contents[i]
                reps.append((String(cString: item.mime), Data(bytes: item.data, count: item.len)))
            }
        }
        let text = reps.first { $0.0 == "text/plain" }.flatMap { String(data: $0.1, encoding: .utf8) } ?? ""
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = String(localized: "Paste this into the terminal?")
            alert.informativeText = text.count > 2000 ? String(text.prefix(2000)) + "…" : text
            alert.addButton(withTitle: String(localized: "Paste"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            let answer: (NSApplication.ModalResponse) -> Void = { r in
                if r == .alertFirstButtonReturn {
                    complete(surface, contents: reps, available: [], state: state, confirmed: true)
                } else {
                    ghostty_surface_deny_clipboard_request(surface, state)
                }
            }
            if let w = view.window { alert.beginSheetModal(for: w, completionHandler: answer) } else { answer(alert.runModal()) }
        }
    }

    private static func complete(
        _ surface: ghostty_surface_t, contents: [(String, Data)], available: [String],
        state: UnsafeMutableRawPointer, confirmed: Bool = false
    ) {
        // C copies that live for the call
        var keep: [UnsafeMutableRawPointer] = []
        defer { keep.forEach { free($0) } }
        func cstr(_ s: String) -> UnsafePointer<CChar> {
            let p = strdup(s)!
            keep.append(UnsafeMutableRawPointer(p))
            return UnsafePointer(p)
        }
        let cContents: [ghostty_clipboard_content_s] = contents.map { mime, data in
            let buf = malloc(max(data.count, 1))!
            keep.append(buf)
            data.withUnsafeBytes { if let b = $0.baseAddress { buf.copyMemory(from: b, byteCount: data.count) } }
            return ghostty_clipboard_content_s(mime: cstr(mime), data: buf.assumingMemoryBound(to: CChar.self), len: data.count)
        }
        let cAvailable = available.map(cstr)
        cContents.withUnsafeBufferPointer { cb in
            cAvailable.withUnsafeBufferPointer { ab in
                var done = ghostty_clipboard_complete_s(
                    contents: cb.baseAddress, contents_len: cb.count,
                    available: ab.baseAddress, available_len: ab.count,
                    confirmed: confirmed, remember: false)
                ghostty_surface_complete_clipboard_request(surface, &done, state)
            }
        }
    }

    /// Ghostty copies (a selection, or a program writing the clipboard with OSC 52, which asks first).
    private static func writeClipboard(
        location: ghostty_clipboard_e, content: UnsafePointer<ghostty_clipboard_content_s>, count: Int, confirm: Bool
    ) {
        guard location == GHOSTTY_CLIPBOARD_STANDARD, count > 0 else { return }
        var text: String?
        for i in 0..<count where String(cString: content[i].mime).hasPrefix("text/plain") {
            text = String(data: Data(bytes: content[i].data, count: content[i].len), encoding: .utf8)
        }
        guard let text else { return }
        DispatchQueue.main.async {
            func write() {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            guard confirm else { return write() }
            let alert = NSAlert()
            alert.messageText = String(localized: "A program in the terminal wants to copy this to the clipboard")
            alert.informativeText = text.count > 2000 ? String(text.prefix(2000)) + "…" : text
            alert.addButton(withTitle: String(localized: "Allow"))
            alert.addButton(withTitle: String(localized: "Deny"))
            if alert.runModal() == .alertFirstButtonReturn { write() }
        }
    }
}

// MARK: - One terminal

/// A Ghostty surface: the shell of one tab. libghostty puts its Metal layer on this view.
final class TerminalView: NSView, NSTextInputClient {
    private(set) var surface: ghostty_surface_t?
    /// The shell's folder, as its shell integration last reported it (OSC 7).
    private(set) var pwd: String?
    /// A cd typed for the folder view that the shell has not reported back yet.
    private var pendingCd: String?
    /// A cd the folder view asked for while a program ran (vim, a build…): the shell catches up
    /// when its prompt is back.
    private var missedCd = false
    var title = ""
    /// The shell's folder changed (the user ran cd).
    var onPwd: ((String) -> Void)?
    /// The prompt is back after a program, and the folder view moved while it ran: the window
    /// sends the shell where the folder view is now (cd(to:)).
    var onCatchUp: (() -> Void)?
    /// The terminal closes: the shell exited, or the user closed it (⌘W, close_surface); true when a
    /// program still runs in it.
    var onExit: ((Bool) -> Void)?
    /// A Ghostty action for the window: a split, zoom, a tab (GhosttyRuntime.handle). True: done.
    var onAction: ((ghostty_action_s) -> Bool)?
    /// The view took the keyboard (a click in it).
    var onFocus: (() -> Void)?

    /// The shell's own process: while it is the terminal's foreground process, no program is running
    /// and a cd can be typed for the user (see `cd(to:)`).
    private var shellPID: UInt64 = 0
    private var markedText = NSMutableAttributedString()
    /// Set during keyDown: the text interpretKeyEvents produced for this key.
    private var keyTextAccumulator: [String]?
    /// See Ghostty's SurfaceView_AppKit: a ⌘/⌃ key the menu did not take comes back here once.
    private var lastPerformKeyEvent: TimeInterval?
    private var tracking: NSTrackingArea?
    private var cursorShape: NSCursor = .iBeam

    static func from(_ userdata: UnsafeMutableRawPointer?) -> TerminalView? {
        guard let userdata else { return nil }
        return Unmanaged<TerminalView>.fromOpaque(userdata).takeUnretainedValue()
    }

    init(directory: URL?) {
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 240))
        guard let app = GhosttyRuntime.shared.app else { return }
        var cfg = ghostty_surface_config_new()
        cfg.platform_tag = GHOSTTY_PLATFORM_MACOS
        cfg.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(nsview: Unmanaged.passUnretained(self).toOpaque()))
        cfg.userdata = Unmanaged.passUnretained(self).toOpaque()
        cfg.scale_factor = Double(NSScreen.main?.backingScaleFactor ?? 2)
        cfg.context = GHOSTTY_SURFACE_CONTEXT_WINDOW
        let dir = (directory.flatMap { $0.isFileURL ? $0 : nil } ?? FileManager.default.homeDirectoryForCurrentUser).standardizedFileURL.path
        pwd = dir
        // libghostty sets these after its own TERM/TERMINFO, so they win (see fallbackTerm)
        let env = Self.fallbackTerm()
        var keep: [UnsafeMutablePointer<CChar>] = []
        defer { keep.forEach { free($0) } }
        var vars: [ghostty_env_var_s] = env.map { k, v in
            let ck = strdup(k)!, cv = strdup(v)!
            keep += [ck, cv]
            return ghostty_env_var_s(key: ck, value: cv)
        }
        surface = dir.withCString { p in
            cfg.working_directory = p
            return vars.withUnsafeMutableBufferPointer { b in
                cfg.env_vars = b.isEmpty ? nil : b.baseAddress
                cfg.env_var_count = b.count
                return ghostty_surface_new(app, &cfg)
            }
        }
        if surface == nil { NSLog("Deep Files: ghostty_surface_new failed") }
    }

    /// libghostty learns its resources folder once, at launch, and gives every shell
    /// TERM=xterm-ghostty with TERMINFO in that folder's terminfo. If the app was moved or
    /// rebuilt elsewhere while running, that folder is gone; macOS has no xterm-ghostty of its
    /// own, so zsh loses cursor movement: one-line editing with a `<`, and backspace drawn as
    /// spaces once a line wraps. Then the shell gets the system's xterm-256color instead.
    static func fallbackTerm() -> [(String, String)] {
        guard let res = getenv("GHOSTTY_RESOURCES_DIR").map({ String(cString: $0) }) else { return [] }
        let terminfo = URL(fileURLWithPath: res).deletingLastPathComponent().appendingPathComponent("terminfo")
        let fm = FileManager.default
        // ncurses keeps entries under a hex ("78") or a letter ("x") folder
        let found = ["78", "x"].contains { fm.fileExists(atPath: terminfo.appendingPathComponent("\($0)/xterm-ghostty").path) }
        if found { return [] }
        NSLog("Deep Files: no xterm-ghostty in %@, the shell gets xterm-256color", terminfo.path)
        return [("TERM", "xterm-256color"), ("TERMINFO", "/usr/share/terminfo")]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Ends the shell and frees the terminal. The view is not used again.
    func close() {
        guard let s = surface else { return }
        surface = nil
        ghostty_surface_free(s)
    }

    deinit {
        if let s = surface { ghostty_surface_free(s) }
    }

    // MARK: the folder view and the shell

    func pwdChanged(_ path: String) {
        // the shell integration's report may come as a file:// URL
        let p = URL(fileURLWithPath: path.hasPrefix("file://") ? (URL(string: path)?.path ?? path) : path).standardizedFileURL.path
        // Shells report their folder at every prompt. Only a change is news: a folder view that moved
        // on while a program ran (no cd sent) is not pulled back when the prompt reports the old one.
        let changed = p != pwd
        pwd = p
        // The report comes from the shell at its prompt, so whatever has the terminal now is the
        // shell. Learning its PID here, not at the first cd, keeps a program started before the
        // first folder change (vim, a build…) from being taken for the shell and fed cd lines.
        if shellPID == 0, let surface, !ghostty_surface_process_exited(surface) {
            shellPID = ghostty_surface_foreground_pid(surface)
        }
        if pendingCd == p {
            pendingCd = nil   // our own cd arriving: the folder view is there already
            return
        }
        // The folder view moved while a program ran: that move is the newest one, so the shell goes
        // there now, rather than the folder view being pulled back to the shell.
        if missedCd && shellIsIdle {
            missedCd = false
            onCatchUp?()
            return
        }
        if changed { onPwd?(p) }
    }

    /// True when the shell itself has the terminal: no program (vim, a build, ssh…) is running,
    /// so a cd typed for the user cannot end up as that program's input.
    var shellIsIdle: Bool {
        guard let surface else { return false }
        if ghostty_surface_process_exited(surface) { return false }
        // No prompt report yet (or no shell integration): the shell is unknown, so type nothing.
        guard shellPID != 0 else { return false }
        let fg = ghostty_surface_foreground_pid(surface)
        return fg != 0 && fg == shellPID
    }

    /// The folder view went to `url`: the shell follows, as Dolphin's panel does, but only while it
    /// sits at its prompt. The line is cleared first (⌃E ⌃U), and the cd starts with a space so
    /// shells that ignore such lines keep it out of the history.
    @discardableResult
    func cd(to url: URL) -> Bool {
        guard let surface, url.isFileURL else { return false }
        let path = url.standardizedFileURL.path
        if path == (pendingCd ?? pwd) { return true }
        guard shellIsIdle else {
            missedCd = true
            return false
        }
        let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let line = "\u{05}\u{15} cd -- \(quoted)\r"
        // the text: action takes a Zig string literal: every byte escaped, so no path can break out
        let action = "text:" + line.utf8.map { String(format: "\\x%02x", $0) }.joined()
        let ok = action.withCString { ghostty_surface_binding_action(surface, $0, UInt(strlen($0))) }
        if ok {
            pendingCd = path
            missedCd = false
        }
        return ok
    }

    // MARK: size, scale, focus

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok, let surface {
            ghostty_surface_set_focus(surface, true)
            onFocus?()
        }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok, let surface { ghostty_surface_set_focus(surface, false) }
        return ok
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateSurfaceSize()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        viewDidChangeBackingProperties()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let window {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.contentsScale = window.backingScaleFactor
            CATransaction.commit()
        }
        guard let surface, frame.width > 0, frame.height > 0 else { return }
        let fb = convertToBacking(bounds)
        ghostty_surface_set_content_scale(surface, fb.width / bounds.width, fb.height / bounds.height)
        updateSurfaceSize()
    }

    private func updateSurfaceSize() {
        guard let surface, bounds.width > 0, bounds.height > 0 else { return }
        let px = convertToBacking(bounds.size)
        ghostty_surface_set_size(surface, UInt32(px.width), UInt32(px.height))
    }

    /// Hidden (another tab's terminal, or the panel closed): Ghostty stops drawing it.
    override var isHidden: Bool {
        didSet { if let surface { ghostty_surface_set_occlusion(surface, !isHidden) } }
    }

    // MARK: mouse

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeAlways, .cursorUpdate], owner: self)
        addTrackingArea(t)
        tracking = t
        super.updateTrackingAreas()
    }

    override func cursorUpdate(with event: NSEvent) { cursorShape.set() }

    func setCursorShape(_ shape: ghostty_action_mouse_shape_e) {
        switch shape {
        case GHOSTTY_MOUSE_SHAPE_TEXT, GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT: cursorShape = .iBeam
        case GHOSTTY_MOUSE_SHAPE_POINTER: cursorShape = .pointingHand
        case GHOSTTY_MOUSE_SHAPE_CROSSHAIR, GHOSTTY_MOUSE_SHAPE_CELL: cursorShape = .crosshair
        case GHOSTTY_MOUSE_SHAPE_GRAB: cursorShape = .openHand
        case GHOSTTY_MOUSE_SHAPE_GRABBING: cursorShape = .closedHand
        case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED, GHOSTTY_MOUSE_SHAPE_NO_DROP: cursorShape = .operationNotAllowed
        case GHOSTTY_MOUSE_SHAPE_EW_RESIZE, GHOSTTY_MOUSE_SHAPE_COL_RESIZE: cursorShape = .resizeLeftRight
        case GHOSTTY_MOUSE_SHAPE_NS_RESIZE, GHOSTTY_MOUSE_SHAPE_ROW_RESIZE: cursorShape = .resizeUpDown
        default: cursorShape = .arrow
        }
        if let w = window, w.isKeyWindow, let p = w.mouseLocationOutsideOfEventStream as NSPoint?,
           bounds.contains(convert(p, from: nil)) {
            cursorShape.set()
        }
    }

    private func sendPos(_ event: NSEvent) {
        guard let surface else { return }
        let p = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(surface, p.x, bounds.height - p.y, Self.mods(event.modifierFlags))
    }

    override func mouseDown(with event: NSEvent) {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        guard let surface else { return }
        sendPos(event)
        ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, Self.mods(event.modifierFlags))
    }

    override func mouseUp(with event: NSEvent) {
        guard let surface else { return }
        ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, Self.mods(event.modifierFlags))
        ghostty_surface_mouse_pressure(surface, 0, 0)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let surface,
              ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, Self.mods(event.modifierFlags))
        else { return super.rightMouseDown(with: event) }
    }

    override func rightMouseUp(with event: NSEvent) {
        guard let surface,
              ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, Self.mods(event.modifierFlags))
        else { return super.rightMouseUp(with: event) }
    }

    override func otherMouseDown(with event: NSEvent) {
        guard let surface, event.buttonNumber == 2 else { return }
        ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_MIDDLE, Self.mods(event.modifierFlags))
    }

    override func otherMouseUp(with event: NSEvent) {
        guard let surface, event.buttonNumber == 2 else { return }
        ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_MIDDLE, Self.mods(event.modifierFlags))
    }

    /// A right click Ghostty did not take: copy and paste, as in Ghostty.app.
    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: String(localized: "Copy"), action: #selector(copy(_:)), keyEquivalent: "")
        m.addItem(withTitle: String(localized: "Paste"), action: #selector(paste(_:)), keyEquivalent: "")
        m.addItem(.separator())
        m.addItem(withTitle: String(localized: "Clear"), action: #selector(clearScreen(_:)), keyEquivalent: "")
        return m
    }

    override func mouseMoved(with event: NSEvent) { sendPos(event) }
    override func mouseDragged(with event: NSEvent) { sendPos(event) }
    override func rightMouseDragged(with event: NSEvent) { sendPos(event) }
    override func otherMouseDragged(with event: NSEvent) { sendPos(event) }
    override func mouseEntered(with event: NSEvent) { sendPos(event) }

    override func mouseExited(with event: NSEvent) {
        guard let surface, NSEvent.pressedMouseButtons == 0 else { return }
        // outside the viewport: Ghostty stops reporting the mouse to programs
        ghostty_surface_mouse_pos(surface, -1, -1, Self.mods(event.modifierFlags))
    }

    override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        var x = event.scrollingDeltaX, y = event.scrollingDeltaY
        let precise = event.hasPreciseScrollingDeltas
        if precise { x *= 2; y *= 2 }   // Ghostty.app's factor
        let momentum: Int32 = switch event.momentumPhase {
        case .began: 1
        case .stationary: 2
        case .changed: 3
        case .ended: 4
        case .cancelled: 5
        case .mayBegin: 6
        default: 0
        }
        ghostty_surface_mouse_scroll(surface, x, y, (precise ? 1 : 0) | (momentum << 1))
    }

    override func pressureChange(with event: NSEvent) {
        guard let surface else { return }
        ghostty_surface_mouse_pressure(surface, UInt32(max(event.stage, 0)), Double(event.pressure))
    }

    // MARK: menu commands (the responder chain reaches the terminal before the window)

    @objc func copy(_ sender: Any?) { _ = perform("copy_to_clipboard") }
    @objc func paste(_ sender: Any?) { _ = perform("paste_from_clipboard") }
    @objc override func selectAll(_ sender: Any?) { _ = perform("select_all") }
    @objc func clearScreen(_ sender: Any?) { _ = perform("clear_screen") }

    private func perform(_ action: String) -> Bool {
        guard let surface else { return false }
        return action.withCString { ghostty_surface_binding_action(surface, $0, UInt(strlen($0))) }
    }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): return surface.map { ghostty_surface_has_selection($0) } ?? false
        case #selector(paste(_:)): return NSPasteboard.general.string(forType: .string) != nil
        default: return surface != nil
        }
    }

    // MARK: keyboard (after Ghostty's SurfaceView_AppKit)

    static func mods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var m: UInt32 = GHOSTTY_MODS_NONE.rawValue
        if flags.contains(.shift) { m |= GHOSTTY_MODS_SHIFT.rawValue }
        if flags.contains(.control) { m |= GHOSTTY_MODS_CTRL.rawValue }
        if flags.contains(.option) { m |= GHOSTTY_MODS_ALT.rawValue }
        if flags.contains(.command) { m |= GHOSTTY_MODS_SUPER.rawValue }
        if flags.contains(.capsLock) { m |= GHOSTTY_MODS_CAPS.rawValue }
        let raw = flags.rawValue
        if raw & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { m |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERCTLKEYMASK) != 0 { m |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERALTKEYMASK) != 0 { m |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERCMDKEYMASK) != 0 { m |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }
        return ghostty_input_mods_e(m)
    }

    private static func flags(_ mods: ghostty_input_mods_e) -> NSEvent.ModifierFlags {
        var f = NSEvent.ModifierFlags()
        if mods.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0 { f.insert(.shift) }
        if mods.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0 { f.insert(.control) }
        if mods.rawValue & GHOSTTY_MODS_ALT.rawValue != 0 { f.insert(.option) }
        if mods.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0 { f.insert(.command) }
        return f
    }

    private func keyEvent(_ action: ghostty_input_action_e, _ event: NSEvent, translationMods: NSEvent.ModifierFlags? = nil) -> ghostty_input_key_s {
        var k = ghostty_input_key_s()
        k.action = action
        k.keycode = UInt32(event.keyCode)
        k.text = nil
        k.composing = false
        k.mods = Self.mods(event.modifierFlags)
        // control and command never help make the text; everything else is taken to have
        k.consumed_mods = Self.mods((translationMods ?? event.modifierFlags).subtracting([.control, .command]))
        k.unshifted_codepoint = 0
        if event.type == .keyDown || event.type == .keyUp,
           let c = event.characters(byApplyingModifiers: [])?.unicodeScalars.first {
            k.unshifted_codepoint = c.value
        }
        return k
    }

    /// The text to send with a key: Ghostty encodes control characters itself, and the function
    /// keys' private-use characters are not text.
    private static func characters(_ event: NSEvent) -> String? {
        guard let chars = event.characters else { return nil }
        if chars.count == 1, let s = chars.unicodeScalars.first {
            if s.value < 0x20 { return event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control)) }
            if s.value >= 0xF700 && s.value <= 0xF8FF { return nil }
        }
        return chars
    }

    @discardableResult
    private func keyAction(_ action: ghostty_input_action_e, event: NSEvent, translationEvent: NSEvent? = nil, text: String? = nil, composing: Bool = false) -> Bool {
        guard let surface else { return false }
        var k = keyEvent(action, event, translationMods: translationEvent?.modifierFlags)
        k.composing = composing
        // a lone control character is encoded by Ghostty from the key, not sent as text
        if let text, !text.isEmpty, !(text.unicodeScalars.count == 1 && text.unicodeScalars.first!.value < 0x20) {
            return text.withCString { p in
                k.text = p
                return ghostty_surface_key(surface, k)
            }
        }
        return ghostty_surface_key(surface, k)
    }

    private func committedText(_ text: String) {
        guard let surface else { return }
        var k = ghostty_input_key_s()
        k.action = GHOSTTY_ACTION_PRESS
        k.mods = GHOSTTY_MODS_NONE
        k.consumed_mods = GHOSTTY_MODS_NONE
        text.withCString { p in
            k.text = p
            _ = ghostty_surface_key(surface, k)
        }
    }

    override func keyDown(with event: NSEvent) {
        guard let surface else { return interpretKeyEvents([event]) }
        // option-as-alt and the like: the mods that should make the text, per the user's config
        let ghosttyFlags = Self.flags(ghostty_surface_key_translation_mods(surface, Self.mods(event.modifierFlags)))
        var translationMods = event.modifierFlags
        for f in [NSEvent.ModifierFlags.shift, .control, .option, .command] {
            if ghosttyFlags.contains(f) { translationMods.insert(f) } else { translationMods.remove(f) }
        }
        // the same event when nothing changed: input methods (Korean…) depend on it
        let translationEvent = translationMods == event.modifierFlags ? event : (NSEvent.keyEvent(
            with: event.type, location: event.locationInWindow, modifierFlags: translationMods,
            timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
            characters: event.characters(byApplyingModifiers: translationMods) ?? "",
            charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
            isARepeat: event.isARepeat, keyCode: event.keyCode) ?? event)
        let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS

        keyTextAccumulator = []
        defer { keyTextAccumulator = nil }
        let markedBefore = markedText.length > 0
        lastPerformKeyEvent = nil
        interpretKeyEvents([translationEvent])
        syncPreedit(clearIfNeeded: markedBefore)
        let composing = markedText.length > 0 || markedBefore

        if let list = keyTextAccumulator, !list.isEmpty {
            // text an input method committed
            for text in list where !(composing && Self.isControl(text)) {
                if markedBefore { committedText(text) } else { keyAction(action, event: event, translationEvent: translationEvent, text: text) }
            }
        } else {
            if composing && Self.isControl(event.characters) { return }
            keyAction(action, event: event, translationEvent: translationEvent, text: Self.characters(translationEvent), composing: composing)
        }
    }

    private static func isControl(_ text: String?) -> Bool {
        guard let text, text.unicodeScalars.count == 1, let s = text.unicodeScalars.first else { return false }
        return s.value < 0x20
    }

    override func keyUp(with event: NSEvent) { keyAction(GHOSTTY_ACTION_RELEASE, event: event) }

    override func flagsChanged(with event: NSEvent) {
        let mod: UInt32
        switch event.keyCode {
        case 0x39: mod = GHOSTTY_MODS_CAPS.rawValue
        case 0x38, 0x3C: mod = GHOSTTY_MODS_SHIFT.rawValue
        case 0x3B, 0x3E: mod = GHOSTTY_MODS_CTRL.rawValue
        case 0x3A, 0x3D: mod = GHOSTTY_MODS_ALT.rawValue
        case 0x37, 0x36: mod = GHOSTTY_MODS_SUPER.rawValue
        default: return
        }
        if hasMarkedText() { return }
        let mods = Self.mods(event.modifierFlags)
        var action = GHOSTTY_ACTION_RELEASE
        if mods.rawValue & mod != 0 {
            let raw = event.modifierFlags.rawValue
            let sidePressed: Bool = switch event.keyCode {
            case 0x3C: raw & UInt(NX_DEVICERSHIFTKEYMASK) != 0
            case 0x3E: raw & UInt(NX_DEVICERCTLKEYMASK) != 0
            case 0x3D: raw & UInt(NX_DEVICERALTKEYMASK) != 0
            case 0x36: raw & UInt(NX_DEVICERCMDKEYMASK) != 0
            default: true
            }
            if sidePressed { action = GHOSTTY_ACTION_PRESS }
        }
        keyAction(action, event: event)
    }

    /// ⌘ and ⌃ keys come here before the menu. A Ghostty binding of the user's runs here; the rest
    /// goes to the menu first (the app's shortcuts win), and what the menu does not take comes back
    /// through doCommand to the shell (⌃R, ⌃A…).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self, let surface else { return false }
        var k = keyEvent(GHOSTTY_ACTION_PRESS, event)
        var flags: ghostty_binding_flags_e = ghostty_binding_flags_e(0)
        let isBinding = (event.characters ?? "").withCString { p in
            k.text = p
            return ghostty_surface_key_is_binding(surface, k, &flags)
        }
        if isBinding {
            keyDown(with: event)
            return true
        }
        let equivalent: String
        switch event.charactersIgnoringModifiers {
        case "\r":
            guard event.modifierFlags.contains(.control) else { return false }
            equivalent = "\r"
        case "/":
            // ⌃/ as ⌃_ (macOS beeps at ⌃/)
            guard event.modifierFlags.contains(.control), event.modifierFlags.isDisjoint(with: [.shift, .command, .option]) else { return false }
            equivalent = "_"
        default:
            if event.timestamp == 0 { return false }
            if !event.modifierFlags.contains(.command) && !event.modifierFlags.contains(.control) {
                lastPerformKeyEvent = nil
                return false
            }
            if let last = lastPerformKeyEvent {
                lastPerformKeyEvent = nil
                if last == event.timestamp {
                    equivalent = event.characters ?? ""
                    break
                }
            }
            lastPerformKeyEvent = event.timestamp
            return false
        }
        guard let e = NSEvent.keyEvent(
            with: .keyDown, location: event.locationInWindow, modifierFlags: event.modifierFlags,
            timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
            characters: equivalent, charactersIgnoringModifiers: equivalent,
            isARepeat: event.isARepeat, keyCode: event.keyCode) else { return false }
        keyDown(with: e)
        return true
    }

    override func doCommand(by selector: Selector) {
        // a ⌘/⌃ key the menu did not take: back through the event system to keyDown, for the shell
        if let last = lastPerformKeyEvent, let current = NSApp.currentEvent, last == current.timestamp {
            NSApp.sendEvent(current)
        }
    }

    // MARK: NSTextInputClient (input methods, dead keys, dictation)

    func hasMarkedText() -> Bool { markedText.length > 0 }
    func markedRange() -> NSRange { markedText.length > 0 ? NSRange(location: 0, length: markedText.length) : NSRange() }
    func selectedRange() -> NSRange { NSRange() }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint) -> Int { 0 }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        switch string {
        case let v as NSAttributedString: markedText = NSMutableAttributedString(attributedString: v)
        case let v as String: markedText = NSMutableAttributedString(string: v)
        default: return
        }
        if keyTextAccumulator == nil { syncPreedit() }
    }

    func unmarkText() {
        if markedText.length > 0 {
            markedText.mutableString.setString("")
            syncPreedit()
        }
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface else { return .zero }
        var x = 0.0, y = 0.0, w = 0.0, h = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &w, &h)
        // Ghostty's origin is the top left, AppKit's the bottom left
        let r = convert(NSRect(x: x, y: bounds.height - y, width: range.length == 0 ? 0 : w, height: h), to: nil)
        return window?.convertToScreen(r) ?? r
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard NSApp.currentEvent != nil else { return }
        let chars: String = switch string {
        case let v as NSAttributedString: v.string
        case let v as String: v
        default: ""
        }
        unmarkText()
        if keyTextAccumulator != nil {
            keyTextAccumulator?.append(chars)
            return
        }
        // dictation and the like: typed input, never a paste
        if !chars.isEmpty { committedText(chars) }
    }

    private func syncPreedit(clearIfNeeded: Bool = true) {
        guard let surface else { return }
        if markedText.length > 0 {
            let s = markedText.string
            s.withCString { ghostty_surface_preedit(surface, $0, UInt(strlen($0))) }
        } else if clearIfNeeded {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }
}

// MARK: - Splits: the terminals of one tab

/// Where a new split goes, from the terminal that has the keyboard.
enum SplitDirection { case right, down, left, up }

/// One tab's terminals, split as Ghostty splits a window (⌘D right, ⌘⇧D down, from the user's
/// config): a tree whose leaves are terminals and whose inner nodes are splits with a divider.
final class TerminalGroup: FlippedView {
    private final class Node {
        var view: TerminalView?
        var a: Node?, b: Node?
        /// Side by side (a split right or left); else one above the other.
        var sideBySide = true
        var ratio: CGFloat = 0.5
        weak var parent: Node?
        var divider: PaneDivider?
        var rect: NSRect = .zero

        init(_ v: TerminalView) { view = v }

        var leaves: [TerminalView] {
            if let view { return [view] }
            return (a?.leaves ?? []) + (b?.leaves ?? [])
        }

        func find(_ v: TerminalView) -> Node? {
            if let view { return view === v ? self : nil }
            return a?.find(v) ?? b?.find(v)
        }

        func find(divider d: PaneDivider) -> Node? {
            if divider === d { return self }
            return a?.find(divider: d) ?? b?.find(divider: d)
        }
    }

    private var root: Node
    /// The terminal with the keyboard, or the last one that had it: the folder view follows it.
    var focused: TerminalView
    private let make: (URL?) -> TerminalView
    /// The last terminal closed.
    var onEmpty: (() -> Void)?

    var terminals: [TerminalView] { root.leaves }

    init(directory: URL?, make: @escaping (URL?) -> TerminalView) {
        self.make = make
        let v = make(directory)
        root = Node(v)
        focused = v
        super.init(frame: .zero)
        addSubview(v)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// new_split: the terminal with the keyboard shares its place with a new one, in its folder.
    func split(_ dir: SplitDirection) {
        guard let node = root.find(focused), let current = node.view else { return }
        let v = make(focused.pwd.map { URL(fileURLWithPath: $0) })
        addSubview(v)
        let old = Node(current), new = Node(v)
        let newFirst = dir == .left || dir == .up
        // the node becomes the split in place, so its parent keeps pointing at it
        node.view = nil
        node.a = newFirst ? new : old
        node.b = newFirst ? old : new
        old.parent = node
        new.parent = node
        node.sideBySide = dir == .right || dir == .left
        node.ratio = 0.5
        let d = PaneDivider()
        d.stacked = !node.sideBySide
        d.onDrag = { [weak self, weak d] p in
            guard let self, let d, let n = self.root.find(divider: d) else { return }
            self.drag(n, to: p)
        }
        node.divider = d
        addSubview(d)
        needsLayout = true
        layoutSubtreeIfNeeded()
        focused = v   // it starts in the same folder: nothing for the folder view to follow
        focus(v)
    }

    /// The terminal goes (its shell ends); its neighbour takes its place.
    func close(_ v: TerminalView) {
        guard let node = root.find(v) else { return }
        v.close()
        v.removeFromSuperview()
        guard let parent = node.parent, let sibling = parent.a === node ? parent.b : parent.a else {
            onEmpty?()
            return
        }
        parent.divider?.removeFromSuperview()
        // the parent becomes its other child
        parent.view = sibling.view
        parent.a = sibling.a
        parent.b = sibling.b
        parent.sideBySide = sibling.sideBySide
        parent.ratio = sibling.ratio
        parent.divider = sibling.divider
        parent.a?.parent = parent
        parent.b?.parent = parent
        needsLayout = true
        layoutSubtreeIfNeeded()
        if focused === v, let next = parent.leaves.first { focus(next) }
    }

    func focus(_ v: TerminalView) {
        // the keyboard first: onFocus tells a change of split by `focused` still being the old one
        if window?.firstResponder !== v { window?.makeFirstResponder(v) }
        focused = v
    }

    /// goto_split: the previous or next terminal, or the nearest one in a direction.
    func goto(_ t: ghostty_action_goto_split_e) -> Bool {
        let all = terminals
        guard all.count > 1, let i = all.firstIndex(where: { $0 === focused }) else { return false }
        let n = all.count
        let target: TerminalView?
        switch t {
        case GHOSTTY_GOTO_SPLIT_PREVIOUS: target = all[(i - 1 + n) % n]
        case GHOSTTY_GOTO_SPLIT_NEXT: target = all[(i + 1) % n]
        default:
            let f = focused.frame
            // this view is flipped: up is a smaller y
            let candidates = all.filter { $0 !== focused }.filter { c in
                let g = c.frame
                switch t {
                case GHOSTTY_GOTO_SPLIT_LEFT: return g.maxX <= f.minX + 1 && g.maxY > f.minY && g.minY < f.maxY
                case GHOSTTY_GOTO_SPLIT_RIGHT: return g.minX >= f.maxX - 1 && g.maxY > f.minY && g.minY < f.maxY
                case GHOSTTY_GOTO_SPLIT_UP: return g.maxY <= f.minY + 1 && g.maxX > f.minX && g.minX < f.maxX
                case GHOSTTY_GOTO_SPLIT_DOWN: return g.minY >= f.maxY - 1 && g.maxX > f.minX && g.minX < f.maxX
                default: return false
                }
            }
            target = candidates.min { hypot($0.frame.midX - f.midX, $0.frame.midY - f.midY) < hypot($1.frame.midX - f.midX, $1.frame.midY - f.midY) }
        }
        guard let target else { return false }
        focus(target)
        return true
    }

    /// equalize_splits: every split back to halves.
    func equalize() {
        func walk(_ n: Node?) {
            guard let n, n.view == nil else { return }
            n.ratio = 0.5
            walk(n.a)
            walk(n.b)
        }
        walk(root)
        needsLayout = true
    }

    /// resize_split: the nearest divider of that orientation moves `amount` points that way.
    func resize(_ r: ghostty_action_resize_split_s) -> Bool {
        let across = r.direction == GHOSTTY_RESIZE_SPLIT_LEFT || r.direction == GHOSTTY_RESIZE_SPLIT_RIGHT
        var n = root.find(focused)?.parent
        while let p = n, p.sideBySide != across { n = p.parent }
        guard let split = n else { return false }
        let length = across ? split.rect.width : split.rect.height
        guard length > 0 else { return false }
        let step = CGFloat(r.amount) / length
        let grow = r.direction == GHOSTTY_RESIZE_SPLIT_RIGHT || r.direction == GHOSTTY_RESIZE_SPLIT_DOWN
        split.ratio = min(max(split.ratio + (grow ? step : -step), 0.1), 0.9)
        needsLayout = true
        return true
    }

    private func drag(_ n: Node, to p: CGFloat?) {
        let r = n.rect
        if let p {
            let (start, length) = n.sideBySide ? (r.minX, r.width) : (r.minY, r.height)
            n.ratio = min(max((p - start - 3) / max(length - 6, 1), 0.1), 0.9)
        } else {
            n.ratio = 0.5   // a double click: halves
        }
        needsLayout = true
    }

    /// The panel shows or hides this tab's terminals: Ghostty stops drawing hidden ones.
    func setVisible(_ visible: Bool) {
        isHidden = !visible
        for t in terminals { t.isHidden = !visible }
    }

    func closeAll() {
        terminals.forEach { $0.close() }
    }

    override func layout() {
        super.layout()
        place(root, bounds)
    }

    private func place(_ n: Node, _ r: NSRect) {
        n.rect = r
        if let v = n.view {
            v.frame = r
            return
        }
        guard let a = n.a, let b = n.b else { return }
        if n.sideBySide {
            let w = floor(min(max((r.width - 6) * n.ratio, 60), max(r.width - 66, 60)))
            place(a, NSRect(x: r.minX, y: r.minY, width: w, height: r.height))
            n.divider?.frame = NSRect(x: r.minX + w, y: r.minY, width: 6, height: r.height)
            place(b, NSRect(x: r.minX + w + 6, y: r.minY, width: max(r.width - w - 6, 0), height: r.height))
        } else {
            let h = floor(min(max((r.height - 6) * n.ratio, 40), max(r.height - 46, 40)))
            place(a, NSRect(x: r.minX, y: r.minY, width: r.width, height: h))
            n.divider?.frame = NSRect(x: r.minX, y: r.minY + h, width: r.width, height: 6)
            place(b, NSRect(x: r.minX, y: r.minY + h + 6, width: r.width, height: max(r.height - h - 6, 0)))
        }
    }
}

// MARK: - The panel: a tab's terminals, or a line that says what went wrong

final class TerminalPanel: FlippedView {
    /// The divider above the panel: drag to give the terminal more or less of the window.
    let divider = PaneDivider()
    private let message = NSTextField(labelWithString: "")
    private(set) var group: TerminalGroup?
    /// The terminal with the keyboard (or that last had it) in the tab shown.
    var terminal: TerminalView? { group?.focused }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        divider.stacked = true
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.isHidden = true
        addSubview(message)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Shows `g` (a tab's terminals) in the panel; the others stay alive but hidden.
    func show(_ g: TerminalGroup?) {
        if group !== g {
            group?.setVisible(false)
            group = g
        }
        if let g {
            if g.superview !== self { addSubview(g) }
            g.setVisible(true)
        }
        let failed = g != nil && g?.focused.surface == nil
        message.stringValue = GhosttyRuntime.shared.app == nil
            ? String(localized: "The terminal could not start (libghostty). See Console for “Deep Files”.")
            : String(localized: "The terminal could not start.")
        message.isHidden = !failed
        needsLayout = true
    }

    override func layout() {
        super.layout()
        group?.frame = bounds
        message.frame = NSRect(x: 12, y: bounds.midY - 10, width: bounds.width - 24, height: 20)
    }
}
