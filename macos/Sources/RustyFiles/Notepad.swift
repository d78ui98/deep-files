import AppKit
import UniformTypeIdentifiers
@preconcurrency import WebKit

// rusty-deep: the notepad, a window of its own for plain text (⌥⌘N). AppKit's text view does the
// editing; reading, writing and keeping the unsaved tabs is Rust (crates/rf-mac/src/notepad.rs).

extension AppSettings {
    /// Files › Open text files in Notepad: a double click opens text here instead of in the Mac's app.
    static var notepadOpensText: Bool {
        get { UserDefaults.standard.bool(forKey: "notepadOpensText") }
        set {
            UserDefaults.standard.set(newValue, forKey: "notepadOpensText")
            NotificationCenter.default.post(name: .rfSettingsChanged, object: nil, userInfo: ["key": "notepadOpensText"])
        }
    }
}

extension AppDelegate {
    /// ⌥⌘N: the notepad as it was left, with the text files selected in the folder view opened in it.
    /// Here and not in the browser window, so it works from the notepad and with no window open.
    @objc func openNotepad(_ sender: Any?) {
        let browser = (NSApp.keyWindow ?? NSApp.orderedWindows.first)?.windowController as? BrowserWindowController
        // with the keyboard in the terminal a selection is what was clicked earlier, not what is meant
        let inTerminal = browser?.window?.firstResponder is TerminalView
        let files = browser.map { !inTerminal && $0.list.archiveIsNil ? $0.list.selectedURLs.filter(Notepad.mayBeText) : [] } ?? []
        if files.isEmpty { Notepad.shared.show() } else { Notepad.shared.open(files, quiet: true) }
    }
}

// MARK: - one tab

@MainActor
final class NotepadPage: NSObject {
    var url: URL?
    var format = NotepadFormat(encoding: "UTF-8", bom: false, ending: .lf)
    var stamp = ""
    /// False: the file has bytes its encoding does not allow, and saving would change them.
    var exact = true
    /// The text as it is in the file; nil: not known (unsaved text from an earlier run).
    var saved: String? = ""
    /// A kept tab whose file is still being read.
    var loading = false
    var saving = false
    let undo = UndoManager()
    let scroll = NSScrollView()
    let text: NotepadTextView
    private(set) var colours: NotepadColouring!
    /// A Markdown file shown as a page (NotepadPreview.swift) instead of its text.
    var preview = false
    /// How far down the page is, 0 to 1, for coming back to this tab.
    var previewPlace = 0.0

    override init() {
        // TextKit 1: with non-contiguous layout it opens big files at once and scrolls them evenly
        let storage = NSTextStorage(), layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        layout.addTextContainer(container)
        text = NotepadTextView(frame: .zero, textContainer: container)
        super.init()
        text.isRichText = false
        text.importsGraphics = false
        text.allowsUndo = true
        text.usesFontPanel = false
        text.usesFindBar = true
        text.isIncrementalSearchingEnabled = true
        // what is typed is what is kept: no curly quotes, long dashes or corrections
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isAutomaticLinkDetectionEnabled = false
        text.isAutomaticDataDetectionEnabled = false
        text.isAutomaticTextCompletionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.isGrammarCheckingEnabled = false
        text.smartInsertDeleteEnabled = false
        text.inlinePredictionType = .no
        text.textContainerInset = NSSize(width: 12, height: 12)
        text.textColor = .textColor
        text.backgroundColor = NotepadColors.page
        text.isVerticallyResizable = true
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.setAccessibilityLabel(String(localized: "Note text"))
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = NotepadColors.page
        colours = NotepadColouring(text, in: scroll)
    }

    private var ext: String { url?.pathExtension.lowercased() ?? "" }
    var isJSON: Bool { ["json", "jsonl", "ndjson", "geojson", "webmanifest"].contains(ext) }
    /// Past 2 MB a page takes too long to make; such a file is shown as text.
    var canPreview: Bool { ["md", "markdown"].contains(ext) && text.textStorage!.length <= 2_000_000 }

    /// How far down the text is, 0 to 1.
    var textPlace: Double {
        get {
            let room = text.frame.height - scroll.contentSize.height
            return room > 0 ? min(max(scroll.contentView.bounds.minY / room, 0), 1) : 0
        }
        set {
            let length = text.textStorage!.length
            // the height is a guess until the lines are laid out; for a long text that would be felt
            guard length <= 500_000 else { return text.scrollRangeToVisible(NSRange(location: Int(Double(length) * newValue), length: 0)) }
            text.layoutManager?.ensureLayout(for: text.textContainer!)
            text.sizeToFit()
            let room = max(text.frame.height - scroll.contentSize.height, 0)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: room * newValue))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    var dirty: Bool {
        if loading { return false }
        guard let saved else { return true }
        // the lengths first: they settle nearly every key press
        return text.textStorage!.length != (saved as NSString).length || text.string != saved
    }

    var isEmptyNote: Bool { url == nil && !loading && text.textStorage!.length == 0 }

    var title: String {
        if let url { return url.lastPathComponent }
        let head = (text.string as NSString).substring(to: min(text.textStorage!.length, 200))
        let line = head.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) }
        return line.map { String($0.trimmingCharacters(in: .whitespaces).prefix(40)) } ?? String(localized: "Untitled")
    }

    func fill(_ f: NotepadFile) {
        saved = f.text
        put(f.text)
        (format, stamp, exact, loading) = (f.format, f.stamp, f.exact, false)
        text.isEditable = true
    }

    /// New contents that are not an edit (nothing to undo).
    func put(_ s: String) {
        text.string = s
        undo.removeAllActions()
        text.setSelectedRange(NSRange(location: 0, length: 0))
        colours.changed()
    }

    func apply(zoom: Int, wrap: Bool) {
        let font = NSFont.monospacedSystemFont(ofSize: 14 * CGFloat(zoom) / 100, weight: .regular)
        if text.font != font { text.font = font }
        text.typingAttributes = [.font: font, .foregroundColor: NSColor.textColor]
        let container = text.textContainer!
        scroll.hasHorizontalScroller = !wrap
        text.isHorizontallyResizable = !wrap
        container.widthTracksTextView = wrap
        if wrap {
            text.autoresizingMask = [.width]
            text.setFrameSize(NSSize(width: scroll.contentSize.width, height: text.frame.height))
            container.size = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
        } else {
            text.autoresizingMask = []
            container.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        }
        colours.shown()
    }
}

/// Files dropped on the text open in tabs; a plain text view would type their paths.
final class NotepadTextView: NSTextView {
    private func files(_ i: NSDraggingInfo) -> [URL] { Notepad.files(on: i.draggingPasteboard) }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        files(sender).isEmpty ? super.draggingEntered(sender) : .copy
    }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        files(sender).isEmpty ? super.draggingUpdated(sender) : .copy
    }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let f = files(sender)
        if f.isEmpty { return super.performDragOperation(sender) }
        Notepad.shared.open(f)
        return true
    }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { super.acceptableDragTypes + [.fileURL] }
}

// MARK: - the window's parts

/// Windows 11's surfaces, as in Theme.swift, but never see-through: text is read here.
@MainActor
enum NotepadColors {
    private static func pair(_ light: UInt32, _ dark: UInt32, _ black: UInt32) -> NSColor {
        NSColor(name: nil) { a in
            guard a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua else { return Palette.hex(light) }
            return Palette.hex(MainActor.assumeIsolated { AppSettings.theme == .black } ? black : dark)
        }
    }
    static let bar = pair(0xF3F3F3, 0x202020, 0x000000)
    static let page = pair(0xFFFFFF, 0x2B2B2B, 0x0A0A0A)
    static let line = pair(0xDDDDDD, 0x404040, 0x303030)
    static let hover = pair(0xE5E5E5, 0x3A3A3A, 0x1C1C1C)
}

/// A flat colour that follows light and dark.
class NotepadPane: FlippedView {
    var fill: NSColor { didSet { needsDisplay = true } }
    var topLine = false
    var bottomLine = false
    init(_ c: NSColor) {
        fill = c
        super.init(frame: .zero)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        bounds.fill()
        NotepadColors.line.setFill()
        if topLine { NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill() }
        if bottomLine { NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill() }
    }
}

final class NotepadTabView: NSView {
    private let label = NSTextField(labelWithString: "")
    private let close = NSButton()
    private var hovered = false { didSet { needsDisplay = true } }
    var active = false { didSet { needsDisplay = true } }
    var dirty = false
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?

    init() {
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        close.isBordered = false
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 9, weight: .medium))
        close.target = self
        close.action = #selector(closed)
        addSubview(label)
        addSubview(close)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ title: String, path: String?, dirty: Bool, active: Bool) {
        if label.stringValue != title { label.stringValue = title }
        self.dirty = dirty
        self.active = active
        toolTip = path ?? title
        close.setAccessibilityLabel(String(localized: "Close \(title)"))
        setAccessibilityLabel(dirty ? String(localized: "\(title), not saved") : title)
        setAccessibilityValue(active ? 1 : 0)
    }
    @objc private func closed() { onClose?() }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onSelect?() }
    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { onClose?() } }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func accessibilityPerformPress() -> Bool { onSelect?(); return true }
    override func accessibilityChildren() -> [Any]? { [close] }

    override func layout() {
        super.layout()
        let h = label.intrinsicContentSize.height
        label.frame = NSRect(x: 22, y: (bounds.height - h) / 2, width: max(bounds.width - 50, 0), height: h)
        close.frame = NSRect(x: bounds.width - 26, y: (bounds.height - 20) / 2, width: 20, height: 20)
    }
    override func draw(_ dirtyRect: NSRect) {
        if active || hovered {
            (active ? NotepadColors.page : NotepadColors.hover).setFill()
            // past the bottom edge, which cuts the lower corners off
            NSBezierPath(roundedRect: NSRect(x: 0, y: -10, width: bounds.width, height: bounds.height + 10), xRadius: 8, yRadius: 8).fill()
        }
        if dirty {
            NSColor.secondaryLabelColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: 9, y: bounds.midY - 3.5, width: 7, height: 7)).fill()
        }
    }
}

final class NotepadMenuItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, enabled: Bool = true, on: Bool = false, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: nil, keyEquivalent: key)
        keyEquivalentModifierMask = mods
        isEnabled = enabled
        state = on ? .on : .off
        target = self
        action = #selector(fire)
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}

/// Keys the menu bar gives to files or lacks (⌘S, ⇧⌘S, ⌘O…): the window sees them first.
final class NotepadWindow: NSWindow {
    var onKey: ((String, NSEvent.ModifierFlags) -> Bool)?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if event.type == .keyDown, mods.contains(.command), attachedSheet == nil,
            let k = event.charactersIgnoringModifiers?.lowercased(), onKey?(k, mods) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - the window

@MainActor
final class Notepad: NSWindowController, NSWindowDelegate, NSTextViewDelegate, NSMenuItemValidation, NSSearchFieldDelegate {
    static let shared = Notepad()

    private(set) var pages: [NotepadPage] = []
    private(set) var current: NotepadPage?
    private let root = FlippedView()
    private let bar = NotepadPane(NotepadColors.bar)
    private let strip = NSScrollView()
    private let tabRow = FlippedView()
    private var tabViews: [NotepadTabView] = []
    private let plus = NSButton()
    private let menuRow = NotepadPane(NotepadColors.page)
    private var menuButtons: [NSButton] = []
    /// Preview or Edit, for a Markdown file; the page itself, made for the first one.
    private let views = NSSegmentedControl()
    private var page: NotepadPreview?
    private var pageTurn = 0
    /// ⌘F on the page: AppKit's find bar belongs to text views.
    private let pageFind = NSSearchField()
    private let status = NotepadPane(NotepadColors.bar)
    private let place = NSTextField(labelWithString: ""), count = NSTextField(labelWithString: "")
    private let zoomLabel = NSTextField(labelWithString: ""), ending = NSTextField(labelWithString: ""), encoding = NSTextField(labelWithString: "")

    /// Where the tabs are kept. RF_NOTEPAD_DIR (development): elsewhere, so a test leaves the user's alone.
    private let keepFile: String = {
        let dir = ProcessInfo.processInfo.environment["RF_NOTEPAD_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Deep Files", isDirectory: true)
        return dir.appendingPathComponent("notepad.json").path
    }()
    private let keepQueue = DispatchQueue(label: "deepfiles.notepad.keep", qos: .utility)
    private var keepPlanned = false
    private var statusPlanned = false
    /// The kept tabs are read once, when the window is first wanted; until then nothing is kept over them.
    private var restored = false
    private var waiting: [() -> Void]?

    private var zoom: Int {
        get { let z = UserDefaults.standard.integer(forKey: "notepadZoom"); return z == 0 ? 100 : z }
        set { UserDefaults.standard.set(min(max(newValue, 50), 400), forKey: "notepadZoom"); applyLook() }
    }
    private var wrap: Bool {
        get { UserDefaults.standard.object(forKey: "notepadWrap") == nil || UserDefaults.standard.bool(forKey: "notepadWrap") }
        set { UserDefaults.standard.set(newValue, forKey: "notepadWrap"); applyLook() }
    }
    private var statusShown: Bool {
        get { !UserDefaults.standard.bool(forKey: "notepadStatusHidden") }
        set { UserDefaults.standard.set(!newValue, forKey: "notepadStatusHidden"); layoutParts() }
    }

    private init() {
        let w = NotepadWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = String(localized: "Notepad")
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.tabbingMode = .disallowed
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        // as in BrowserWindowController: it makes the title bar 40 high
        w.toolbar = NSToolbar(identifier: "deepfiles.notepad")
        w.toolbarStyle = .unifiedCompact
        w.minSize = NSSize(width: 380, height: 240)
        super.init(window: w)
        w.delegate = self
        w.onKey = { [weak self] in self?.key($0, $1) ?? false }
        w.contentView = NotepadRoot(root) { [weak self] in self?.layoutParts() }
        if !w.setFrameUsingName("notepad") { w.center() }
        w.setFrameAutosaveName("notepad")
        build()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keepNow(wait: true) }
        }
        NotificationCenter.default.addObserver(forName: .rfSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.root.subviews.forEach { $0.needsDisplay = true } }
        }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func build() {
        strip.documentView = tabRow
        strip.drawsBackground = false
        // it is under the title bar, and AppKit would push the tabs down out of sight
        strip.automaticallyAdjustsContentInsets = false
        strip.contentInsets = NSEdgeInsetsZero
        strip.horizontalScrollElasticity = .none
        strip.verticalScrollElasticity = .none
        plus.image = NSImage(systemSymbolName: "plus", accessibilityDescription: String(localized: "New tab"))
        plus.toolTip = String(localized: "New tab (⌘T)")
        plus.isBordered = false
        plus.target = self
        plus.action = #selector(newTab(_:))
        bar.addSubview(strip)
        bar.addSubview(plus)
        menuRow.bottomLine = true
        status.topLine = true
        for (i, t) in [String(localized: "File"), String(localized: "Edit"), String(localized: "View")].enumerated() {
            let b = NSButton(title: t, target: self, action: #selector(menuPressed(_:)))
            b.tag = i
            b.isBordered = false
            b.font = .systemFont(ofSize: 13)
            menuButtons.append(b)
            menuRow.addSubview(b)
        }
        views.segmentCount = 2
        views.setLabel(String(localized: "Preview"), forSegment: 0)
        views.setLabel(String(localized: "Edit"), forSegment: 1)
        views.controlSize = .small
        views.toolTip = String(localized: "Preview or edit (⇧⌘V)")
        views.target = self
        views.action = #selector(viewChosen(_:))
        pageFind.controlSize = .small
        pageFind.isHidden = true
        pageFind.placeholderString = String(localized: "Find")
        pageFind.sendsWholeSearchString = true
        pageFind.target = self
        pageFind.action = #selector(findOnPage(_:))
        pageFind.delegate = self
        menuRow.addSubview(views)
        menuRow.addSubview(pageFind)
        for l in [place, count, zoomLabel, ending, encoding] {
            l.font = .systemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor
            status.addSubview(l)
        }
        [bar, menuRow, status].forEach(root.addSubview)
    }

    private func layoutParts() {
        let b = root.bounds, barH: CGFloat = 40, menuH: CGFloat = 32, statusH: CGFloat = statusShown ? 26 : 0
        bar.frame = NSRect(x: 0, y: 0, width: b.width, height: barH)
        menuRow.frame = NSRect(x: 0, y: barH, width: b.width, height: menuH)
        status.isHidden = !statusShown
        status.frame = NSRect(x: 0, y: b.height - statusH, width: b.width, height: statusH)
        // full screen has no window buttons
        let left: CGFloat = window?.styleMask.contains(.fullScreen) == true ? 10 : 82
        let room = max(b.width - left - 44, 60)
        let w = tabViews.isEmpty ? 0 : min(max(floor(room / CGFloat(tabViews.count)), 90), 190)
        let total = w * CGFloat(tabViews.count)
        strip.frame = NSRect(x: left, y: 6, width: min(total, room), height: 34)
        tabRow.frame = NSRect(x: 0, y: 0, width: total, height: 34)
        for (i, v) in tabViews.enumerated() { v.frame = NSRect(x: CGFloat(i) * w, y: 0, width: w, height: 34) }
        plus.frame = NSRect(x: strip.frame.maxX + 6, y: 9, width: 28, height: 26)
        var x: CGFloat = 8
        for m in menuButtons {
            let mw = m.intrinsicContentSize.width + 18
            m.frame = NSRect(x: x, y: 3, width: mw, height: 25)
            x += mw
        }
        views.sizeToFit()
        views.setFrameOrigin(NSPoint(x: b.width - views.frame.width - 10, y: (menuH - views.frame.height) / 2))
        let findW = min(180, max(views.frame.minX - x - 16, 60))
        pageFind.frame = NSRect(x: views.frame.minX - findW - 8, y: 5, width: findW, height: 22)
        let content = NSRect(x: 0, y: barH + menuH, width: b.width, height: max(b.height - barH - menuH - statusH, 0))
        for p in pages { p.scroll.frame = content }
        page?.view.frame = content
        layoutStatus()
    }

    private func layoutStatus() {
        var x: CGFloat = 14
        for l in [place, count] {
            l.sizeToFit()
            l.setFrameOrigin(NSPoint(x: x, y: 6))
            x = l.frame.maxX + 18
        }
        var r = status.bounds.width - 14
        for l in [encoding, ending, zoomLabel] {
            l.sizeToFit()
            r -= l.frame.width
            l.setFrameOrigin(NSPoint(x: r, y: 6))
            // a narrow window: what does not fit gives way
            l.isHidden = r < x
            r -= 18
        }
    }

    // MARK: showing and opening

    /// The window with the tabs it had; an empty note when there are none.
    func show() {
        present()
        whenRestored { [weak self] in
            guard let self else { return }
            if self.pages.isEmpty { self.add(NotepadPage()) }
            self.focus()
        }
    }

    private func present() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    private func focus() {
        guard let p = current else { return }
        if p.preview { if let v = page?.view { window?.makeFirstResponder(v) } } else { window?.makeFirstResponder(p.text) }
    }

    // MARK: the Markdown page

    @objc private func viewChosen(_ sender: Any?) { setPreview(views.selectedSegment == 0) }

    func setPreview(_ on: Bool) {
        guard let p = current, p.preview != on, !on || p.canPreview else { return refreshView() }
        if on {
            p.previewPlace = p.textPlace
            p.preview = true
            showCurrent()
        } else {
            // the text opens where the page was
            page?.place { [weak self] at in
                p.preview = false
                if self?.current === p { self?.showCurrent() }
                p.textPlace = at
            }
        }
    }

    /// The current tab's text or page in the window.
    private func showCurrent() {
        guard let p = current else { return }
        for q in pages { q.scroll.isHidden = q !== p || q.preview }
        if p.preview { render(p) } else {
            pageTurn += 1
            page?.view.isHidden = true
            p.colours.shown()
        }
        refreshView()
        focus()
    }

    /// The Preview / Edit switch and what goes with it.
    private func refreshView() {
        let p = current
        views.isHidden = p.map { !$0.canPreview && !$0.preview } ?? true
        views.selectedSegment = p?.preview == true ? 0 : 1
        if p?.preview != true { pageFind.isHidden = true }
    }

    private func render(_ p: NotepadPage) {
        let page = page ?? NotepadPreview()
        if self.page == nil {
            self.page = page
            page.view.isHidden = true
            page.onOpen = { [weak self] in self?.open([$0]) }
            page.onCrash = { [weak self] in if let p = self?.current, p.preview { self?.setPreview(false) } }
            root.addSubview(page.view, positioned: .below, relativeTo: bar)
            layoutParts()
        }
        pageTurn += 1
        let turn = pageTurn
        let folder = p.url?.deletingLastPathComponent() ?? URL(fileURLWithPath: "/")
        nonisolated(unsafe) let text = (p.text.string as NSString).copy() as! NSString
        page.view.pageZoom = CGFloat(zoom) / 100
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let html = Result { try notepadMarkdown(text: text as String) }
            DispatchQueue.main.async {
                // another tab or view was chosen meanwhile
                guard let self, self.pageTurn == turn else { return }
                guard case .success(let html) = html else {
                    p.preview = false
                    return self.showCurrent()
                }
                page.load(html, folder: folder) {
                    guard self.pageTurn == turn else { return }
                    page.go(to: p.previewPlace) {
                        guard self.pageTurn == turn else { return }
                        // only now: an empty page would flash
                        page.view.isHidden = false
                        self.focus()
                    }
                }
            }
        }
    }

    @objc private func findOnPage(_ sender: Any?) { findOnPage(backwards: false) }
    private func findOnPage(backwards: Bool) {
        guard !pageFind.stringValue.isEmpty, let v = page?.view else { return }
        let c = WKFindConfiguration()
        c.backwards = backwards
        v.find(pageFind.stringValue, configuration: c) { if !$0.matchFound { NSSound.beep() } }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        pageFind.isHidden = true
        focus()
        return true
    }
    /// For NotepadDemo.
    var pageView: NotepadWebView? { page?.view }
    var pagePreview: NotepadPreview? { page }

    /// Opens files in tabs. `quiet`: what is not text is passed over (⌥⌘N on a mixed selection).
    func open(_ urls: [URL], quiet: Bool = false) {
        present()
        whenRestored { [weak self] in
            guard let self else { return }
            let turkish = AppSettings.speaksTurkish
            let group = DispatchGroup()
            var failed: [(URL, Error)] = []
            for u in urls {
                let path = Self.real(u)
                if let p = self.pages.first(where: { $0.url.map(Self.real) == path }) {
                    self.select(p)
                    continue
                }
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let r = Result { try notepadLoad(path: path, turkish: turkish) }
                    DispatchQueue.main.async {
                        defer { group.leave() }
                        switch r {
                        case .success(let f):
                            // the same file may have been asked for twice meanwhile
                            if let p = self.pages.first(where: { $0.url.map(Self.real) == path }) { return self.select(p) }
                            let p = NotepadPage()
                            p.url = u
                            p.fill(f)
                            p.colours.on = p.isJSON
                            // nothing to see on the page of an empty file: that one is for writing
                            p.preview = p.canPreview && !f.text.isEmpty
                            // an untouched empty note gives its place to the file
                            let blank = self.current.flatMap { $0.isEmptyNote ? $0 : nil }
                            self.add(p)
                            if let blank { self.remove(blank) }
                        case .failure(let e): failed.append((u, e))
                        }
                    }
                }
            }
            group.notify(queue: .main) {
                if self.pages.isEmpty { self.add(NotepadPage()) }
                self.focus()
                if !quiet && !failed.isEmpty { self.tell(failed) }
            }
        }
    }

    private static func real(_ u: URL) -> String { u.resolvingSymlinksInPath().path }

    private func tell(_ failed: [(URL, Error)]) {
        let a = NSAlert()
        a.messageText = failed.count == 1
            ? String(localized: "“\(failed[0].0.lastPathComponent)” can’t be opened in Notepad.")
            : String(localized: "Some files can’t be opened in Notepad.")
        a.informativeText = failed.prefix(8).map { u, e in
            failed.count == 1 ? Self.why(e) : "\(u.lastPathComponent): \(Self.why(e))"
        }.joined(separator: "\n")
        ask(a) { _ in }
    }

    static func why(_ e: Error) -> String {
        guard let e = e as? NotepadError else { return e.localizedDescription }
        switch e {
        case .NotText: return String(localized: "It is not a text file.")
        case .TooLarge(let limit): return String(localized: "It is larger than \(formatSize(bytes: limit)), the most Notepad opens.")
        case .ChangedOnDisk: return String(localized: "Another app has changed the file.")
        case .Unencodable(let c, let enc): return String(localized: "“\(c)” can’t be stored in \(enc).")
        case .BadJson(let m): return m
        case .Io(let m): return m
        }
    }

    // MARK: tabs

    private func add(_ p: NotepadPage, select: Bool = true) {
        p.text.delegate = self
        p.scroll.isHidden = true
        pages.append(p)
        root.addSubview(p.scroll, positioned: .below, relativeTo: bar)
        layoutParts()
        p.apply(zoom: zoom, wrap: wrap)
        if select { self.select(p) } else { refreshTabs() }
    }

    private func select(_ p: NotepadPage) {
        if let old = current, old !== p, old.preview { page?.place { old.previewPlace = $0 } }
        // a click on the tab already shown must not load its page again
        let same = current === p && !p.scroll.isHidden != p.preview
        current = p
        refreshTabs()
        if same { focus() } else { showCurrent() }
        planStatus()
        planKeep()
    }

    private func remove(_ p: NotepadPage) {
        guard let i = pages.firstIndex(where: { $0 === p }) else { return }
        pages.remove(at: i)
        p.scroll.removeFromSuperview()
        if current === p { current = nil }
        if current == nil, let next = pages[safe: min(i, pages.count - 1)] { select(next) } else { refreshTabs() }
        planKeep()
    }

    private func refreshTabs() {
        while tabViews.count < pages.count {
            let v = NotepadTabView()
            tabRow.addSubview(v)
            tabViews.append(v)
        }
        while tabViews.count > pages.count { tabViews.removeLast().removeFromSuperview() }
        for (v, p) in zip(tabViews, pages) {
            v.onSelect = { [weak self, weak p] in p.map { self?.select($0) } }
            v.onClose = { [weak self, weak p] in p.map { self?.close($0) } }
            v.show(p.title, path: p.url?.path, dirty: p.dirty, active: p === current)
        }
        window?.title = current?.title ?? String(localized: "Notepad")
        layoutParts()
        if let i = pages.firstIndex(where: { $0 === current }) { tabViews[i].scrollToVisible(tabViews[i].bounds) }
    }

    private func close(_ p: NotepadPage) {
        guard p.dirty, !(p.url == nil && p.text.textStorage!.length == 0) else { return closeNow(p) }
        select(p)
        let a = NSAlert()
        a.messageText = String(localized: "Save the changes to “\(p.title)”?")
        a.informativeText = String(localized: "The text of a closed tab is not kept.")
        a.addButton(withTitle: String(localized: "Save"))
        a.addButton(withTitle: String(localized: "Cancel"))
        let no = a.addButton(withTitle: String(localized: "Don’t Save"))
        no.keyEquivalent = "d"
        no.keyEquivalentModifierMask = .command
        ask(a) { [weak self] r in
            if r == .alertFirstButtonReturn { self?.save(p) { self?.closeNow(p) } }
            if r == .alertThirdButtonReturn { self?.closeNow(p) }
        }
    }

    /// The last tab takes the window with it, as in Windows' Notepad.
    private func closeNow(_ p: NotepadPage) {
        remove(p)
        if pages.isEmpty { window?.performClose(nil) }
    }

    private func ask(_ a: NSAlert, then: @escaping (NSApplication.ModalResponse) -> Void) {
        guard let window else { return }
        // one after the other: a sheet over a sheet would wait unseen
        if window.attachedSheet != nil { return DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.ask(a, then: then) } }
        a.beginSheetModal(for: window, completionHandler: then)
    }

    // MARK: saving

    private func save(_ p: NotepadPage, then: (() -> Void)? = nil) {
        guard let url = p.url else { return saveAs(p, then: then) }
        if p.loading { return }
        guard p.dirty else { then?(); return }
        if !p.exact {
            let a = NSAlert()
            a.alertStyle = .warning
            a.messageText = String(localized: "Saving will change parts of “\(p.title)” you did not edit.")
            a.informativeText = String(localized: "The file has bytes that are not valid \(p.format.encoding) text. Save As keeps the original as it is.")
            a.addButton(withTitle: String(localized: "Save As…"))
            a.addButton(withTitle: String(localized: "Cancel"))
            a.addButton(withTitle: String(localized: "Save Anyway"))
            ask(a) { [weak self] r in
                if r == .alertFirstButtonReturn { self?.saveAs(p, then: then) }
                if r == .alertThirdButtonReturn { self?.write(p, to: url, expected: p.stamp, then: then) }
            }
            return
        }
        write(p, to: url, expected: p.stamp, then: then)
    }

    private func saveAs(_ p: NotepadPage, then: (() -> Void)? = nil) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = p.url?.lastPathComponent ?? p.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + ".txt"
        panel.directoryURL = p.url?.deletingLastPathComponent() ?? folder
        panel.isExtensionHidden = false
        panel.beginSheetModal(for: window) { [weak self] r in
            guard r == .OK, let u = panel.url else { return }
            self?.write(p, to: u, expected: nil, then: then)
        }
    }

    /// The folder shown in the frontmost browser window, for the open and save panels.
    private var folder: URL? {
        let browsers = NSApp.orderedWindows.compactMap { $0.windowController as? BrowserWindowController }
        return browsers.first.flatMap { $0.current.isFileURL && $0.list.archiveIsNil ? $0.current : nil }
    }

    /// Writes in the background; the tab stays editable, and what is typed meanwhile stays unsaved.
    func write(_ p: NotepadPage, to url: URL, expected: String?, then: (() -> Void)? = nil) {
        guard !p.saving else { return }
        p.saving = true
        let text = String(p.text.string), format = p.format
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = Result { try notepadSave(path: url.path, text: text, format: format, expected: expected) }
            DispatchQueue.main.async {
                p.saving = false
                guard let self else { return }
                switch r {
                case .success(let stamp):
                    (p.url, p.stamp, p.saved, p.exact) = (url, stamp, text, true)
                    // Save As over a file open in another tab: one tab is enough
                    if let other = self.pages.first(where: { $0 !== p && $0.url.map(Self.real) == Self.real(url) && !$0.dirty }) { self.remove(other) }
                    // Save As may have made it another kind of file
                    p.colours.on = p.isJSON
                    if p.preview && !p.canPreview { p.preview = false; if self.current === p { self.showCurrent() } }
                    self.refreshView()
                    self.refreshTabs()
                    self.planStatus()
                    self.planKeep()
                    then?()
                case .failure(let e): self.saveFailed(p, url, e, then)
                }
            }
        }
    }

    private func saveFailed(_ p: NotepadPage, _ url: URL, _ e: Error, _ then: (() -> Void)?) {
        let a = NSAlert()
        a.alertStyle = .warning
        switch e as? NotepadError {
        case .ChangedOnDisk:
            a.messageText = String(localized: "“\(url.lastPathComponent)” was changed by another app.")
            a.informativeText = String(localized: "Saving now would replace those changes with the text in this tab.")
            a.addButton(withTitle: String(localized: "Save As…"))
            a.addButton(withTitle: String(localized: "Cancel"))
            a.addButton(withTitle: String(localized: "Replace"))
            ask(a) { [weak self] r in
                if r == .alertFirstButtonReturn { self?.saveAs(p, then: then) }
                if r == .alertThirdButtonReturn { self?.write(p, to: url, expected: nil, then: then) }
            }
        case .Unencodable:
            a.messageText = String(localized: "“\(url.lastPathComponent)” can’t hold all of this text.")
            a.informativeText = Self.why(e) + " " + String(localized: "Saving as UTF-8 keeps every character.")
            a.addButton(withTitle: String(localized: "Save as UTF-8"))
            a.addButton(withTitle: String(localized: "Cancel"))
            ask(a) { [weak self] r in
                guard r == .alertFirstButtonReturn else { return }
                p.format.encoding = "UTF-8"
                p.format.bom = false
                self?.write(p, to: url, expected: p.url == url ? p.stamp : nil, then: then)
            }
        default:
            a.messageText = String(localized: "“\(url.lastPathComponent)” could not be saved.")
            a.informativeText = Self.why(e)
            a.addButton(withTitle: String(localized: "Save As…"))
            a.addButton(withTitle: String(localized: "Cancel"))
            ask(a) { [weak self] r in if r == .alertFirstButtonReturn { self?.saveAs(p, then: then) } }
        }
    }

    /// Files another app has written since: tabs without changes of their own show the new text.
    private func followFiles() {
        let turkish = AppSettings.speaksTurkish
        for p in pages {
            guard let u = p.url, !p.loading, !p.saving, !p.dirty else { continue }
            let old = p.stamp
            DispatchQueue.global(qos: .utility).async {
                guard let now = notepadStamp(path: u.path), now != old, let f = try? notepadLoad(path: u.path, turkish: turkish) else { return }
                DispatchQueue.main.async {
                    guard p.stamp == old, !p.dirty, !p.saving else { return }
                    let at = p.text.selectedRange().location
                    p.fill(f)
                    p.text.setSelectedRange(NSRange(location: min(at, p.text.textStorage!.length), length: 0))
                    p.apply(zoom: self.zoom, wrap: self.wrap)
                    if p.preview && self.current === p {
                        self.page?.place { p.previewPlace = $0; if self.current === p && p.preview { self.render(p) } }
                    }
                    self.refreshTabs()
                    self.planStatus()
                }
            }
        }
    }

    // MARK: keeping the tabs

    private func whenRestored(_ then: @escaping () -> Void) {
        if restored { return then() }
        if waiting != nil { waiting!.append(then); return }
        waiting = [then]
        let file = keepFile, turkish = AppSettings.speaksTurkish
        keepQueue.async { [weak self] in
            let kept = notepadKept(file: file)
            DispatchQueue.main.async {
                guard let self else { return }
                var active: NotepadPage?
                for k in kept {
                    let p = NotepadPage()
                    p.url = k.path.map { URL(fileURLWithPath: $0) }
                    (p.format, p.stamp) = (k.format, k.stamp)
                    p.colours.on = p.isJSON
                    if let t = k.text {
                        p.put(t)
                        p.saved = p.url == nil ? "" : nil
                    } else if let path = k.path {
                        // on its own: a disk that does not answer holds up only its own tab
                        p.loading = true
                        p.text.isEditable = false
                        DispatchQueue.global(qos: .userInitiated).async {
                            let f = try? notepadLoad(path: path, turkish: turkish)
                            DispatchQueue.main.async {
                                guard let f else { p.loading = false; return self.pages.count == 1 ? self.replaceWithEmpty(p) : self.remove(p) }
                                p.fill(f)
                                p.preview = p.canPreview && !f.text.isEmpty
                                p.apply(zoom: self.zoom, wrap: self.wrap)
                                if self.current === p { self.showCurrent() }
                                self.refreshTabs()
                                self.planStatus()
                            }
                        }
                    } else { continue }
                    self.add(p, select: false)
                    if k.active { active = p }
                }
                self.restored = true
                if let p = active ?? self.pages.last { self.select(p) }
                let w = self.waiting ?? []
                self.waiting = nil
                w.forEach { $0() }
            }
        }
    }

    private func replaceWithEmpty(_ p: NotepadPage) {
        add(NotepadPage())
        remove(p)
    }

    /// About a second after a change, also while typing goes on.
    private func planKeep() {
        guard restored, !keepPlanned else { return }
        keepPlanned = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.keepPlanned = false
            self?.keepNow(wait: false)
        }
    }

    private func keepNow(wait: Bool) {
        guard restored else { return }
        let tabs = pages.filter { !$0.isEmptyNote }.map { p in
            NotepadTab(path: p.url?.path, text: p.dirty ? String(p.text.string) : nil, format: p.format, stamp: p.stamp, active: p === current)
        }
        let file = keepFile
        let work: @Sendable () -> Void = {
            do { try notepadKeep(file: file, tabs: tabs) } catch { NSLog("notepad: the tabs could not be kept: %@", "\(error)") }
        }
        if wait { keepQueue.sync(execute: work) } else { keepQueue.async(execute: work) }
    }

    // MARK: window

    /// Closing asks nothing: the tabs come back, unsaved text too.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        keepNow(wait: false)
        return true
    }
    func windowDidBecomeKey(_ notification: Notification) { followFiles() }
    func windowDidEnterFullScreen(_ notification: Notification) { layoutParts() }
    func windowDidExitFullScreen(_ notification: Notification) { layoutParts() }

    // MARK: text

    func undoManager(for view: NSTextView) -> UndoManager? { pages.first { $0.text === view }?.undo }

    func textDidChange(_ notification: Notification) {
        guard let p = current else { return }
        let i = pages.firstIndex { $0 === p } ?? 0
        let title = p.title, dirty = p.dirty
        // only this tab: laying the strip out again on every key would be waste
        if let v = tabViews[safe: i] {
            v.show(title, path: p.url?.path, dirty: dirty, active: true)
            v.needsDisplay = true
        }
        window?.title = title
        p.colours.changed()
        planStatus()
        planKeep()
    }

    func textViewDidChangeSelection(_ notification: Notification) { planStatus() }

    private func planStatus() {
        guard !statusPlanned else { return }
        statusPlanned = true
        // big texts are counted less often, so that typing never waits for it
        let big = (current?.text.textStorage!.length ?? 0) > 500_000
        DispatchQueue.main.asyncAfter(deadline: .now() + (big ? 0.5 : 0.03)) { [weak self] in
            self?.statusPlanned = false
            self?.updateStatus()
        }
    }

    /// Line and column, both from 1. \r\n is one line end.
    static func position(in s: NSString, at loc: Int) -> (line: Int, column: Int) {
        var line = 1, start = 0, i = 0, last: unichar = 0
        var buf = [unichar](repeating: 0, count: 16384)
        while i < loc {
            let n = min(buf.count, loc - i)
            s.getCharacters(&buf, range: NSRange(location: i, length: n))
            for k in 0..<n {
                let c = buf[k]
                if c == 13 || (c == 10 && last != 13) { line += 1 }
                if c == 13 || c == 10 { start = i + k + 1 }
                last = c
            }
            i += n
        }
        return (line, loc - start + 1)
    }

    private func updateStatus() {
        guard let p = current else { return }
        let s = p.text.textStorage!.string as NSString, sel = p.text.selectedRange()
        let at = Self.position(in: s, at: min(sel.location, s.length))
        place.stringValue = String(localized: "Ln \(String(at.line)), Col \(String(at.column))")
        func chars(_ r: NSRange) -> String { (r.length < 200_000 ? s.substring(with: r).count : r.length).formatted() }
        let all = chars(NSRange(location: 0, length: s.length))
        count.stringValue = sel.length > 0 ? String(localized: "\(chars(sel)) of \(all) characters") : String(localized: "\(all) characters")
        zoomLabel.stringValue = "\(zoom)%"
        ending.stringValue = switch p.format.ending {
        case .lf: "Unix (LF)"
        case .crlf: "Windows (CRLF)"
        case .cr: "Macintosh (CR)"
        case .mixed: String(localized: "Mixed line endings")
        }
        if p.colours.on && p.colours.tooLarge { ending.stringValue = String(localized: "Too large to colour") + "   " + ending.stringValue }
        encoding.stringValue = p.format.encoding + (p.format.bom && p.format.encoding == "UTF-8" ? " BOM" : "")
        layoutStatus()
    }

    /// For NotepadDemo: tabs that can really be seen, not only made.
    var tabsInSight: Int { tabViews.count { $0.visibleRect.height > 20 && $0.visibleRect.width > 20 } }

    var statusText: String { [place, count, zoomLabel, ending, encoding].map(\.stringValue).joined(separator: " | ") }

    private func applyLook() {
        for p in pages { p.apply(zoom: zoom, wrap: wrap) }
        page?.view.pageZoom = CGFloat(zoom) / 100
        planStatus()
    }

    // MARK: commands

    private func key(_ k: String, _ m: NSEvent.ModifierFlags) -> Bool {
        switch (k, m) {
        case ("s", .command): current.map { save($0) }
        case ("s", [.command, .shift]): current.map { saveAs($0) }
        case ("o", .command): openPanel()
        case ("g", .command): find(.nextMatch)
        case ("g", [.command, .shift]): find(.previousMatch)
        case ("0", .command): zoom = 100
        case ("v", [.command, .shift]):
            guard let p = current, p.preview || p.canPreview else { return false }
            setPreview(!p.preview)
        case ("w", [.command, .shift]): window?.performClose(nil)
        default: return false
        }
        return true
    }

    // The menu bar's own items, by the names the browser window has for them: they reach this window
    // when it is in front, with the shortcuts chosen in Settings. The ones for files are not here, so
    // they are off, and ⌘⌫, ⌘D or ⌘↓ go to the text and never to a file selected behind it.
    @objc func newTab(_ sender: Any?) {
        whenRestored { [weak self] in
            guard let self else { return }
            if let p = self.pages.first(where: \.isEmptyNote) { self.select(p) } else { self.add(NotepadPage()) }
        }
    }
    @objc func closeTab(_ sender: Any?) { current.map { close($0) } }
    @objc func focusSearch(_ sender: Any?) {
        if current?.preview == true {
            pageFind.isHidden = false
            window?.makeFirstResponder(pageFind)
            return
        }
        find(.showReplaceInterface)
        // AppKit puts the keyboard in Replace: what to look for comes first
        func field(_ v: NSView?) -> NSSearchField? { (v as? NSSearchField) ?? v?.subviews.lazy.compactMap(field).first }
        if let f = field(current?.scroll.findBarView) { window?.makeFirstResponder(f) }
    }
    @objc func zoomIn(_ sender: Any?) { zoom += 10 }
    @objc func zoomOut(_ sender: Any?) { zoom -= 10 }
    @objc func selectNextTab(_ sender: Any?) { step(1) }
    @objc func selectPreviousTab(_ sender: Any?) { step(-1) }
    @objc func selectTabByNumber(_ sender: NSMenuItem) {
        if let p = sender.tag == 9 ? pages.last : pages[safe: sender.tag - 1] { select(p) }
    }
    @objc func openSettings(_ sender: Any?) {
        let w = AppDelegate.shared.frontController ?? AppDelegate.shared.openWindow(at: BrowserTab.homeURL)
        w.window?.makeKeyAndOrderFront(nil)
        w.openSettings(sender)
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)): pages.count > 1
        default: true
        }
    }

    private func step(_ d: Int) {
        guard let i = pages.firstIndex(where: { $0 === current }) else { return }
        select(pages[(i + d + pages.count) % pages.count])
    }

    private func find(_ a: NSTextFinder.Action) {
        if current?.preview == true { return findOnPage(backwards: a == .previousMatch) }
        guard let t = current?.text else { return }
        let i = NSMenuItem()
        i.tag = a.rawValue
        t.performTextFinderAction(i)
    }

    private func openPanel() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = current?.url?.deletingLastPathComponent() ?? folder
        panel.beginSheetModal(for: window) { [weak self] r in if r == .OK { self?.open(panel.urls) } }
    }

    /// Edit › Format JSON: one edit, so one ⌘Z takes it back.
    func formatJSON() {
        guard let p = current, !p.loading else { return }
        let old = String(p.text.string)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = Result { try notepadFormatJson(text: old) }
            DispatchQueue.main.async {
                switch r {
                case .success(let new):
                    // typed on meanwhile: that text was not the one put in order
                    guard new != old, p.text.string == old else { return }
                    let all = NSRange(location: 0, length: p.text.textStorage!.length)
                    guard p.text.shouldChangeText(in: all, replacementString: new) else { return }
                    p.text.textStorage!.replaceCharacters(in: all, with: new)
                    p.text.didChangeText()
                    p.text.setSelectedRange(NSRange(location: 0, length: 0))
                case .failure(let e):
                    let a = NSAlert()
                    a.messageText = String(localized: "This is not valid JSON.")
                    a.informativeText = Self.why(e)
                    self?.ask(a) { _ in }
                }
            }
        }
    }

    @objc private func menuPressed(_ b: NSButton) {
        let m = menu(b.tag)
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
    }

    func menu(_ which: Int) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        func send(_ s: String) -> () -> Void { { [weak self] in _ = self?.current.map { NSApp.sendAction(Selector((s)), to: $0.preview ? nil : $0.text, from: nil) } } }
        func add(_ i: NSMenuItem) { m.addItem(i) }
        guard let p = current else { return m }
        // on the page there is nothing to edit; what is hidden behind it must not change unseen
        let edit = !p.preview
        let sel = p.text.selectedRange().length > 0
        switch which {
        case 0:
            add(NotepadMenuItem(String(localized: "New tab"), "t") { [weak self] in self?.newTab(nil) })
            add(NotepadMenuItem(String(localized: "Open…"), "o") { [weak self] in self?.openPanel() })
            add(.separator())
            add(NotepadMenuItem(String(localized: "Save"), "s") { [weak self] in self?.save(p) })
            add(NotepadMenuItem(String(localized: "Save As…"), "s", [.command, .shift]) { [weak self] in self?.saveAs(p) })
            add(.separator())
            add(NotepadMenuItem(String(localized: "Close tab"), "w") { [weak self] in self?.close(p) })
            add(NotepadMenuItem(String(localized: "Close window"), "w", [.command, .shift]) { [weak self] in self?.window?.performClose(nil) })
        case 1:
            add(NotepadMenuItem(String(localized: "Undo"), "z", enabled: edit && p.undo.canUndo) { p.undo.undo() })
            add(NotepadMenuItem(String(localized: "Redo"), "z", [.command, .shift], enabled: edit && p.undo.canRedo) { p.undo.redo() })
            add(.separator())
            add(NotepadMenuItem(String(localized: "Cut"), "x", enabled: edit && sel, send("cut:")))
            add(NotepadMenuItem(String(localized: "Copy"), "c", enabled: !edit || sel, send("copy:")))
            add(NotepadMenuItem(String(localized: "Paste"), "v", .command, enabled: edit, send("paste:")))
            add(NotepadMenuItem(String(localized: "Select All"), "a", .command, send("selectAll:")))
            add(.separator())
            add(NotepadMenuItem(String(localized: "Find and replace"), "f") { [weak self] in self?.focusSearch(nil) })
            add(NotepadMenuItem(String(localized: "Find next"), "g") { [weak self] in self?.find(.nextMatch) })
            add(NotepadMenuItem(String(localized: "Find previous"), "g", [.command, .shift]) { [weak self] in self?.find(.previousMatch) })
            add(.separator())
            add(NotepadMenuItem(String(localized: "Format JSON"), enabled: edit) { [weak self] in self?.formatJSON() })
        default:
            add(NotepadMenuItem(String(localized: "Zoom In"), "+") { [weak self] in self?.zoomIn(nil) })
            add(NotepadMenuItem(String(localized: "Zoom Out"), "-") { [weak self] in self?.zoomOut(nil) })
            add(NotepadMenuItem(String(localized: "Actual Size"), "0") { [weak self] in self?.zoom = 100 })
            add(.separator())
            if p.canPreview || p.preview {
                add(NotepadMenuItem(String(localized: "Preview"), "v", [.command, .shift], on: p.preview) { [weak self] in self?.setPreview(!p.preview) })
            }
            add(NotepadMenuItem(String(localized: "Word wrap"), on: wrap) { [weak self] in self?.wrap.toggle() })
            add(NotepadMenuItem(String(localized: "Status bar"), on: statusShown) { [weak self] in self?.statusShown.toggle() })
        }
        return m
    }

    // MARK: which files

    static func files(on pb: NSPasteboard) -> [URL] {
        (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    /// Worth trying, by its name alone: not a folder and not a kind known to be something else.
    static func mayBeText(_ u: URL) -> Bool {
        if u.hasDirectoryPath { return false }
        if isText(u) { return true }
        guard let t = UTType(filenameExtension: u.pathExtension) else { return true }
        let other: [UTType] = [.image, .audiovisualContent, .archive, .pdf, .font, .executable, .bundle, .diskImage, .spreadsheet, .presentation, .database]
        return !other.contains { t.conforms(to: $0) } && !["doc", "docx", "pages", "odt", "epub"].contains(u.pathExtension.lowercased())
    }

    /// Plain text, by its name: what a double click may open here. Web pages, drawings and RTF are
    /// text as well, but are meant to be seen in their own apps.
    static func isText(_ u: URL) -> Bool {
        let ext = u.pathExtension.lowercased()
        if ["html", "htm", "xhtml", "svg", "rtf", "webarchive"].contains(ext) { return false }
        // names macOS does not know, or takes for something else (.ts is a video to it)
        let more: Set = [
            "ts", "tsx", "jsx", "mts", "cts", "json", "jsonl", "ndjson", "json5", "yaml", "yml", "toml", "ini", "cfg", "conf", "env", "properties",
            "md", "markdown", "log", "csv", "tsv", "sql", "rs", "go", "kt", "lua", "zig", "vue", "svelte", "gradle", "tf", "lock", "diff", "patch", "srt", "vtt", "plist",
        ]
        return more.contains(ext) || UTType(filenameExtension: ext)?.conforms(to: .text) == true
    }
}

/// The window's content: lays its parts out by hand and takes files dropped outside the text.
private final class NotepadRoot: FlippedView {
    private let inner: NSView
    private let onLayout: () -> Void
    init(_ inner: NSView, _ onLayout: @escaping () -> Void) {
        self.inner = inner
        self.onLayout = onLayout
        super.init(frame: .zero)
        addSubview(inner)
        registerForDraggedTypes([.fileURL])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        inner.frame = bounds
        onLayout()
    }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let f = Notepad.files(on: sender.draggingPasteboard)
        if !f.isEmpty { Notepad.shared.open(f) }
        return !f.isEmpty
    }
}
