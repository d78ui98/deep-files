import AppKit

/// Development aid (RF_DEMO_NOTEPAD, rusty-deep): the notepad driven with real key events in a
/// scratch folder; prints PASS or FAIL lines and quits. Needs RF_NOTEPAD_DIR, so that the user's
/// own tabs are never touched.
/// "views": JSON colours and the Markdown page. RF_DEMO_NOTEPAD_SERVER: a server that no page may reach.
/// "speed": how long the window and big files take. "type": types, then waits to be killed.
/// "back": prints what the killed run had typed.
@MainActor
enum NotepadDemo {
    private static var failures = 0
    private static func say(_ s: String) { FileHandle.standardOutput.write(Data((s + "\n").utf8)) }
    private static func check(_ ok: Bool, _ what: String) {
        say((ok ? "PASS " : "FAIL ") + what)
        if !ok { failures += 1 }
    }
    private static var pad: Notepad { .shared }
    private static var text: String { pad.current?.text.string ?? "" }

    /// AppKit's order for a key in the key window, by hand (see BrowserWindowController.demoKeys).
    private static func key(_ chars: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = [], in w: NSWindow?) {
        guard let w, let e = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
            context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
        if mods.contains(.command) {
            if w.performKeyEquivalent(with: e) { return }
            if NSApp.mainMenu?.performKeyEquivalent(with: e) == true { return }
        }
        w.sendEvent(e)
    }
    private static func pause(_ s: Double = 0.4) async { try? await Task.sleep(for: .seconds(s)) }
    private static func until(_ s: Double = 5, _ ok: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(s)
        while Date() < end { if ok() { return true }; await pause(0.02) }
        return ok()
    }
    private static func type(_ s: String) { pad.current?.text.insertText(s, replacementRange: NSRange(location: NSNotFound, length: 0)) }
    private static func picture(_ path: String) {
        guard let v = pad.window?.contentView?.superview, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    static func run(_ what: String) {
        let env = ProcessInfo.processInfo.environment
        guard env["RF_NOTEPAD_DIR"] != nil else { say("FAIL RF_NOTEPAD_DIR is not set"); exit(1) }
        Task { @MainActor in
            switch what {
            case "speed": await speed()
            case "views": await views(pictures: env["RF_DEMO_NOTEPAD_PICTURES"], server: env["RF_DEMO_NOTEPAD_SERVER"] ?? "http://127.0.0.1:9")
            case "type":
                pad.show()
                _ = await until { pad.current != nil }
                type("typed and never saved ş 😀")
                say("typed")
                return
            case "back":
                pad.show()
                _ = await until { pad.current != nil }
                check(text == "typed and never saved ş 😀", "the text of a killed run is back: \(text)")
            default: await all(pictures: env["RF_DEMO_NOTEPAD_PICTURES"])
            }
            say(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
            exit(failures == 0 ? 0 : 1)
        }
    }

    private static func all(pictures: String?) async {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("rf-notepad-demo-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let note = dir.appendingPathComponent("a.txt"), json = dir.appendingPathComponent("b.json"), png = dir.appendingPathComponent("c.png")
        try? Data("one\r\ntwo\r\n".utf8).write(to: note)
        try? Data(#"{"b":1,"a":[1,2]}"#.utf8).write(to: json)
        try? Data([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0]).write(to: png)

        guard let browser = AppDelegate.shared.controllers.first else { return check(false, "a browser window") }
        browser.navigate(to: dir)
        _ = await until { browser.list.folder != nil && browser.current.path == dir.path }
        await pause(0.8)
        browser.list.focus()
        browser.list.onReload?(["a.txt"], false)
        check(await until { browser.list.selectedURLs.map(\.lastPathComponent) == ["a.txt"] }, "a.txt is selected in the folder view")

        // all of this means something only in the active app: start it with `open`, not from a shell
        browser.window?.makeKeyAndOrderFront(nil)
        guard await until(5, { NSApp.isActive && browser.window?.isKeyWindow == true }) else { return check(false, "the app is active") }
        check(NSApp.target(forAction: Selector(("moveToTrash:")), to: nil, from: nil) is BrowserWindowController, "in the folder window, moveToTrash: is for files")
        key("n", 45, [.command, .option], in: browser.window)
        check(await until { pad.current?.url?.lastPathComponent == "a.txt" }, "⌥⌘N opens the selected file")
        await pause()
        check(text == "one\ntwo\n" && pad.statusText.contains("Windows (CRLF)"), "its line endings are shown: \(pad.statusText)")
        check(pad.window?.firstResponder === pad.current?.text, "the keyboard is in the text")

        // every shortcut of the menu bar that could act on a.txt, still selected behind the notepad
        let w = pad.window
        pad.current?.text.setSelectedRange(NSRange(location: 7, length: 0))
        key("\u{7F}", 51, .command, in: w)
        await pause()
        check(text == "one\n\n" && fm.fileExists(atPath: note.path), "⌘⌫ deletes to the start of the line, and the file stays")
        let fileCommands = ["moveToTrash:", "duplicate:", "rename:", "newFolder:", "addToShelf:", "openSelection:", "goUp:", "moveToOtherPane:", "showProperties:", "goBack:", "toggleQuickLook:"]
        for s in fileCommands {
            let t = NSApp.target(forAction: Selector((s)), to: nil, from: nil)
            check(!(t is BrowserWindowController), "\(s) does not reach the folder view (\(t.map { String(describing: Swift.type(of: $0)) } ?? "nobody"))")
        }
        key("d", 2, .command, in: w)
        key(String(UnicodeScalar(NSF2FunctionKey)!), 120, in: w)
        await pause(0.8)
        check((try? fm.contentsOfDirectory(atPath: dir.path).sorted()) == ["a.txt", "b.json", "c.png"], "⌘D and F2 leave the folder as it was")
        key("z", 6, .command, in: w)
        check(await until { text == "one\ntwo\n" }, "⌘Z undoes in the text")

        // a pasteboard of its own: the user's clipboard is never touched
        let pb = NSPasteboard(name: .init("deepfiles.notepad.demo"))
        pb.clearContents()
        pb.writeObjects([NSAttributedString(string: "“pasted” - text", attributes: [.font: NSFont.boldSystemFont(ofSize: 40), .foregroundColor: NSColor.red])])
        for s in ["paste:", "copy:", "cut:"] {
            check(NSApp.target(forAction: Selector((s)), to: nil, from: nil) as? NSTextView === pad.current?.text, "\(s) goes to the text")
        }
        pad.current?.text.setSelectedRange(NSRange(location: 8, length: 0))
        _ = pad.current?.text.readSelection(from: pb)
        await pause()
        check(text == "one\ntwo\n“pasted” - text", "pasting rich text brings the text")
        var plain = true
        pad.current?.text.textStorage?.enumerateAttributes(in: NSRange(location: 0, length: pad.current?.text.textStorage?.length ?? 0)) { a, _, _ in
            if (a[.font] as? NSFont)?.pointSize ?? 0 > 30 || a[.foregroundColor] as? NSColor == .red { plain = false }
        }
        check(plain, "and not its look")
        key("a", 0, .command, in: w)
        check(pad.current?.text.selectedRange().length == (text as NSString).length, "⌘A selects all of it")
        pad.current?.text.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        pb.releaseGlobally()

        check(pad.current?.dirty == true && (try? Data(contentsOf: note)) == Data("one\r\ntwo\r\n".utf8), "the file is untouched before saving")
        key("s", 1, .command, in: w)
        check(await until { pad.current?.dirty == false }, "⌘S saves")
        check((try? Data(contentsOf: note)) == Data("one\r\ntwo\r\n“pasted” - text".utf8), "and keeps the file's line endings")

        type("mine")
        try? Data("theirs".utf8).write(to: note)
        key("s", 1, .command, in: w)
        check(await until { w?.attachedSheet != nil }, "a file changed by another app is asked about")
        check((try? String(contentsOf: note, encoding: .utf8)) == "theirs", "and is not written over")
        if let s = w?.attachedSheet { w?.endSheet(s, returnCode: .alertSecondButtonReturn) }
        await pause()

        pad.open([json, png])
        check(await until { w?.attachedSheet != nil }, "a picture is refused with a message")
        if let s = w?.attachedSheet { w?.endSheet(s, returnCode: .alertFirstButtonReturn) }
        await pause()
        check(pad.pages.count == 2 && pad.current?.url == json, "and the JSON file opened beside it")
        pad.formatJSON()
        check(await until { text == "{\n  \"b\": 1,\n  \"a\": [\n    1,\n    2\n  ]\n}" }, "Format JSON")
        if let pictures { await pause(); picture(pictures + "/json.png") }
        key("z", 6, .command, in: w)
        check(await until { text == #"{"b":1,"a":[1,2]}"# && pad.current?.dirty == false }, "one ⌘Z takes it back, and the tab is clean again")

        key("t", 17, .command, in: w)
        check(await until { pad.pages.count == 3 && text.isEmpty }, "⌘T opens an empty note")
        check(browser.tabAddresses.count == 1, "and no tab in the folder window")
        type("Ideas for the notepad\n\n- open with one shortcut\n- paste without the formatting\n- keep my text if I forget to save\n")
        key("f", 3, .command, in: w)
        await pause(0.6)
        check(pad.current?.scroll.isFindBarVisible == true, "⌘F opens find and replace")
        check(((w?.firstResponder as? NSTextView)?.delegate as? NSView) is NSSearchField, "with the keyboard in Find")
        check(pad.tabsInSight == 3, "the three tabs are in sight")
        if let pictures { picture(pictures + "/find.png") }
        pad.current?.scroll.isFindBarVisible = false
        w?.makeFirstResponder(pad.current?.text)
        if let pictures {
            await pause()
            picture(pictures + "/light.png")
            w?.appearance = NSAppearance(named: .darkAqua)
            await pause()
            picture(pictures + "/dark.png")
            w?.appearance = nil
        }
        key("w", 13, .command, in: w)
        check(await until { w?.attachedSheet != nil }, "⌘W on an unsaved note asks")
        if let s = w?.attachedSheet { w?.endSheet(s, returnCode: .alertSecondButtonReturn) }
        await pause()
        key("W", 13, [.command, .shift], in: w)
        await pause()
        check(w?.isVisible == false && w?.attachedSheet == nil, "⇧⌘W closes the window and asks nothing")
        let kept = notepadKept(file: ProcessInfo.processInfo.environment["RF_NOTEPAD_DIR"]! + "/notepad.json")
        check(kept.count == 3 && kept.map { $0.text != nil } == [true, false, true], "three tabs are kept, with the text of the two unsaved ones")
        browser.list.table.deselectAll(nil)
        browser.window?.makeKeyAndOrderFront(nil)
        await pause()
        key("n", 45, [.command, .option], in: browser.window)
        check(await until { w?.isVisible == true && pad.pages.count == 3 && text.hasPrefix("Ideas") }, "⌥⌘N brings all of it back")
    }

    private static func js(_ code: String) async -> String {
        await withCheckedContinuation { c in
            guard let v = pad.pageView else { return c.resume(returning: "no page") }
            v.evaluateJavaScript(code) { r, e in c.resume(returning: r.map { "\($0)" } ?? "error \(e.map { "\($0)" } ?? "")") }
        }
    }
    private static func pagePicture(_ path: String) async {
        guard let v = pad.pageView, let i = try? await v.takeSnapshot(configuration: nil), let t = i.tiffRepresentation else { return }
        try? NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    private static func onPage() async -> Bool { await until(8) { pad.pageView?.isHidden == false && pad.current?.preview == true } }

    private static func views(pictures: String?, server: String) async {
        let fm = FileManager.default
        let top = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("rf-notepad-views-\(UUID().uuidString)", isDirectory: true)
        let dir = top.appendingPathComponent("doc s", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: top) }
        let dot = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?.representation(using: .png, properties: [:])
        for f in [top.appendingPathComponent("outside.png"), dir.appendingPathComponent("in side.png")] { try? dot?.write(to: f) }
        try? fm.createSymbolicLink(at: dir.appendingPathComponent("sneaky.png"), withDestinationURL: top.appendingPathComponent("outside.png"))

        // JSON
        let json = dir.appendingPathComponent("a.json")
        let source = "{\n  \"name 😀\": \"deep\\n\",\n  \"n\": [1, -2.5e3, true, null],\n  \"bad\": oops\n}\n"
        try? Data(source.utf8).write(to: json)
        AppDelegate.shared.controllers.first?.window?.makeKeyAndOrderFront(nil)
        pad.open([json])
        _ = await until { pad.current?.url == json }
        func kind(_ part: String, _ offset: Int = 0) -> Int? { pad.current?.colours.kind(at: (text as NSString).range(of: part).location + offset) }
        check(await until { kind("\"name") == 0 }, "a JSON key is coloured")
        check(kind("\"deep") == 1 && kind("\\n") == 4 && kind("-2.5") == 2 && kind("true") == 3 && kind("null") == 3 && kind("oops") == 5, "string, escape, numbers, words and a mistake each in their colour, after an emoji too")
        check(kind("{") == 7 && kind("[") == 8 && kind(":") == nil, "brackets by depth, punctuation plain")
        check(pad.current?.dirty == false && pad.current?.undo.canUndo == false, "colours are no change and nothing to undo")
        check(pad.current?.text.textStorage?.attribute(.foregroundColor, at: 5, effectiveRange: nil) as? NSColor == .textColor, "and are not in the text")
        if let pictures {
            picture(pictures + "/json-light.png")
            pad.window?.appearance = NSAppearance(named: .darkAqua)
            await pause()
            picture(pictures + "/json-dark.png")
            pad.window?.appearance = nil
        }
        pad.current?.text.setSelectedRange(NSRange(location: (text as NSString).range(of: "oops").location, length: 4))
        type("false")
        check(await until { kind("false") == 3 }, "typing colours again")
        key("s", 1, .command, in: pad.window)
        _ = await until { pad.current?.dirty == false }
        check((try? Data(contentsOf: json)) == Data(source.replacingOccurrences(of: "oops", with: "false").utf8), "the saved file has the text and nothing else")

        // Markdown
        let md = dir.appendingPathComponent("read me.md"), other = top.appendingPathComponent("other.md")
        let long = (1...80).map { "Paragraph \($0).\n" }.joined(separator: "\n")
        let markdown = """
        # Title

        | a | b |
        |---|---|
        | 1 | **2** |

        - [x] done
        - [ ] open

        > [!NOTE]
        > From the folder: ![in](<in side.png>) and not: ![out](../outside.png) ![link](sneaky.png)

        ![remote](\(server)/pic.png) <img src="\(server)/raw.png" alt="raw"> <script>document.title = "ran"</script>
        <img src="x" onerror="document.title = 'ran'"> [js](javascript:document.title='ran') [other](../other.md) [end](#the-end)

        \(long)
        ## The end
        """
        try? Data(markdown.utf8).write(to: md)
        try? Data("# Other\n".utf8).write(to: other)
        pad.open([md])
        check(await onPage(), "a Markdown file opens as a page")
        await pause()
        check(await js("[document.querySelectorAll('table td').length, document.querySelectorAll('input[type=checkbox]').length, document.querySelectorAll('.markdown-alert-note').length, document.querySelector('h1').innerText.trim()].join()") == "2,2,1,Title", "with its table, tasks, note and title")
        check(await js("[...document.images].map(i => decodeURIComponent(i.src.split('/').pop()) + ':' + i.naturalWidth).join()") == "in side.png:8,outside.png:0,sneaky.png:0,x:0", "only the picture in the folder is loaded")
        check(await js("[...document.querySelectorAll('.noimg')].map(e => e.innerText).join()") == "remote,raw", "remote pictures show their description")
        check(await js("getComputedStyle(document.querySelector('table td')).borderTopWidth") == "1px", "the style sheet is at work")
        if let pictures {
            await pagePicture(pictures + "/md-light.png")
            picture(pictures + "/md-window.png")
            pad.window?.appearance = NSAppearance(named: .darkAqua)
            await pause(0.6)
            await pagePicture(pictures + "/md-dark.png")
            check(await js("getComputedStyle(document.body).backgroundColor") == "rgb(13, 17, 23)", "the page follows the dark theme")
            pad.window?.appearance = nil
        }
        // keys on the page
        _ = await until(5) { NSApp.isActive && pad.window?.isKeyWindow == true }
        check((pad.window?.firstResponder as? NSView)?.isDescendant(of: pad.pageView ?? NSView()) == true, "the keyboard is on the page")
        for s in ["moveToTrash:", "duplicate:", "rename:", "openSelection:"] {
            check(!(NSApp.target(forAction: Selector((s)), to: nil, from: nil) is BrowserWindowController), "\(s) does not reach the folder view")
        }
        key("\u{7F}", 51, .command, in: pad.window)
        key("x", 7, [], in: pad.window)
        key("z", 6, .command, in: pad.window)
        await pause()
        check(text == markdown && pad.current?.dirty == false && fm.fileExists(atPath: md.path), "keys on the page change neither text nor file")
        key("f", 3, .command, in: pad.window)
        await pause()
        check((pad.window?.firstResponder as? NSTextView)?.delegate is NSSearchField, "⌘F has a field on the page")

        // links, as a click makes them
        _ = await js("document.querySelector('a[href=\"#the-end\"]').click()")
        await pause()
        check((Double(await js("document.scrollingElement.scrollTop")) ?? 0) > 500, "a link to a heading scrolls")
        let far = Double(await js("document.scrollingElement.scrollTop")) ?? 0
        pad.setPreview(false)
        check(await until { pad.current?.scroll.isHidden == false && pad.pageView?.isHidden == true }, "Edit shows the text")
        check((pad.current?.textPlace ?? 0) > 0.8, "at the same place")
        pad.current?.text.setSelectedRange(NSRange(location: 2, length: 5))
        type("Changed")
        pad.setPreview(true)
        _ = await onPage()
        await pause()
        check(await js("document.querySelector('h1').innerText.trim()") == "Changed", "the page shows what is not saved yet")
        _ = far
        key("s", 1, .command, in: pad.window)
        check(await until { pad.current?.dirty == false }, "⌘S saves from the page")
        check((try? String(contentsOf: md, encoding: .utf8)) == markdown.replacingOccurrences(of: "# Title", with: "# Changed"), "and writes the text")
        _ = await js("[...document.links].find(a => a.innerText == 'js').click()")
        await pause()
        check(await js("document.title") == "", "no script of the file has run")
        _ = await js("[...document.links].find(a => a.innerText == 'other').click()")
        check(await until { pad.current?.url?.lastPathComponent == "other.md" }, "a link to a file beside it opens in a tab")

        // The second wall alone: the same page with nothing taken out of it
        _ = await onPage()
        let bad = """
        <img src="\(server)/a.png"><script>document.title='ran'</script><script src="\(server)/b.js"></script><img src=x onerror="document.title='ran'">
        <iframe src="\(server)/c"></iframe><link rel=stylesheet href="\(server)/d.css"><style>body{background:url(\(server)/e)}</style>
        <div style="background:url(\(server)/f)">x</div><video src="\(server)/g" autoplay></video><object data="\(server)/h"></object><embed src="\(server)/i">
        <link rel=preconnect href="\(server)"><link rel=prefetch href="\(server)/j"><svg><image href="\(server)/k"/></svg><meta http-equiv=refresh content="0;url=\(server)/l">
        """
        if let page = try? notepadMarkdown(text: "MARK"), let preview = pad.pagePreview {
            preview.load(page.replacingOccurrences(of: "MARK", with: bad), folder: dir) {}
            await pause(2.5)
            check(await js("document.title + '|' + (document.querySelector('embed') != null)") == "|true", "an unfiltered page is shown and runs nothing")
        }
        let empty = dir.appendingPathComponent("empty.md")
        try? Data().write(to: empty)
        pad.open([empty])
        check(await until { pad.current?.url == empty } && pad.current?.preview == false, "an empty Markdown file opens for writing")
    }

    /// From the command to a window that is drawn and takes keys; then big files.
    private static func speed() async {
        func ms(_ body: () async -> Void) async -> Double {
            let t = CACurrentMediaTime()
            await body()
            return (CACurrentMediaTime() - t) * 1000
        }
        func drawn() async {
            while pad.window?.firstResponder !== pad.current?.text || pad.current == nil { await Task.yield() }
            pad.window?.displayIfNeeded()
            CATransaction.flush()
        }
        let first = await ms { AppDelegate.shared.openNotepad(nil); await drawn() }
        var again: [Double] = []
        for _ in 0..<20 {
            pad.window?.orderOut(nil)
            await pause(0.1)
            again.append(await ms { AppDelegate.shared.openNotepad(nil); await drawn() })
        }
        again.sort()
        say(String(format: "window: first %.1f ms, then median %.1f ms, worst %.1f ms of 20", first, (again[9] + again[10]) / 2, again[19]))
        // stays open beside the files, or closing one would close the window as well
        type("a note")
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["RF_NOTEPAD_DIR"]!)
        let line = "{\"id\": 1234, \"name\": \"a line of an ordinary log file\", \"ok\": true}"
        for (name, sep, mb) in [("small-1", "\n", 0), ("small-2", "\n", 0), ("lines-1", "\n", 1), ("lines-20", "\n", 19), ("oneline-1", ",", 1), ("oneline-5", ",", 5), ("colour-small", "\n", 0), ("colour-lines-1", "\n", 1), ("colour-oneline-1", ",", 1)] {
            let u = dir.appendingPathComponent(name + (name.hasPrefix("colour") ? ".jsonl" : ".log"))
            let n = max(mb * 1_048_576 / (line.utf8.count + 1), 40)
            try? Data(Array(repeating: line, count: n).joined(separator: sep).utf8).write(to: u)
            let opened = await ms {
                pad.open([u])
                while pad.current?.url != u { await pause(0.001) }
                await drawn()
            }
            var keys: [Double] = []
            for _ in 0..<20 { keys.append(await ms { type("x"); pad.window?.displayIfNeeded(); CATransaction.flush() }) }
            keys.sort()
            // the longest the main thread is held in the two seconds after (counting, keeping the text)
            var worst = 0.0
            let end = CACurrentMediaTime() + 2
            while CACurrentMediaTime() < end { worst = max(worst, await ms { await pause(0.001) }) }
            say(String(format: "%@: opened in %.0f ms, a key %.1f ms (worst %.1f), longest hold after %.0f ms", name, opened, keys[10], keys[19], worst))
            pad.current?.saved = pad.current?.text.string
            pad.closeTab(nil)
            try? FileManager.default.removeItem(at: u)
        }
        // the page: this project's own README, copied, so that nothing is kept for the original
        if let path = ProcessInfo.processInfo.environment["RF_DEMO_NOTEPAD_README"], let d = try? Data(contentsOf: URL(fileURLWithPath: path)) {
            for i in 0..<4 {
                let u = dir.appendingPathComponent("read-\(i).md")
                try? d.write(to: u)
                let t = await ms {
                    pad.open([u])
                    while !(pad.current?.url == u && pad.current?.preview == true && pad.pageView?.isHidden == false && pad.pageView?.isLoading == false) { await pause(0.001) }
                }
                say(String(format: "README as a page, %@: %.0f ms", i == 0 ? "first" : "again", t))
                pad.closeTab(nil)
                await pause(0.2)
                try? FileManager.default.removeItem(at: u)
            }
        }
    }
}
