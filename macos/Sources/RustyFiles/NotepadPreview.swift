import AppKit
import UniformTypeIdentifiers
@preconcurrency import WebKit

// rusty-deep: how the notepad shows JSON (VS Code's colours, while it is edited) and Markdown (as
// GitHub shows it, beside the text). What is what is read in Rust: crates/rf-mac/src/notepad_view.rs.

// MARK: - JSON colours

/// Colours the JSON in one tab. The colours are the layout manager's temporary attributes: they are
/// drawn, but they are not in the text, so they are never saved, copied, undone or counted as a change.
@MainActor
final class NotepadColouring {
    /// UTF-16 units. A larger text stays plain: reading it again at each pause in typing is felt.
    static let limit = 5_000_000
    private weak var text: NSTextView?
    private var tokens = Data()
    /// Goes up with each change of the text; tokens of an older one are not drawn.
    private var version = 0
    private var tokensVersion = -1
    private var painted = NSRange(location: 0, length: 0)
    private var planned = false, reading = false
    private(set) var tooLarge = false
    var on = false { didSet { if on != oldValue { on ? changed() : clear() } } }

    /// VS Code's default themes, "Dark 2026" and "Light 2026" (microsoft/vscode, extensions/theme-defaults,
    /// December 2026) with the older themes they build on, by the kinds of notepad_view.rs.
    private static let colours: [NSColor] = [
        pair(0x116329, 0x7EE787),  // key: support.type.property-name.json
        pair(0x0A3069, 0xA5D6FF),  // string
        pair(0x098658, 0xB5CEA8),  // constant.numeric
        pair(0x0000FF, 0x569CD6),  // constant.language
        pair(0xEE0000, 0xD7BA7D),  // constant.character.escape
        pair(0x82071E, 0xFFA198),  // invalid.illegal
        pair(0x6E7781, 0x8B949E),  // comment
        pair(0x0431FA, 0xFFD700),  // editorBracketHighlight.foreground1…3
        pair(0x319331, 0xDA70D6),
        pair(0x7B3814, 0x179FFF),
    ]
    private static func pair(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? Palette.hex(dark) : Palette.hex(light) }
    }

    init(_ text: NSTextView, in scroll: NSScrollView) {
        self.text = text
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    @objc private func scrolled() { paint() }

    /// The text is another one. Until it is read, the old colours move along with their letters.
    func changed() {
        version += 1
        guard on, !planned else { return }
        planned = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            self?.planned = false
            self?.read()
        }
    }

    private func read() {
        guard on, !reading, let storage = text?.textStorage else { return }
        tooLarge = storage.length > Self.limit
        if tooLarge { return clear() }
        reading = true
        let mine = version
        // a copy: the text goes on changing under the reader
        nonisolated(unsafe) let copy = (storage.string as NSString).copy() as! NSString
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let t = notepadJsonTokens(text: copy as String)
            DispatchQueue.main.async {
                guard let self else { return }
                self.reading = false
                guard mine == self.version else { return self.read() }
                (self.tokens, self.tokensVersion) = (t, mine)
                self.painted = NSRange(location: 0, length: 0)
                self.paint()
            }
        }
    }

    private func clear() {
        tokens = Data()
        painted = NSRange(location: 0, length: 0)
        guard let text, let length = text.textStorage?.length else { return }
        text.layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: length))
    }

    /// The characters in sight, and some more on both sides, so that scrolling a little costs nothing.
    private func inSight(_ text: NSTextView, _ layout: NSLayoutManager, _ length: Int) -> NSRange {
        let seen = text.visibleRect.offsetBy(dx: -text.textContainerOrigin.x, dy: -text.textContainerOrigin.y)
        var r = layout.characterRange(forGlyphRange: layout.glyphRange(forBoundingRect: seen, in: text.textContainer!), actualGlyphRange: nil)
        if r.length > 50_000 {
            // lines far wider than the window, without word wrap: only the part of them in sight
            let a = text.characterIndexForInsertion(at: NSPoint(x: text.visibleRect.minX, y: text.visibleRect.minY + 1))
            let b = text.characterIndexForInsertion(at: NSPoint(x: text.visibleRect.maxX, y: text.visibleRect.maxY - 1))
            r = NSRange(location: min(a, b), length: min(abs(b - a), 50_000))
        }
        return r
    }

    private func paint() {
        guard on, tokensVersion == version, let text, !text.isHiddenOrHasHiddenAncestor, let layout = text.layoutManager, let length = text.textStorage?.length, length > 0 else { return }
        let seen = inSight(text, layout, length)
        if painted.length > 0, painted.location <= seen.location, NSMaxRange(painted) >= NSMaxRange(seen) { return }
        let from = max(seen.location - 4000, 0), to = min(NSMaxRange(seen) + 4000, length)
        painted = NSRange(location: from, length: to - from)
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: painted)
        tokens.withUnsafeBytes { raw in
            func word(_ i: Int) -> Int { Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt32.self))) }
            let n = raw.count / 8
            // the first token that ends after `from`
            var low = 0, high = n
            while low < high {
                let mid = (low + high) / 2
                if word(mid * 8) + word(mid * 8 + 4) >> 8 <= from { low = mid + 1 } else { high = mid }
            }
            while low < n {
                let start = word(low * 8), info = word(low * 8 + 4)
                if start >= to { break }
                let a = max(start, from), b = min(start + info >> 8, to)
                if b > a, info & 0xFF < Self.colours.count {
                    layout.addTemporaryAttribute(.foregroundColor, value: Self.colours[info & 0xFF], forCharacterRange: NSRange(location: a, length: b - a))
                }
                low += 1
            }
        }
    }

    /// The tab came into sight, or its lines moved.
    func shown() {
        painted = NSRange(location: 0, length: 0)
        paint()
    }

    /// For NotepadDemo: which of `colours` a character has.
    func kind(at i: Int) -> Int? {
        let c = text?.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: i, effectiveRange: nil) as? NSColor
        return Self.colours.firstIndex { $0 === c }
    }
}

// MARK: - the Markdown page

/// Files dropped on the page open in tabs, as on the text.
final class NotepadWebView: WKWebView {
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { Notepad.files(on: sender.draggingPasteboard).isEmpty ? [] : .copy }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let f = Notepad.files(on: sender.draggingPasteboard)
        if !f.isEmpty { Notepad.shared.open(f) }
        return !f.isEmpty
    }
    /// WebKit would ask the page about every shortcut first and pass it on later. This page has no use
    /// for them: they go straight to the window and the menu bar.
    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }
    /// Only what works here: no reloading, downloading or new windows.
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        let keep = ["Copy", "LookUp", "Search", "Translate", "Share", "Speech"]
        for i in menu.items where !i.isSeparatorItem && !keep.contains(where: { i.identifier?.rawValue.contains($0) == true }) { menu.removeItem(i) }
        super.willOpenMenu(menu, with: event)
    }
}

/// One web view for the window, made for the first Markdown file. The page has no scripts and the
/// view runs none; nothing comes from the network, and the only address it can read is
/// `deepfiles-note:`, answered below with pictures from the file's own folder.
@MainActor
final class NotepadPreview: NSObject, WKNavigationDelegate, WKURLSchemeHandler {
    private static let scheme = "deepfiles-note"
    private(set) var view: NotepadWebView!
    /// The page being shown is for this folder.
    private var folder = URL(fileURLWithPath: "/")
    private var base = URL(string: "deepfiles-note://file/")!
    private var expected = false
    private var ready: (() -> Void)?
    private var running = Set<ObjectIdentifier>()
    var onOpen: ((URL) -> Void)?
    var onCrash: (() -> Void)?

    override init() {
        super.init()
        let c = WKWebViewConfiguration()
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        c.websiteDataStore = .nonPersistent()
        c.setURLSchemeHandler(self, forURLScheme: Self.scheme)
        view = NotepadWebView(frame: .zero, configuration: c)
        view.navigationDelegate = self
        view.allowsLinkPreview = false
        view.allowsBackForwardNavigationGestures = false
        view.setAccessibilityLabel(String(localized: "Preview"))
    }

    func load(_ html: String, folder: URL, then: @escaping () -> Void) {
        self.folder = folder.resolvingSymlinksInPath()
        // the folder's own path in the address, so that "../" in a link means what it says
        var u = URLComponents()
        (u.scheme, u.host, u.path) = (Self.scheme, "file", self.folder.path == "/" ? "/" : self.folder.path + "/")
        base = u.url!
        expected = true
        ready = then
        view.loadHTMLString(html, baseURL: base)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready?()
        ready = nil
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onCrash?() }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let u = action.request.url else { return decisionHandler(.cancel) }
        // only the page given to `load`, once each time
        if action.navigationType == .other, expected, u == base, action.targetFrame?.isMainFrame == true {
            expected = false
            return decisionHandler(.allow)
        }
        if action.navigationType == .linkActivated {
            var bare = URLComponents(url: u, resolvingAgainstBaseURL: true)
            bare?.fragment = nil
            // a heading on this page
            if u.fragment != nil, bare?.url == base { return decisionHandler(.allow) }
            follow(u)
        }
        decisionHandler(.cancel)
    }

    /// A link was clicked: the web and mail in the user's apps, files beside this one in tabs.
    private func follow(_ u: URL) {
        switch u.scheme?.lowercased() {
        case "http", "https", "mailto": NSWorkspace.shared.open(u)
        case Self.scheme:
            let file = URL(fileURLWithPath: u.path)
            if u != base, Notepad.mayBeText(file) { onOpen?(file) } else { NSSound.beep() }
        default: NSSound.beep()
        }
    }

    // MARK: pictures

    /// The picture file an address stands for: in the page's folder or below it, links followed.
    nonisolated static func picture(_ u: URL, in folder: URL) -> URL? {
        let file = URL(fileURLWithPath: u.path).resolvingSymlinksInPath().standardizedFileURL
        let root = folder.resolvingSymlinksInPath().standardizedFileURL.path
        guard file.path.hasPrefix(root == "/" ? "/" : root + "/"), UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true else { return nil }
        return file
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let id = ObjectIdentifier(task), folder = folder
        running.insert(id)
        let url = task.request.url
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var found: (Data, String)?
            if let url, let f = Self.picture(url, in: folder), let v = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                v.isRegularFile == true, v.fileSize ?? 0 <= 50_000_000, let d = try? Data(contentsOf: f) {
                found = (d, UTType(filenameExtension: f.pathExtension)?.preferredMIMEType ?? "application/octet-stream")
            }
            DispatchQueue.main.async {
                // a task that was stopped must not be answered
                guard let self, self.running.remove(id) != nil else { return }
                guard let url, let (d, type) = found else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
                task.didReceive(URLResponse(url: url, mimeType: type, expectedContentLength: d.count, textEncodingName: nil))
                task.didReceive(d)
                task.didFinish()
            }
        }
    }
    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { running.remove(ObjectIdentifier(task)) }

    // MARK: place on the page

    /// How far down the page is, 0 to 1. (The app may ask the page; the page itself runs nothing.)
    func place(_ then: @escaping (Double) -> Void) {
        view.evaluateJavaScript("(()=>{const e=document.scrollingElement,h=e.scrollHeight-innerHeight;return h>0?e.scrollTop/h:0})()") { v, _ in
            then((v as? NSNumber)?.doubleValue ?? 0)
        }
    }
    func go(to place: Double, then: @escaping () -> Void) {
        view.evaluateJavaScript("(()=>{const e=document.scrollingElement;e.scrollTop=\(place)*(e.scrollHeight-innerHeight);return 0})()") { _, _ in then() }
    }
}
