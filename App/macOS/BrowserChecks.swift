#if DEBUG
import AppKit
import JellyfinKit

/// Diagnostics hook: presses the browser's keys and tabs from inside the app (the real keyboard
/// and pointer are untouched) and writes PASS/FAIL lines to the file named by `TJ_BROWSER_CHECKS`.
/// Works with the screen locked. Run it against the demo server (`TJ_SERVER`, `TJ_USER`): it only
/// browses, and marks nothing. Debug builds only.
@MainActor
struct BrowserChecks {
    let browser: BrowserModel
    let search: SearchFocus
    let client: JellyfinClient
    let out: URL

    private func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        guard let handle = try? FileHandle(forWritingTo: out) else { return }
        handle.seekToEndOfFile()
        handle.write(Data("\(ok ? "PASS" : "FAIL") \(name)\(ok ? "" : " — \(detail())")\n".utf8))
        try? handle.close()
    }

    private var state: String {
        "tab \(browser.tab), pages \(browser.pages.count), quick look \(browser.quickLook?.displayName ?? "-"), "
            + "selection \(browser.selection.map { "\($0.row) \($0.index)" } ?? "-"), search '\(browser.searchText)', rows \(browser.pageRows.map(\.id)), "
            + "windows \(NSApp.windows.filter(\.isVisible).map { "\(type(of: $0)) '\($0.title)'" })"
    }

    private func settle(_ seconds: Double = 0.6) async { try? await Task.sleep(for: .seconds(seconds)) }

    private func until(_ condition: () -> Bool) async {
        for _ in 0..<80 where !condition() { await settle(0.1) }
    }

    private func press(_ text: String, code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) async {
        guard let window = search.field?.window else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                                            isARepeat: false, keyCode: code) { NSApp.sendEvent(event) }
        }
        await settle(0.25)
    }
    private func up() async { await press("\u{F700}", code: 126) }
    private func down() async { await press("\u{F701}", code: 125) }
    private func right() async { await press("\u{F703}", code: 124) }
    private func space() async { await press(" ", code: 49) }
    private func escape() async { await press("\u{1b}", code: 53) }

    private func click(at point: NSPoint, count: Int = 1) async {
        for n in 1...count { await press(at: point, clickCount: n) }
        await settle(0.5)
    }

    private func press(at point: NSPoint, clickCount: Int) async {
        guard let window = search.field?.window else { return }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1) {
                NSApp.sendEvent(event)
            }
            await settle(0.08)
        }
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return (view as? T).map { [$0] } ?? [] + view.subviews.flatMap { find(type, in: $0) }
    }

    private func pressTab(_ index: Int) async {
        let controls = find(NSSegmentedControl.self, in: search.field?.window?.contentView)
        guard let tabs = controls.first(where: { $0.accessibilityLabel() == "Libraries" && !$0.isHiddenOrHasHiddenAncestor }) else { return check("tabs found", false) }
        tabs.selectedSegment = index
        tabs.sendAction(tabs.action, to: tabs.target)
        await settle()
    }

    /// With the screen locked no app comes to the front, and a window behind takes no clicks and
    /// draws its buttons grey. In this debug run the window says it is in front.
    static func pretendInFront(_ window: NSWindow) {
        if let method = class_getInstanceMethod(NSApplication.self, #selector(getter: NSApplication.isActive)) {
            method_setImplementation(method, imp_implementationWithBlock({ _ in true } as @convention(block) (AnyObject) -> Bool))
        }
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        for name in ["isKeyWindow", "isMainWindow", "_hasActiveAppearance", "hasKeyAppearance", "hasMainAppearance"] {
            let selector = NSSelectorFromString(name)
            guard let method = class_getInstanceMethod(type(of: window), selector) else { continue }
            class_replaceMethod(type(of: window), selector, imp_implementationWithBlock(yes), method_getTypeEncoding(method))
        }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
            NotificationCenter.default.post(name: name, object: window)
        }
        window.contentView?.superview?.needsDisplay = true
    }

    /// Animations stand still while the display is off, so scrolling has to go without.
    static var running = false

    func run() async {
        Self.running = true
        try? "".write(to: out, atomically: true, encoding: .utf8)
        await until { browser.pageRows.count > 1 && browser.tabs.count > 2 }
        guard let window = search.field?.window else { return check("window", false) }
        Self.pretendInFront(window)
        window.makeKeyAndOrderFront(nil)

        await down()
        check("↓ outlines the hero", browser.selection == .hero, state)
        await down()
        let row = browser.selection
        await space()
        check("Space opens the quick look", browser.quickLook != nil, state)
        await space()
        check("Space closes it", browser.quickLook == nil && browser.selection == row, state)

        // A page and back.
        await space()
        browser.open(.titles(.genre(id: "51cec9645b896084d12b259acd05ccb1", name: "Adventure")))
        check("a link closes the quick look", browser.quickLook == nil && browser.pages.count == 1, state)
        await until { browser.pageRows.map(\.id) == ["grid"] && browser.pageRows[0].count > 0 }
        check("the page's rows replace Home's", browser.pageRows.map(\.id) == ["grid"], state)
        await down()
        check("↓ outlines the page's first title", browser.selection == BrowserSelection(row: "grid", index: 0), state)
        await space()
        await escape()
        check("Esc closes the quick look first", browser.quickLook == nil && browser.pages.count == 1, state)
        await escape()
        await settle()
        check("Esc then goes back", browser.pages.isEmpty, state)
        check("Back outlines where it came from", browser.selection == row && browser.pageRows.count > 1, state)

        // Tabs.
        browser.open(.titles(.genre(id: "51cec9645b896084d12b259acd05ccb1", name: "Adventure")))
        await settle()
        await pressTab(0)
        check("the current tab leads back", browser.pages.isEmpty && browser.tab == .home, state)
        await press("2", code: 19, .command)
        await until { browser.pageRows.contains { $0.id == "grid" && $0.count > 0 } }
        check("⌘2 opens the second tab", browser.tab == browser.tabs[1], state)
        browser.selection = BrowserSelection(row: "filters", index: 0)
        await up()
        check("↑ from the filters stays on this tab", browser.tab == browser.tabs[1] && browser.selection?.row == "tabs", state)
        browser.selection = BrowserSelection(row: "filters", index: 2)
        await press("\r", code: 36)
        await settle()
        let filters = find(NSSegmentedControl.self, in: window.contentView).first { $0.accessibilityLabel() == "Filter" }
        check("Return on a filter picks it", filters?.selectedSegment == 2, "\(filters?.selectedSegment ?? -9)")

        // Typing.
        await press("s", code: 1)
        await press("a", code: 0)
        check("typing starts a search", browser.searchText == "sa", state)
        await press("s", code: 1)
        await space()
        await press("s", code: 1)
        check("S and Space are typed", browser.searchText == "sas s" && browser.quickLook == nil, state)
        await escape()
        check("Esc clears the search", browser.searchText.isEmpty, state)

        await pressTab(0)
        await until { browser.pageRows.contains { $0.id == "hero" } }
        await press("t", code: 17)
        await press("h", code: 4)
        await press("e", code: 14)
        await until { browser.pageRows.contains { $0.id == "grid" && $0.count > 0 } }
        await down()
        check("↓ leaves the field for the first result", browser.selection == BrowserSelection(row: "grid", index: 0) && window.firstResponder as? NSTextView == nil, state)
        browser.open(.titles(.genre(id: "51cec9645b896084d12b259acd05ccb1", name: "Adventure")))
        await settle()
        await escape()
        await settle()
        check("Esc from a page returns to the results", browser.searchText == "the" && browser.pages.isEmpty, state)
        await escape()
        check("then clears the search", browser.searchText.isEmpty, state)

        // Typing on a page above: the search takes over and keeps the field.
        browser.open(.titles(.genre(id: "51cec9645b896084d12b259acd05ccb1", name: "Adventure")))
        await settle()
        await press("t", code: 17)
        await settle()
        await press("h", code: 4)
        await space()
        await press("e", code: 14)
        check("typing on a page goes on in the field", browser.searchText == "th e" && browser.quickLook == nil
              && window.firstResponder is NSTextView, state)
        // ↑ to the tabs and along them: the tab shows, not the results.
        search.leave()
        browser.selection = BrowserSelection(row: BrowserModel.tabsRow, index: 0)
        await right()
        check("→ along the tabs leaves the search", browser.searchText.isEmpty && browser.tab == browser.tabs[1], state)
        await pressTab(0)
        check("a click on a tab outlines nothing", browser.selection == nil && browser.tab == .home, state)
        search.take()
        await press("\r", code: 36)
        check("Return in the empty field only leaves it", !(window.firstResponder is NSTextView) && NSApp.windows.filter(\.isVisible).count == 1, state)

        // The quick look, then a letter: a search.
        await until { browser.pageRows.contains { $0.id == "hero" } }
        browser.selection = .hero
        await space()
        await press("w", code: 13)
        check("a letter over the quick look searches", browser.quickLook == nil && browser.searchText == "w", state)
        await escape()

        // The quick look and the pointer. A poster first, as the control: with the screen locked no
        // click reaches SwiftUI, and the two checks after it would say nothing.
        await pressTab(0)
        await until { browser.pageRows.contains { $0.id == "hero" } }
        let bounds = window.contentLayoutRect
        await click(at: NSPoint(x: bounds.minX + 150, y: bounds.maxY - 600))
        if browser.quickLook == nil && browser.pages.isEmpty {
            check("SKIPPED the click checks: no click arrives (is the screen locked?)", true)
        } else {
            browser.goBack()
            browser.closeQuickLook()
            browser.selection = .hero
            await space()
            // On its poster: lower right are buttons, and this must mark nothing.
            await click(at: NSPoint(x: bounds.midX - 300, y: bounds.midY + 40))
            check("a click on the panel keeps it", browser.quickLook != nil, state)
            await click(at: NSPoint(x: bounds.minX + 15, y: bounds.midY))
            check("a click beside it closes it", browser.quickLook == nil, state)

            // A real click on a link: down the facts and credits of a film, above its buttons.
            if let film = try? await client.item(id: "e16725e2c1c4367ec596cf93c38bbe4f") {
                browser.openQuickLook(film, in: [film])
                await settle(2)
                for y in stride(from: bounds.midY + 130, to: bounds.midY - 60, by: -9) where browser.pages.isEmpty {
                    await click(at: NSPoint(x: bounds.midX - 90, y: y))
                }
                check("a click on a link opens its page", browser.pages.count == 1 && browser.quickLook == nil, state)
                await pressTab(0)
            }

            // Both clicks of a double-click on a series: its page, and nothing on it pressed.
            if let shows = browser.tabs.indices.last, shows > 0 {
                await pressTab(shows)
                await until { browser.pageRows.contains { $0.id == "grid" && $0.count > 0 } }
                await settle(1)
                await click(at: NSPoint(x: bounds.minX + 120, y: (window.contentView?.bounds.maxY ?? 0) - 290), count: 2)
                await settle(1)
                check("a double-click on a series only opens it", browser.pages.count == 1 && browser.pages.last?.seriesID != nil
                      && browser.quickLook == nil && NSApp.windows.filter(\.isVisible).count == 1, state)
                await settle(2)
                // Down to the last episode and back up: the page's top shows, the gap over the picture too.
                let last = (browser.pageRows.first { $0.id == "episodes" }?.count ?? 1) - 1
                browser.outline(BrowserSelection(row: "episodes", index: last))
                await settle()
                browser.outline(BrowserSelection(row: "episodes", index: 0))
                await settle()
                let scrolled = find(NSScrollView.self, in: window.contentView).map(\.documentVisibleRect.minY)
                check("the picture stays level with Home's", !scrolled.isEmpty && scrolled.allSatisfy { $0 == 0 }, "scrolled by \(scrolled)")
                await up()
                check("↑ from the episodes reaches the season menu", browser.selection?.row == "season", state)
                await escape()
                check("Esc leaves the series", browser.pages.isEmpty, state)
            }
        }

        // The menus.
        let view = NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" }
        view?.update()
        let items = (view?.items ?? []).filter { !$0.isSeparatorItem }.map { "\($0.title)[\($0.keyEquivalent)]" }
        check("View menu", ["Back", "Home", "Quick Look", "Surprise Me"].allSatisfy { name in items.contains { $0.hasPrefix(name) } }, "\(items)")
        check("menus: \(items), key window \(window.isKeyWindow)", true)
        check("DONE", true)
    }
}
#endif
