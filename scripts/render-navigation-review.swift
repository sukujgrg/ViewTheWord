import AppKit

@MainActor
private func reviewProjectionDisplays() -> ProjectionDisplayManager {
    let monitor = ProjectionMonitor(id: 10, identity: "11111111-1111-1111-1111-111111111111",
                                    name: "Review Monitor", frame: CGRect(x: -10000, y: -10000, width: 1920, height: 1080))
    let suite = "ReviewMonitor.\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.set(try! JSONEncoder().encode(monitor.target), forKey: AppDefaultsKey.projectionMonitorAssignment)
    let displays = ProjectionDisplayManager(defaults: defaults, displays: { [monitor] })
    defaults.removePersistentDomain(forName: suite)
    return displays
}


@MainActor
private final class ReviewUpdateDriver: AppUpdateDriving {
    var state = AppUpdateState(canCheckForUpdates: true) { didSet { onStateChange?(state) } }
    var onStateChange: ((AppUpdateState) -> Void)?
    func start() {}
    func checkForUpdates() {}
    func setAutomaticChecks(_ enabled: Bool) { state.automaticallyChecksForUpdates = enabled }
}

private func reviewLog(_ text: String) { FileHandle.standardOutput.write(Data((text + "\n").utf8)) }

private struct ReviewFailure: Error, CustomStringConvertible {
    let description: String
}

/// A return to the fixture does not undo an interruption of its focus checks.
@MainActor private final class ReviewFocusGuard: NSObject {
    private let window: NSWindow
    private let notifications: NotificationCenter
    private var interruption: String?

    init(window: NSWindow, notifications: NotificationCenter = .default) {
        self.window = window
        self.notifications = notifications
        super.init()
        notifications.addObserver(self, selector: #selector(focusLost(_:)), name: NSApplication.didResignActiveNotification, object: NSApp)
        notifications.addObserver(self, selector: #selector(focusLost(_:)), name: NSWindow.didResignKeyNotification, object: window)
    }

    @objc private func focusLost(_ notification: Notification) {
        if interruption == nil { interruption = notification.name.rawValue + "; key window: " + (NSApp.keyWindow?.title ?? "none") }
    }
    func stop() { notifications.removeObserver(self) }
    func check() throws {
        guard interruption == nil, NSApp.isActive, window.isKeyWindow else {
            throw ReviewFailure(description: "Focus review interrupted by an application/window switch (\(interruption ?? "inactive/key window unavailable")). Keep Native Workspace Review in front and avoid mouse or keyboard input until the script finishes, then rerun the check.")
        }
    }
}

@MainActor private final class ReviewSearchEditingAudit: NSObject {
    private(set) var endings = 0
    init(field: NSSearchField) {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(didEndEditing),
                                               name: NSControl.textDidEndEditingNotification, object: field)
    }
    @objc private func didEndEditing(_ notification: Notification) { endings += 1 }
    func stop() { NotificationCenter.default.removeObserver(self) }
}

@main
struct NativeWorkspaceReview {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        Task { @MainActor in
            do {
                try await review()
                let root = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? FileManager.default.currentDirectoryPath)
                try Data("PASS\n".utf8).write(to: root.appendingPathComponent("build/review/navigation/passed"))
                exit(0)
            }
            catch { reviewLog("FAIL: \(error)"); exit(1) }
        }
        app.run()
    }
    @MainActor static func review() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? FileManager.default.currentDirectoryPath)
        let output = root.appendingPathComponent("build/review/navigation", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        if CommandLine.arguments.contains("--benchmark-settings") {
            try await benchmarkSettings(output: output)
            return
        }
        let defaults = UserDefaults(suiteName: "ViewTheWord.NativeWorkspaceReview")!
        defaults.removePersistentDomain(forName: "ViewTheWord.NativeWorkspaceReview")
        defaults.set(17.0, forKey: AppDefaultsKey.verseRowFontSize)
        let sources = BibleSources(primary: root.appendingPathComponent("ViewTheWord/Resources/MAL_BSI.bible"),
                                   secondary: root.appendingPathComponent("ViewTheWord/Resources/ENG_UKJV.bible"), revision: 1)
        NSWindow.allowsAutomaticWindowTabbing = false
        let menuDelegate = AppDelegate()
        menuDelegate.buildMenu()
        defer { withExtendedLifetime(menuDelegate) {} }
        defaults.set(sources.primary.absoluteString, forKey: AppDefaultsKey.primaryBibleName)
        defaults.set(sources.secondary!.absoluteString, forKey: AppDefaultsKey.secondaryBibleName)
        let inspectingProjection = CommandLine.arguments.contains("--inspect-projection")
        let displays = inspectingProjection ? ProjectionDisplayManager(defaults: defaults) : reviewProjectionDisplays()
        let live = LiveProjectionController(library: BibleLibrary(preloadedURLs: [sources.primary, sources.secondary!]), defaults: defaults, projectionDisplays: displays)
        // Exercise logical output lifetime without sending fixture content to a display.
        var outputCreations = 0
        if !inspectingProjection { live.nativeWindowFactory = { _, _, _ in outputCreations += 1; return nil } }
        let updateDriver = ReviewUpdateDriver()
        let tabs = PassageTabsController(liveProjection: live,
            history: HistoryStore(fileURL: output.appendingPathComponent("history.json")),
            bookmarks: BookmarkStore(fileURL: output.appendingPathComponent("bookmarks.json")), savesFrames: false,
            updates: AppUpdateController(driver: updateDriver))
        let controller = tabs.open()
        let workspace = controller.workspace
        workspace.history.clear()
        workspace.bookmarks.clear()
        let savedReferences = [("Joshua", 7, 17), ("Joshua", 7, 18), ("1 Samuel", 12, 3),
                               ("Ecclesiastes", 8, 8), ("Ecclesiastes", 8, 10), ("Ecclesiastes", 8, 17),
                               ("Ezra", 10, 42), ("Zechariah", 14, 6), ("Ephesians", 6, 8),
                               ("Psalm", 23, 1), ("John", 3, 16), ("Romans", 8, 28), ("Esther", 8, 9)]
            .map { VerseReference(book: $0.0, chapter: $0.1, verse: $0.2)! }
        for reference in savedReferences {
            workspace.bookmarks.add(reference)
            workspace.history.append(reference.verseQuery.title)
        }
        let window = controller.window!
        positionFixtureWindow(window)
        window.orderBack(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // LaunchServices activation can lag on a cold start; keep the real key-window requirement.
        for attempt in 0..<1000 {
            if NSApp.isActive && window.isKeyWindow { break }
            if attempt % 10 == 0 {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard NSApp.isRunning && NSApp.isActive && window.isKeyWindow else {
            throw ReviewFailure(description: "Window-event checks require the review app to be active. Keep Native Workspace Review in front while the script runs: running=\(NSApp.isRunning), active=\(NSApp.isActive), key=\(NSApp.keyWindow?.title ?? "nil"), visible=\(window.isVisible)")
        }
        defer { tabs.shutdown(); for tab in tabs.windows { tab.close() }; defaults.removePersistentDomain(forName: "ViewTheWord.NativeWorkspaceReview") }
        if inspectingProjection {
            let settings = SettingsWindowController(library: live.library, liveProjection: live)
            settings.settings.selectedTabViewItemIndex = 0
            settings.showWindow(nil)
            reviewLog("INSPECT projection: isolated preferences, real monitors and projector lifecycle. Close the passage window to finish.")
            while window.isVisible { try await Task.sleep(nanoseconds: 100_000_000) }
            settings.close()
            return
        }
        if CommandLine.arguments.contains("--inspect-settings") {
            try await checkNativeSettings(output: output, sources: sources, inspecting: true)
            return
        }
        if CommandLine.arguments.contains("--default-output-only") || CommandLine.arguments.contains("--inspect-default-output") {
            try await checkDefaultOutputControls(workspace, window: window, output: output, updateDriver: updateDriver)
            return
        }
        if CommandLine.arguments.contains("--settings-only") {
            try await checkEmptyOutputSettings(output: output, sources: sources)
            try await checkNativeSettings(output: output, sources: sources)
            try await checkSettingsImportLifecycle(output: output)
            return
        }
        if CommandLine.arguments.contains("--empty-outputs-only") {
            try await checkEmptyOutputSettings(output: output, sources: sources)
            return
        }
        if CommandLine.arguments.contains("--passage-tabs-only") {
            try await checkPassageTabs(tabs, original: controller, output: output, outputCreations: { outputCreations })
            try await checkTabTranslations(tabs, original: controller, output: output)
            return
        }
        if CommandLine.arguments.contains("--search-focus-only") {
            try checkReviewFocusGuard(window: window)
            for _ in 0..<(CommandLine.arguments.contains("--stress-search-focus") ? 20 : 1) {
                try await checkDelayedSearchFocus(output: output)
            }
            return
        }
        if CommandLine.arguments.contains("--inspect-search-modes") {
            window.appearance = NSAppearance(named: .darkAqua)
            reviewLog("INSPECT fresh search modes, with no automated mode clicks. Close the passage window to finish.")
            while window.isVisible { try await Task.sleep(nanoseconds: 100_000_000) }
            return
        }
        if CommandLine.arguments.contains("--search-modes-only") {
            try await checkSearchModeControls(workspace, window: window, output: output)
            return
        }
        try await checkHistoryVerseReveal(workspace, window: window, output: output)
        if CommandLine.arguments.contains("--history-reveal-only") { return }
        try checkReviewFocusGuard(window: window)
        try await checkSearchModeControls(workspace, window: window, output: output)
        try await checkDelayedSearchFocus(output: output)
        try await checkQueuedLibraryAlerts(output: output)
        try await checkEmptyOutputSettings(output: output, sources: sources)
        try await checkNativeSettings(output: output, sources: sources)
        try await checkSettingsImportLifecycle(output: output)
        window.makeKeyAndOrderFront(nil)
        try await waitUntil { window.isKeyWindow }
        try await checkTestamentSwitch(workspace, window: window)
        try await checkNavigation(workspace, window: window)
        try await checkSavedActivation(workspace, window: window)
        try await checkBookmarkRemoval(workspace, window: window)
        try await checkPassageTabs(tabs, original: controller, output: output, outputCreations: { outputCreations })
        try await checkTabTranslations(tabs, original: controller, output: output)
        try await checkTabCancellation(output: output)
        window.makeKeyAndOrderFront(nil)
        try await settle(workspace)
        var counts = Set<Int>()
        var savedTextOrigins: [String: CGFloat] = [:]
        for (name, width, dark, size, chapterWidth) in [("native-workspace-light", 1200.0, false, 17.0, 220.0),
                                           ("native-workspace-dark", 1200.0, true, 17.0, 320.0),
                                           ("native-workspace-compact", 950.0, false, 20.0, 165.0)] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.setContentSize(NSSize(width: width, height: 760))
            window.contentView?.layoutSubtreeIfNeeded()
            let start = workspace.chapterSplit.view.convert(workspace.chapterSplit.view.bounds, to: workspace.split.splitView).minX
            workspace.split.splitView.setPosition(start + chapterWidth, ofDividerAt: 1)
            defaults.set(size, forKey: AppDefaultsKey.verseRowFontSize)
            workspace.navigate(to: VerseReference(book: "Psalm", chapter: 119, verse: 53)!, focusVerses: false)
            for _ in 0..<100 where workspace.navigation.isLoading { try await Task.sleep(nanoseconds: 10_000_000) }
            workspace.render()
            try await Task.sleep(nanoseconds: 300_000_000)
            if dark { workspace.focus(.verses) }
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            for saved in [workspace.savedBookmarks, workspace.savedHistory] {
                let origin = checkSavedPane(saved, in: workspace.chapterSplit.view)
                let label = saved.outline.accessibilityLabel()!
                if let previous = savedTextOrigins[label] {
                    precondition(abs(origin - previous) < 1, "Saved row leading alignment must stay fixed when resizing")
                }
                savedTextOrigins[label] = origin
            }
            let chapterFrame = workspace.chapters.collection.collectionViewLayout!.layoutAttributesForItem(at: IndexPath(item: 118, section: 0))!.frame
            precondition(workspace.chapters.collection.visibleRect.intersects(chapterFrame), "Target chapter must be revealed in the grid")
            precondition(workspace.navigation.navigation.reference == VerseReference(book: "Psalm", chapter: 119, verse: 53))
            precondition(workspace.verses.table.selectedRow == 52)
            let field = workspace.search.field
            precondition(field.window === window && field.frame.width > 150, "Search must remain visible in the native toolbar")
            let frame = window.contentView!.superview!
            let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)!
            frame.cacheDisplay(in: frame.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name + ".png"))
            let savedPane = workspace.chapterSplit.view
            let paneBitmap = savedPane.bitmapImageRepForCachingDisplay(in: savedPane.bounds)!
            savedPane.cacheDisplay(in: savedPane.bounds, to: paneBitmap)
            try paneBitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name + "-saved.png"))
            // Cache the sidebar itself; the outer floating glass surface omits
            // its child content when caching the complete window offscreen.
            let bookPane = workspace.books.view
            let bookBitmap = bookPane.bitmapImageRepForCachingDisplay(in: bookPane.bounds)!
            bookPane.cacheDisplay(in: bookPane.bounds, to: bookBitmap)
            try bookBitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name + "-books.png"))
            counts.insert(workspace.chapters.columnCount)
            reviewLog("PASS \(name): \(workspace.chapters.columnCount) chapter columns, native toolbar, Psalm 119:53, bilingual text")
        }
        precondition(counts.count >= 2, "Chapter columns must adapt to pane width")
    }
    @MainActor static func checkPassageTabs(_ tabs: PassageTabsController, original: MainWindowController,
                                           output: URL, outputCreations: () -> Int) async throws {
        let first = original.workspace
        let firstWindow = original.window!
        let john = VerseReference(book: "John", chapter: 3, verse: 16)!
        let psalm = VerseReference(book: "Psalm", chapter: 23, verse: 1)!
        let romans = VerseReference(book: "Romans", chapter: 8, verse: 28)!
        let live = tabs.liveProjection
        first.navigate(to: john, project: true, focusVerses: false)
        try await settle(first)
        let outputCount = outputCreations()
        let revision = live.projector.revision
        first.verses.table.scrollRowToVisible(first.verses.rows.count - 1)
        first.focusSearch(nil)
        first.search.field.stringValue = "John draft for later"
        first.search.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: first.search.field))
        let editor = first.search.field.currentEditor() as! NSTextView
        editor.setSelectedRange(NSRange(location: 5, length: 0))
        try await settle(first)
        let scroll = first.verses.scrollView.contentView.bounds.origin
        let topRow = first.verses.table.row(at: NSPoint(x: 20, y: scroll.y + 1))
        let topOffset = scroll.y - first.verses.table.rect(ofRow: topRow).minY
        let rows = first.verses.rows

        // Standard menu key equivalents route through the real toolbar responder.
        command("t", modifiers: .command, code: 17, window: firstWindow)
        precondition(tabs.windows.count == 2, "Command-T creates a passage tab")
        let empty = tabs.selected!
        precondition(empty.workspace.navigation.navigation.chapter == nil)
        precondition(empty.window!.tabGroup === firstWindow.tabGroup)
        command("w", modifiers: .command, code: 13, window: empty.window!)
        try await settle(first)
        precondition(tabs.windows.count == 1 && live.projector.revision == revision,
                     "Closing a preparation tab must leave output untouched")

        // A context action captures its reference without selecting/projecting it.
        let savedNode = first.savedBookmarks.nodes.first { $0.reference == psalm }!
        invoke("Open in New Tab", in: first.savedMenu(for: savedNode)!)
        let second = tabs.selected!
        try await settle(second.workspace)
        precondition(second.window!.tab.title == "Psalm 23:1 · BSI / UKJV")
        precondition(firstWindow.tab.title == "● Live · John 3:16 · BSI / UKJV")
        precondition(firstWindow.tabGroup?.windows.count == 2)
        precondition(second.workspace.navigation.navigation.reference == psalm)
        precondition(first.navigation.navigation.reference == john && first.verses.rows == rows)
        precondition(first.testamentControl.selectedSegment == 1 && second.workspace.testamentControl.selectedSegment == 0,
                     "Passage tabs must keep independent testament filters")
        precondition(live.projector.revision == revision, "Open in New Tab only prepares the passage")
        precondition(first.history === second.workspace.history && first.bookmarks === second.workspace.bookmarks)
        precondition(first.library === second.workspace.library && first.defaults === second.workspace.defaults)
        precondition(firstWindow.undoManager === second.window!.undoManager)
        let historyBefore = first.history.entries

        command("\t", modifiers: [.control, .shift], code: 48, window: second.window!)
        try await settle(first)
        for _ in 0..<100 {
            if firstWindow.isKeyWindow { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(tabs.selected === original && firstWindow.isKeyWindow,
                     "Previous tab must become key: selected=\(tabs.selected?.window?.title ?? "nil"), key=\(NSApp.keyWindow?.title ?? "nil"), group=\(firstWindow.tabGroup?.selectedWindow?.title ?? "nil")")
        precondition(first.draft == "John draft for later" && first.search.field.stringValue == first.draft)
        precondition(first.testamentControl.selectedSegment == 1 && first.books.selectedNode?.book == "John",
                     "Switching tabs must restore its testament and book selection")
        let restoredScroll = first.verses.scrollView.contentView.bounds.origin
        let restoredTop = first.verses.table.row(at: NSPoint(x: 20, y: restoredScroll.y + 1))
        let restoredOffset = restoredScroll.y - first.verses.table.rect(ofRow: restoredTop).minY
        precondition(restoredTop == topRow && abs(topOffset - restoredOffset) < 1,
                     "Switching preserves viewport content: row \(topRow)+\(topOffset) at \(scroll) → row \(restoredTop)+\(restoredOffset) at \(restoredScroll)")
        precondition((first.search.field.currentEditor() as? NSTextView)?.selectedRange() == NSRange(location: 5, length: 0),
                     "Native tabs preserve the search insertion point")
        command("\t", modifiers: .control, code: 48, window: firstWindow)
        try await settle(second.workspace)
        precondition(tabs.selected === second && live.projector.revision == revision)

        let secondWorkspace = second.workspace
        let verseRow = 1
        secondWorkspace.verses.table.scrollRowToVisible(verseRow)
        second.window!.contentView?.layoutSubtreeIfNeeded()
        click(secondWorkspace.verses.table, rect: secondWorkspace.verses.table.rect(ofRow: verseRow), window: second.window!)
        try await settle(secondWorkspace)
        precondition(live.projector.projectionOwner?.reference == VerseReference(book: "Psalm", chapter: 23, verse: 2))
        first.render()
        precondition(first.statusLabel.stringValue == secondWorkspace.statusLabel.stringValue)
        precondition(first.previewButton.isEnabled && first.blankButton.isEnabled && first.stopButton.isEnabled)
        click(secondWorkspace.blankButton, rect: secondWorkspace.blankButton.bounds, window: second.window!)
        try await settle(secondWorkspace)
        first.render()
        precondition(live.projector.isBlanked && first.blankButton.title == "Unblank")
        click(secondWorkspace.blankButton, rect: secondWorkspace.blankButton.bounds, window: second.window!)
        try await settle(secondWorkspace)
        // Preview is hosted locally and observes the same shared projector model.
        click(secondWorkspace.previewButton, rect: secondWorkspace.previewButton.bounds, window: second.window!)
        precondition(secondWorkspace.preview.isShown)
        secondWorkspace.preview.performClose(nil)

        activateSaved(psalm, in: secondWorkspace.savedBookmarks, window: second.window!)
        try await settle(secondWorkspace)
        command("\t", modifiers: [.control, .shift], code: 48, window: second.window!)
        try await settle(first)
        click(first.stopButton, rect: first.stopButton.bounds, window: firstWindow)
        try await settle(first)
        precondition(live.projector.projectionOwner == nil)
        command("\t", modifiers: .control, code: 48, window: firstWindow)
        try await settle(secondWorkspace)
        activateSaved(psalm, in: secondWorkspace.savedBookmarks, window: second.window!)
        try await settle(secondWorkspace)
        precondition(live.projector.projectionOwner?.reference == psalm, "Same saved item resumes after Stop from another tab")
        let resumedCount = outputCreations()
        precondition(resumedCount == outputCount + 1)

        let historyNode = secondWorkspace.savedHistory.nodes.flatMap { $0.children ?? [] }.first { $0.reference == romans }!
        let beforeNewTab = live.projector.revision
        invoke("Open in New Tab", in: secondWorkspace.savedMenu(for: historyNode)!)
        let third = tabs.selected!
        try await settle(third.workspace)
        precondition(third.window!.tab.title == "Romans 8:28 · BSI / UKJV" && live.projector.revision == beforeNewTab)
        activateSaved(romans, in: third.workspace.savedHistory, window: third.window!)
        try await settle(third.workspace)
        precondition(live.projector.projectionOwner?.reference == romans)
        precondition(first.history.entries == historyBefore, "Saved activations in all tabs remain history-neutral")
        precondition(NSApp.sendAction(#selector(MainWindowController.moveTabLeft(_:)), to: nil, from: nil))
        precondition(firstWindow.tabGroup?.windows == [firstWindow, third.window!, second.window!])
        precondition(NSApp.sendAction(#selector(MainWindowController.moveTabRight(_:)), to: nil, from: nil))
        precondition(firstWindow.tabGroup?.windows == [firstWindow, second.window!, third.window!])
        precondition(outputCreations() == resumedCount, "All passages share one output lifetime")
        let frame = third.window!.contentView!.superview!
        frame.layoutSubtreeIfNeeded()
        let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)!
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("native-passage-tabs.png"))

        third.workspace.changeSearchMode(.wordSearch)
        third.workspace.search.field.stringValue = "john: light"
        third.workspace.search.field.sendAction(third.workspace.search.field.action, to: third.workspace.search.field.target)
        try await settle(third.workspace)
        precondition(third.workspace.navigation.searchPage != nil && third.workspace.verses.rows.count > 1)
        third.workspace.verses.table.moveDown(nil)
        let selectedResult = third.workspace.verses.selectedReference!
        let resultRows = third.workspace.verses.rows
        let beforeResult = live.projector.revision
        command("\r", modifiers: .command, code: 36, window: third.window!)
        let fourth = tabs.selected!
        try await settle(fourth.workspace)
        precondition(fourth.workspace.navigation.navigation.reference == selectedResult)
        precondition(live.projector.revision == beforeResult, "Command-Return prepares a search result without projecting")
        command("w", modifiers: .command, code: 13, window: fourth.window!)
        try await settle(third.workspace)
        precondition(third.workspace.searchMode == .wordSearch && third.workspace.draft == "john: light")
        precondition(third.workspace.verses.rows == resultRows && third.workspace.verses.selectedReference == selectedResult)
        third.window!.makeFirstResponder(third.workspace.verses.table)
        let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: third.window!.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        third.window!.sendEvent(enter)
        try await settle(third.workspace)
        precondition(live.projector.projectionOwner?.reference == selectedResult)
        let beforeClose = live.projector.revision
        command("w", modifiers: .command, code: 13, window: third.window!)
        try await settle(secondWorkspace)
        precondition(tabs.windows.count == 2 && live.projector.revision == beforeClose,
                     "Closing the originating tab must retain live output")
        precondition(secondWorkspace.statusLabel.stringValue.contains(selectedResult.verseQuery.title))
        secondWorkspace.closeProjector()
        try await settle(secondWorkspace)
        precondition(!live.windowOpened && live.projector.projectionOwner == nil)
        second.close()
        firstWindow.makeKeyAndOrderFront(nil)
        reviewLog("PASS native passage tabs: new/close/reorder, context and keyboard opening, independent draft/caret/scroll/search, shared saved activation and output, Blank/Preview/Stop, originating-tab close")
    }
    @MainActor static func checkTabTranslations(_ tabs: PassageTabsController, original: MainWindowController, output: URL) async throws {
        func choose(_ url: URL?, in picker: NSPopUpButton) {
            let index = picker.itemArray.firstIndex { ($0.representedObject as? String) == (url?.absoluteString ?? "") }!
            picker.selectItem(at: index)
            picker.sendAction(picker.action, to: picker.target)
        }
        let a = original.workspace
        let originalChoices = a.translations
        let live = tabs.liveProjection
        let john = VerseReference(book: "John", chapter: 3, verse: 16)!
        var choices = originalChoices
        choices.primary = originalChoices.secondary
        choices.secondary = originalChoices.primary
        choices.primaryOnly = true
        a.setTranslations(choices)
        try await settle(a)
        a.navigate(to: john, project: true, focusVerses: false)
        try await settle(a)
        let projected = live.projector.projectorViewData
        let revision = live.projector.revision
        let second = tabs.open(after: original)
        let b = second.workspace
        try await settle(b)
        precondition(b.translations == a.translations, "New tabs copy all translation choices, including Secondary None")
        precondition(!b.secondaryPicker.isHidden && b.secondaryPicker.selectedItem?.title == "None")
        precondition(second.window!.tab.title == "New Passage · UKJV")
        precondition(original.window!.tab.title == "● Live · John 3:16 · UKJV")
        precondition(live.source?.tabID == a.tabID, "Selecting a new tab cannot transfer live ownership")

        choose(originalChoices.primary, in: b.primaryPicker)
        choose(originalChoices.primary, in: b.secondaryPicker)
        try await settle(b); a.render()
        precondition(a.translations == choices && b.translations.primary == originalChoices.primary && !b.primaryOnly)
        precondition(live.projector.revision == revision && live.projector.projectorViewData == projected)
        precondition(b.sources?.secondary == originalChoices.primary, "Choosing a secondary translation restores both texts")
        precondition(a.library.defaultTranslations(a.defaults) == b.translations, "Remember explicit picker choices for the next first passage")
        let third = tabs.open(after: second)
        try await settle(third.workspace)
        precondition(third.workspace.translations == b.translations && third.workspace.translations != a.translations)
        third.close()
        b.setTranslations(originalChoices)
        b.navigate(to: VerseReference(book: "Psalm", chapter: 23, verse: 1)!, project: true, focusVerses: false)
        try await settle(b); a.render()
        precondition(live.source?.tabID == b.tabID && original.window!.tab.attributedTitle == nil)
        precondition(second.window!.tab.title == "● Live · Psalm 23:1 · BSI / UKJV")
        a.toggleBlank(nil)
        try await settle(b)
        precondition(second.window!.tab.title == "● Blanked · Psalm 23:1 · BSI / UKJV")
        choose(nil, in: b.secondaryPicker)
        try await settle(b)
        precondition(live.projector.isBlanked && live.projector.projectorViewData.secondaryText == nil)
        precondition(!b.secondaryPicker.isHidden && b.secondaryPicker.selectedItem?.title == "None")
        precondition(a.library.defaultTranslations(a.defaults) == b.translations)
        precondition(second.window!.tab.title == "● Blanked · Psalm 23:1 · BSI")
        for (name, dark, blanked) in [("native-translation-tabs-live", false, false),
                                       ("native-translation-tabs-live-dark", true, false),
                                       ("native-translation-tabs-blanked", false, true),
                                       ("native-translation-tabs-blanked-dark", true, true)] {
            if live.projector.isBlanked != blanked { a.toggleBlank(nil) }
            original.window!.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            second.window!.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            // Capture the owning tab while a different tab has native selection.
            original.window!.makeKeyAndOrderFront(nil)
            try await settle(a); b.render()
            let frame = original.window!.contentView!.superview!
            frame.layoutSubtreeIfNeeded()
            let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)!
            frame.cacheDisplay(in: frame.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name + ".png"))
        }
        let beforeClose = live.projector.revision
        second.close()
        a.setTranslations(originalChoices)
        try await settle(a)
        precondition(live.source?.tabID == nil && live.projector.revision == beforeClose && live.projector.isBlanked)
        precondition(original.window!.tab.attributedTitle == nil)
        a.closeProjector()
        try await settle(a)
        reviewLog("PASS tab translations: copied choices, independent Primary/Secondary/None pickers, remembered choices, source-only live refresh, native Live/Blanked headings, closed-source output retained")
    }

    @MainActor static func checkTabCancellation(output: URL) async throws {
        let reader = ReviewBibleGate()
        let defaultsName = "ViewTheWord.TabCancellationReview"
        let defaults = UserDefaults(suiteName: defaultsName)!
        defaults.removePersistentDomain(forName: defaultsName)
        defaults.set(true, forKey: AppDefaultsKey.showOnlyPrimary)
        let live = LiveProjectionController(library: BibleLibrary(preloadedURLs: [output.appendingPathComponent("ENG_TEST.bible")]), defaults: defaults, projectionDisplays: reviewProjectionDisplays())
        var opens = 0
        live.nativeWindowFactory = { _, _, _ in opens += 1; return nil }
        let tabs = PassageTabsController(liveProjection: live,
            history: HistoryStore(fileURL: output.appendingPathComponent("cancel-history.json")),
            bookmarks: BookmarkStore(fileURL: output.appendingPathComponent("cancel-bookmarks.json")), savesFrames: false,
            navigationFactory: { VerseTargetModel(readerFactory: { _ in reader }) })
        let first = tabs.open()
        positionFixtureWindow(first.window!)
        first.workspace.changeSearchMode(.wordSearch)
        first.workspace.search.field.stringValue = "hope"
        first.workspace.search.field.sendAction(first.workspace.search.field.action, to: first.workspace.search.field.target)
        try await settle(first.workspace)
        let second = tabs.open(reference: VerseReference(book: "Romans", chapter: 8, verse: 1)!, after: first)
        try await settle(second.workspace)
        defer {
            for tab in tabs.windows { tab.close() }
            tabs.shutdown()
            defaults.removePersistentDomain(forName: defaultsName)
        }
        command("\t", modifiers: [.control, .shift], code: 48, window: second.window!)
        try await waitUntil { first.window!.isKeyWindow }
        await reader.suspend(chapters: false, lookups: true)
        first.window!.makeFirstResponder(first.workspace.verses.table)
        sendKey("\r", code: 36, window: first.window!)
        try await waitUntil { await reader.hasLookup }
        second.workspace.render()
        precondition(second.workspace.stopButton.isEnabled && second.workspace.loadingLabel.stringValue == "Projecting…")
        command("\t", modifiers: .control, code: 48, window: first.window!)
        try await waitUntil { second.window!.isKeyWindow }
        second.workspace.focusSearch(nil)
        sendKey("\u{1b}", code: 53, window: second.window!)
        await reader.release()
        try await settle(second.workspace)
        precondition(live.projector.projectionOwner == nil && !live.isProjecting && opens == 0,
                     "Escape in another tab cancels a pending search-result projection")

        await reader.suspend(chapters: true, lookups: false)
        second.workspace.search.field.stringValue = "John 4:2"
        second.workspace.search.field.sendAction(second.workspace.search.field.action, to: second.workspace.search.field.target)
        try await waitUntil { await reader.hasChapter }
        command("\t", modifiers: [.control, .shift], code: 48, window: second.window!)
        try await waitUntil { first.window!.isKeyWindow }
        sendKey("\u{1b}", code: 53, window: first.window!)
        await reader.release()
        try await settle(second.workspace)
        precondition(second.workspace.navigation.navigation.reference == VerseReference(book: "John", chapter: 4, verse: 2))
        precondition(live.projector.projectionOwner == nil && !live.isProjecting && opens == 0,
                     "Escape stops pending output without canceling another tab's chapter load")
        reviewLog("PASS window-dispatched Escape: cross-tab pending search/verse cancellation, shared loading/Stop controls, late database completion cannot reopen output")
    }
    @MainActor static func checkReviewFocusGuard(window: NSWindow) throws {
        for (name, object) in [(NSApplication.didResignActiveNotification, NSApplication.shared as AnyObject),
                               (NSWindow.didResignKeyNotification, window as AnyObject)] {
            // An isolated center simulates switching away and back without
            // changing the real application's activation or key window.
            let notifications = NotificationCenter()
            let focusGuard = ReviewFocusGuard(window: window, notifications: notifications)
            defer { focusGuard.stop() }
            notifications.post(name: name, object: NSObject())
            try focusGuard.check()
            notifications.post(name: name, object: object)
            notifications.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            notifications.post(name: NSWindow.didBecomeKeyNotification, object: window)
            let detected: Bool
            do { try focusGuard.check(); detected = false }
            catch { detected = true }
            precondition(detected && NSApp.isActive && window.isKeyWindow,
                         "Focus review must remember interruptions even after returning to the fixture")
        }
        reviewLog("PASS focus review guard: app/window interruptions stay recorded after returning to the fixture")
    }
    @MainActor static func waitUntil(_ predicate: () async throws -> Bool,
                                     diagnostic: () -> String = { "Native asynchronous event did not complete" },
                                     file: StaticString = #file, line: UInt = #line) async throws {
        for _ in 0..<200 {
            if try await predicate() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw ReviewFailure(description: "\(file):\(line): \(diagnostic())")
    }
    @MainActor static func checkSearchModeControls(_ workspace: MainWorkspaceController, window: NSWindow, output: URL) async throws {
        let focusGuard = ReviewFocusGuard(window: window)
        defer { focusGuard.stop() }
        guard let group = workspace.searchModeToolbarItem,
              window.toolbar?.items.contains(where: { $0 === group }) == true else {
            throw ReviewFailure(description: "Search modes must use the native toolbar group")
        }
        let editingAudit = ReviewSearchEditingAudit(field: workspace.search.field)
        defer { editingAudit.stop() }
        let searchHelp = workspace.search.field.accessibilityHelp()
        precondition(searchHelp != nil && workspace.search.field.toolTip == searchHelp)
        func modeButton(in node: Any, title: String, visited: inout Set<ObjectIdentifier>) -> NSAccessibilityProtocol? {
            guard let object = node as? NSObject, visited.insert(ObjectIdentifier(object)).inserted else { return nil }
            let element = object as? NSAccessibilityProtocol
            if let element, element.accessibilityRole() == .radioButton,
               element.accessibilityLabel() == title || element.accessibilityTitle() == title { return element }
            let children: [Any]
            if let window = object as? NSWindow { children = window.accessibilityChildren() ?? [] }
            else if let view = object as? NSView { children = view.accessibilityChildren() ?? [] }
            else if let cell = object as? NSCell { children = cell.accessibilityChildren() ?? [] }
            else { children = element?.accessibilityChildren() ?? [] }
            for child in children {
                if let match = modeButton(in: child, title: title, visited: &visited) { return match }
            }
            return nil
        }
        func clickMode(_ mode: SearchMode) throws {
            let index = SearchMode.allCases.firstIndex(of: mode)!
            var visited = Set<ObjectIdentifier>()
            guard let button = modeButton(in: window, title: group.subitems[index].title, visited: &visited) else {
                throw ReviewFailure(description: "Search-mode segment has no accessible click target")
            }
            let rect = workspace.view.convert(window.convertFromScreen(button.accessibilityFrame()), from: nil)
            click(workspace.view, rect: rect, window: window)
        }
        var repeatedSelections = 0
        let observation = group.observe(\.selectedIndex, options: [.old, .new]) { _, change in
            MainActor.assumeIsolated {
                if change.oldValue == change.newValue { repeatedSelections += 1 }
            }
        }
        defer { observation.invalidate() }
        let revision = workspace.projector.revision
        for (name, appearance, width) in [("light", NSAppearance.Name.aqua, CGFloat(1440)),
                                           ("dark-compact", .darkAqua, CGFloat(1000))] {
            window.appearance = NSAppearance(named: appearance)
            window.setContentSize(NSSize(width: width, height: 760))
            workspace.focusSearch(nil)
            try await settle(workspace)
            try focusGuard.check()
            let endings = editingAudit.endings
            let interaction = workspace.search.interactionRevision
            let activeEditor = workspace.search.field.currentEditor()
            workspace.focusSearch(nil)
            try focusGuard.check()
            precondition(editingAudit.endings == endings && workspace.search.field.currentEditor() === activeEditor,
                         "Focusing an active search must leave its native editing session alone")
            precondition(workspace.search.interactionRevision > interaction,
                         "An explicit focus request must supersede pending submission focus without relying on editing teardown")
            for mode in [SearchMode.wordSearch, .phraseSearch, .verseReference] {
                try focusGuard.check()
                let editor = workspace.search.field.currentEditor()
                if mode == .phraseSearch, let editor = editor as? NSTextView {
                    editor.insertText("unfinished words", replacementRange: editor.selectedRange())
                    precondition(!workspace.draft.isEmpty)
                }
                let segment = SearchMode.allCases.firstIndex(of: mode)!
                let modeEndings = editingAudit.endings
                try clickMode(mode)
                try await settle(workspace)
                try focusGuard.check()
                precondition(workspace.searchMode == mode && group.selectedIndex == segment,
                             "One native click must select the search mode")
                precondition(workspace.draft.isEmpty && workspace.search.field.stringValue.isEmpty)
                precondition(workspace.search.field.recentsAutosaveName == AppDefaultsKey.searchRecents + "." + mode.rawValue)
                guard let activeEditor = workspace.search.field.currentEditor(), window.firstResponder === activeEditor else {
                    throw ReviewFailure(description: "A search-mode click must keep keyboard focus in Search")
                }
                // A changed native placeholder may restart editing. Preserve
                // keyboard focus and require unchanged snapshots to stay silent.
                reviewLog("Search mode \(mode): \(editingAudit.endings - modeEndings) native editing endings during placeholder change")
                let example = mode == .verseReference ? "John 3:16" : mode == .wordSearch ? "faith AND hope" : "in the beginning"
                precondition(workspace.search.field.placeholderString == example)
                precondition(workspace.search.field.accessibilityHelp() == searchHelp && workspace.search.field.toolTip == searchHelp,
                             "Mode selection must leave the search control's static help unchanged")
                precondition(group.subitems[segment].toolTip?.contains(example) == true)
                let snapshotEndings = editingAudit.endings
                for _ in 0..<3 { workspace.render() }
                precondition(editingAudit.endings == snapshotEndings, "Unchanged snapshots must not validate or restart search editing")
                precondition(workspace.search.field.currentEditor() === activeEditor && window.firstResponder === activeEditor)
                window.displayIfNeeded()
            }
            workspace.focus(.books)
            precondition(workspace.search.field.currentEditor() == nil)
            try clickMode(.wordSearch)
            try await settle(workspace)
            try focusGuard.check()
            guard let editor = workspace.search.field.currentEditor(), window.firstResponder === editor,
                  workspace.searchMode == .wordSearch else {
                throw ReviewFailure(description: "A mode click from the books outline must begin native search editing")
            }
            let frame = window.contentView!.superview!
            let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)!
            frame.cacheDisplay(in: frame.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("search-modes-" + name + ".png"))
        }
        reviewLog("Search-mode diagnostic: \(repeatedSelections) unchanged selection writes")
        guard repeatedSelections == 0 else {
            throw ReviewFailure(description: "Snapshots rewrote the unchanged search-mode selection \(repeatedSelections) times")
        }
        precondition(workspace.projector.revision == revision, "Changing search mode must not publish")
        reviewLog("PASS native search modes: system toolbar group, window-dispatched Ref/Words/Phrase clicks, empty/populated drafts, mode-specific placeholders, retained Search focus, focus from books, explicit focus revision, per-mode recents, silent snapshots, light/dark compact toolbar")
    }

    @MainActor static func checkDelayedSearchFocus(output: URL) async throws {
        let reader = ReviewBibleGate()
        await reader.suspend(chapters: false, lookups: false, searches: true)
        let defaultsName = "ViewTheWord.DelayedSearchReview"
        let defaults = UserDefaults(suiteName: defaultsName)!
        defaults.set(true, forKey: AppDefaultsKey.showOnlyPrimary)
        let live = LiveProjectionController(library: BibleLibrary(preloadedURLs: [output.appendingPathComponent("ENG_TEST.bible")]), defaults: defaults, projectionDisplays: reviewProjectionDisplays())
        live.nativeWindowFactory = { _, _, _ in nil }
        let tabs = PassageTabsController(liveProjection: live,
            history: HistoryStore(fileURL: output.appendingPathComponent("focus-history.json")),
            bookmarks: BookmarkStore(fileURL: output.appendingPathComponent("focus-bookmarks.json")), savesFrames: false,
            navigationFactory: { VerseTargetModel(readerFactory: { _ in reader }) })
        let controller = tabs.open()
        let subject = controller.workspace
        let window = controller.window!
        positionFixtureWindow(window)
        // A second fixture window can be presented while LaunchServices is
        // still settling the first. Use the same activation handshake as startup.
        for attempt in 0..<1000 {
            if NSApp.isActive && window.isKeyWindow { break }
            if attempt % 10 == 0 {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard NSApp.isActive && window.isKeyWindow else {
            throw ReviewFailure(description: "Delayed-search fixture failed to activate: active=\(NSApp.isActive), key=\(NSApp.keyWindow?.title ?? "none"), visible=\(window.isVisible)")
        }
        let focusGuard = ReviewFocusGuard(window: window)
        var focusScenario = "initial"
        func searchEditor() async throws -> NSTextView {
            try await waitUntil({
                try focusGuard.check()
                guard let editor = subject.search.field.currentEditor() as? NSTextView else { return false }
                return window.isKeyWindow && window.firstResponder === editor
            }, diagnostic: { "Search editor unavailable during \(focusScenario): key=\(window.isKeyWindow), active=\(NSApp.isActive), responder=\(String(describing: window.firstResponder)), editor=\(String(describing: subject.search.field.currentEditor()))" })
            return subject.search.field.currentEditor() as! NSTextView
        }
        func focusSearch(_ action: () -> Void) async throws -> NSTextView {
            // A field editor can exist before the toolbar finishes entering
            // search. Let its focus/expansion animation finish before typing
            // or releasing the suspended search completion.
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                NSAnimationContext.runAnimationGroup { _ in
                    action()
                    window.contentView?.superview?.layoutSubtreeIfNeeded()
                } completionHandler: {
                    continuation.resume()
                }
            }
            return try await searchEditor()
        }
        func submitWithReturn() {
            // Dispatch through NSApplication's event loop. Direct window calls
            // from this async task bypass the application's native event handling.
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            NSApp.postEvent(event, atStart: false)
        }
        defer {
            focusGuard.stop()
            for tab in tabs.windows { tab.close() }
            tabs.shutdown()
            defaults.removePersistentDomain(forName: defaultsName)
        }
        for mode in [SearchMode.wordSearch, .phraseSearch] {
            for action in ["unchanged", "refocus", "edit", "edit back", "move focus", "leave and return"] {
                focusScenario = "\(mode) \(action)"
                var editor = try await focusSearch {
                    if subject.searchMode != mode { subject.changeSearchMode(mode) }
                    else { subject.focusSearch(nil) }
                }
                editor.selectAll(nil)
                editor.insertText("hope", replacementRange: editor.selectedRange())
                submitWithReturn()
                try await waitUntil { try focusGuard.check(); return await reader.hasSearch }
                let submittedRevision = subject.search.interactionRevision
                switch action {
                case "refocus", "edit", "edit back":
                    // Return can end field editing. Command-L starts the user's
                    // next draft through the real toolbar responder command.
                    editor = try await focusSearch {
                        command("l", modifiers: .command, code: 37, window: window)
                    }
                    if action == "refocus" { break }
                    editor.selectAll(nil)
                    editor.insertText("faith", replacementRange: editor.selectedRange())
                    if action == "edit back" {
                        editor.selectAll(nil)
                        editor.insertText("hope", replacementRange: editor.selectedRange())
                    }
                case "move focus", "leave and return":
                    subject.focus(.books)
                    if action == "leave and return" {
                        editor = try await focusSearch { subject.focusSearch(nil) }
                    }
                default: break
                }
                await reader.release()
                try await settle(subject)
                try focusGuard.check()
                precondition(subject.verses.rows.count == 3)
                switch action {
                case "unchanged":
                    guard window.firstResponder === subject.verses.table else {
                        throw ReviewFailure(description: "An unchanged \(mode) submission did not focus results: revision=\(subject.search.interactionRevision)/\(submittedRevision), responder=\(String(describing: window.firstResponder))")
                    }
                case "move focus":
                    precondition(window.firstResponder === subject.books.outline, "A pending search must respect newer focus")
                default:
                    precondition(window.firstResponder === editor, "\(mode) completion must preserve the editor after \(action)")
                    precondition(subject.draft == (action == "edit" ? "faith" : "hope"))
                }
            }
        }
        await reader.setReadFailure(true)
        for mode in SearchMode.allCases {
            focusScenario = "\(mode) failure"
            let editor = try await focusSearch {
                if subject.searchMode != mode { subject.changeSearchMode(mode) }
                else { subject.focusSearch(nil) }
            }
            editor.selectAll(nil)
            let draft = mode == .verseReference ? "John 3:16" : "hope"
            editor.insertText(draft, replacementRange: editor.selectedRange())
            await reader.suspend(chapters: true, lookups: false, searches: true)
            submitWithReturn()
            try await waitUntil {
                try focusGuard.check()
                if mode == .verseReference { return await reader.hasChapter }
                return await reader.hasSearch
            }
            await reader.release()
            try await settle(subject)
            try focusGuard.check()
            precondition(subject.navigation.message != nil && subject.draft == draft)
            precondition(window.firstResponder !== subject.verses.table, "Failed submissions must not focus stale rows")
            precondition(subject.history.entries.isEmpty && live.projector.projectionOwner == nil,
                         "Failed submissions must not record history or publish")
        }
        reviewLog("PASS delayed Words/Phrase search: Return focuses results only without newer edits, Command-L, or focus changes")
        reviewLog("PASS failed Ref/Words/Phrase submissions: visible errors, preserved draft/focus, no history or publication")
    }

    @MainActor static func checkQueuedLibraryAlerts(output: URL) async throws {
        let library = BibleLibrary(preloadedURLs: [], importer: { url, _, replace in
            if url.lastPathComponent.contains("EXISTING") && !replace {
                throw BibleImportError.bibleAlreadyExists(url.lastPathComponent)
            }
            if url.lastPathComponent.contains("INVALID") { throw CocoaError(.fileReadCorruptFile) }
            return url
        })
        let defaultsName = "ViewTheWord.QueuedImportsReview"
        let defaults = UserDefaults(suiteName: defaultsName)!
        let live = LiveProjectionController(library: library, defaults: defaults, projectionDisplays: reviewProjectionDisplays())
        live.nativeWindowFactory = { _, _, _ in nil }
        let tabs = PassageTabsController(liveProjection: live,
            history: HistoryStore(fileURL: output.appendingPathComponent("import-history.json")),
            bookmarks: BookmarkStore(fileURL: output.appendingPathComponent("import-bookmarks.json")), savesFrames: false)
        let inactive = tabs.open()
        let active = tabs.open(after: inactive)
        let window = active.window!
        positionFixtureWindow(window)
        try await waitUntil { window.isKeyWindow }
        defer {
            for tab in tabs.windows { tab.close() }
            tabs.shutdown()
            defaults.removePersistentDomain(forName: defaultsName)
        }
        for name in ["FIRST", "EXISTINGCANCEL", "EXISTINGREPLACE", "INVALID", "LAST"] {
            library.importFile(output.appendingPathComponent("ENG_\(name).bible"), presenter: .main)
        }
        for (name, response) in [("FIRST", NSApplication.ModalResponse.alertFirstButtonReturn),
                                 ("EXISTINGCANCEL", .alertSecondButtonReturn), ("EXISTINGREPLACE", .alertFirstButtonReturn),
                                 ("EXISTINGREPLACE", .alertFirstButtonReturn), ("INVALID", .alertFirstButtonReturn),
                                 ("LAST", .alertFirstButtonReturn)] {
            try await waitUntil { window.attachedSheet != nil }
            let alert = library.alert(for: .main)!
            precondition(alert.message.contains(name), "Each queued result must retain its file identity")
            precondition(inactive.window!.attachedSheet == nil, "Only the active tab may present a library alert")
            window.endSheet(window.attachedSheet!, returnCode: response)
            try await waitUntil { library.alert(for: .main)?.id != alert.id }
        }
        precondition(!library.isImporting && library.alerts.isEmpty)
        precondition(Set(library.urls.map(\.lastPathComponent)) == ["ENG_FIRST.bible", "ENG_EXISTINGREPLACE.bible", "ENG_LAST.bible"])
        reviewLog("PASS queued import sheets: all files, explicit Replace/Cancel, failures continue, one active-tab presenter")
    }


    @MainActor private static func checkProfileCreation(_ outputs: ManageOutputsController, window: NSWindow) async throws {
        let live = outputs.live
        outputs.selectProfile(NativeOutputProfile.audienceID)
        await Task.yield()
        NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
        try await waitUntil { NSApp.isActive && window.isKeyWindow }
        let focus = ReviewFocusGuard(window: window)
        defer { focus.stop() }
        let profileNameField = outputs.profileEditor!.nameField
        precondition(window.makeFirstResponder(profileNameField))
        let profileNameEditor = profileNameField.currentEditor() as! NSTextView
        profileNameEditor.selectAll(nil)
        profileNameEditor.insertText("Audience edited", replacementRange: profileNameEditor.selectedRange())
        window.contentView?.layoutSubtreeIfNeeded()
        let assignments = live.outputs.destinations
        try focus.check()
        // Exercise AppKit activation with the real name editor still active.
        // Pointer input for this compact image button is checked in inspection.
        outputs.addProfileButton.performClick(nil)
        let copyID = outputs.profileEditor!.profileID
        guard copyID != NativeOutputProfile.audienceID,
              live.outputs.profile(NativeOutputProfile.audienceID)?.name == "Audience edited",
              live.outputs.profile(copyID)?.name == "Audience edited Copy",
              live.outputs.destinations == assignments else {
            throw ReviewFailure(description: "The Profiles list + action must finish the name draft, add/select its copy, and retain assignments: selected=\(copyID), source=\(live.outputs.profile(NativeOutputProfile.audienceID)?.name ?? "missing"), copy=\(live.outputs.profile(copyID)?.name ?? "missing"), assignmentsRetained=\(live.outputs.destinations == assignments)")
        }
        var original = live.outputs.profile(NativeOutputProfile.audienceID)!, copy = live.outputs.profile(copyID)!
        original.name = "Audience"; copy.name = "Audience Copy"
        precondition(live.outputs.updateProfile(original) == nil && live.outputs.updateProfile(copy) == nil)
        reviewLog("PASS Profiles list +: native activation commits the name draft, selects an independent copy, and retains output assignments")
    }

    @MainActor private static func checkOutputListActions(_ outputs: ManageOutputsController, window: NSWindow) async throws {
        let live = outputs.live, original = outputs.live.outputs.configuration
        precondition(outputs.addOutputButton.image != nil)
        outputs.addOutputButton.performClick(nil)
        let added = live.outputs.destinations.last!
        precondition(added.native != nil && !added.enabled && outputs.defaultButton.isEnabled)
        window.contentView?.layoutSubtreeIfNeeded()
        let list = outputs.table.enclosingScrollView!
        let listFrame = list.convert(list.bounds, to: outputs.view)
        func alignmentFrame(_ button: NSButton) -> NSRect {
            button.superview!.convert(button.alignmentRect(forFrame: button.frame), to: outputs.view)
        }
        let addFrame = alignmentFrame(outputs.addOutputButton)
        let defaultFrame = alignmentFrame(outputs.defaultButton)
        precondition(abs(addFrame.minX - listFrame.minX) < 1 && abs(defaultFrame.maxX - listFrame.maxX) < 1)
        precondition(outputs.table.focusRingType == .none && list.focusRingType == .none)
        for button in [outputs.addOutputButton, outputs.removeOutputButton, outputs.defaultButton] {
            let alignment = button.alignmentRect(forFrame: button.frame)
            guard button.controlSize == .small && button.bezelStyle == .rounded && alignment.height > 0,
                  button.frame.width >= button.intrinsicContentSize.width - 1 else {
                throw ReviewFailure(description: "Footer control has inconsistent native alignment: \(button.accessibilityLabel() ?? button.title), size=\(button.controlSize.rawValue), frame=\(button.frame), alignment=\(alignment), intrinsic=\(button.intrinsicContentSize)")
            }
        }
        precondition(window.makeFirstResponder(outputs.nameField))
        let editor = outputs.nameField.currentEditor() as! NSTextView
        editor.selectAll(nil); editor.insertText("Default draft", replacementRange: editor.selectedRange())
        click(outputs.defaultButton, rect: outputs.defaultButton.bounds, window: window)
        try await waitUntil { live.outputs.defaultDestination?.id == added.id }
        precondition(live.outputs.defaultDestination?.name == "Default draft" && live.outputs.defaultDestination?.enabled == false)
        precondition(outputs.defaultButton.title == "Default" && !outputs.defaultButton.isEnabled)
        precondition(live.nativeOutputs.isEmpty && live.projector.projection == nil && live.source == nil)
        click(outputs.removeOutputButton, rect: outputs.removeOutputButton.bounds, window: window)
        try await waitUntil { live.outputs.destination(added.id) == nil }
        precondition(live.outputs.defaultDestination == nil)
        live.outputs.setDefaultDestination(original.defaultDestinationID); outputs.reload()
        precondition(live.outputs.configuration == original)
        outputs.selectProfile(NativeOutputProfile.audienceID)
        precondition(outputs.addOutputButton.isHiddenOrHasHiddenAncestor && !outputs.addProfileButton.isHiddenOrHasHiddenAncestor)
        outputs.selectDestination(original.destinations[0].id)
        window.contentView?.layoutSubtreeIfNeeded()
        precondition(!outputs.addOutputButton.isHiddenOrHasHiddenAncestor && outputs.addProfileButton.isHiddenOrHasHiddenAncestor)
        precondition(alignmentFrame(outputs.addOutputButton).height > 0)
        precondition(abs(alignmentFrame(outputs.defaultButton).maxX - listFrame.maxX) < 1)
        reviewLog("PASS output footer: aligned native + / minus / Make Default, real name-editor commit, disabled default, removal to None, and retained mode-specific footers without an outer focus ring")
    }

    @MainActor private static func checkNativeOutputActions(_ outputs: ManageOutputsController, window: NSWindow) async throws {
        let live = outputs.live, destination = live.outputs.destinations.first { $0.native != nil }!
        let original = live.outputs.profile(destination.native!.profileID)!
        let assignments = live.outputs.destinations
        outputs.selectDestination(destination.id)
        window.contentView?.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let buttons = descendants(outputs.view).compactMap { $0 as? NSButton }
        func button(_ title: String) -> NSButton { buttons.first { $0.title == title }! }
        for (picker, titles) in [(outputs.monitorPicker, ["Identify", "Name Monitor…"]),
                                 (outputs.profilePicker, ["Edit Profile…", "Clear Background"])] {
            let first = button(titles[0]), second = button(titles[1])
            let pickerFrame = picker.convert(picker.bounds, to: outputs.view)
            let firstFrame = first.convert(first.bounds, to: outputs.view)
            let secondFrame = second.convert(second.bounds, to: outputs.view)
            precondition(abs(firstFrame.minX - pickerFrame.minX) < 1 && firstFrame.maxY < pickerFrame.minY,
                         "Supporting actions must sit directly below their own picker at its leading edge")
            precondition(abs(firstFrame.width - secondFrame.width) < 1 && abs(firstFrame.height - secondFrame.height) < 1)
            precondition(abs(secondFrame.minX - firstFrame.maxX - 8) < 1)
            for action in [first, second] {
                precondition(action.controlSize == .small && action.font == .systemFont(ofSize: NSFont.systemFontSize(for: .small)))
            }
        }
        let clear = button("Clear Background")
        clear.performClick(nil)
        try await waitUntil { live.outputs.profile(original.id)?.transparent == true && !clear.isEnabled }
        precondition(live.outputs.destinations == assignments && live.projector.projection == nil)
        precondition(live.outputs.updateProfile(original) == nil); live.refreshPreferences(); outputs.reload()
        button("Edit Profile…").performClick(nil)
        precondition(outputs.profileEditor?.profileID == original.id)
        reviewLog("PASS native output actions: aligned picker groups, equal intrinsic Small buttons, shared-profile transparency and Edit Profile")
    }

    @MainActor private static func checkReusedProfileEditing(_ outputs: ManageOutputsController, window: NSWindow) async throws {
        let live = outputs.live
        let audience = live.outputs.profile(NativeOutputProfile.audienceID)!, confidence = live.outputs.profile(NativeOutputProfile.confidenceID)!
        let revision = live.projector.revision, assignments = live.outputs.destinations
        outputs.selectProfile(audience.id)
        let form = outputs.profileEditor!, slider = form.rows[0].slider
        precondition(window.makeFirstResponder(form.nameField))
        let editor = form.nameField.currentEditor() as! NSTextView
        editor.selectAll(nil); editor.insertText("Audience draft", replacementRange: editor.selectedRange())
        outputs.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        precondition(outputs.profileEditor === form && form.profileID == confidence.id && form.rows[0].slider === slider)
        precondition(live.outputs.profile(audience.id)?.name == "Audience draft" && live.outputs.profile(confidence.id)?.name == confidence.name)
        slider.doubleValue = 91; slider.sendAction(slider.action, to: slider.target)
        precondition(live.outputs.profile(confidence.id)?.verse.size == 91 && live.outputs.profile(audience.id)?.verse.size == audience.verse.size)
        precondition(live.outputs.updateProfile(audience) == nil && live.outputs.updateProfile(confidence) == nil)
        outputs.selectDestination(assignments[0].id)
        outputs.selectProfile(audience.id)
        precondition(outputs.profileEditor === form && form.nameField.stringValue == audience.name && slider.doubleValue == audience.verse.size)
        precondition(live.outputs.destinations == assignments && live.projector.revision == revision && live.source == nil)
        reviewLog("PASS reused profile form: real field-editor draft commits to its original UUID; rebound slider edits only the selected profile; navigation preserves output")
    }

    @MainActor static func checkEmptyOutputSettings(output: URL, sources: BibleSources) async throws {
        let suite = "ViewTheWord.EmptyOutputSettingsReview"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let library = BibleLibrary(preloadedURLs: [sources.primary, sources.secondary!])
        let live = LiveProjectionController(library: library, defaults: defaults, projectionDisplays: reviewProjectionDisplays())
        for destination in live.outputs.destinations { live.outputs.remove(destination.id) }
        let settings = SettingsWindowController(library: library, liveProjection: live)
                let window = settings.window!
        positionFixtureWindow(window)
        defer { settings.close(); live.shutdown(); defaults.removePersistentDomain(forName: suite) }
        settings.showWindow(nil)
        try await waitUntil { window.isKeyWindow }
        let outputs = settings.settings.outputs
        func checkSize(_ expected: NSSize) throws {
            let size = window.contentLayoutRect.size
            guard size.width >= 780, size.height >= 580,
                  abs(size.width - expected.width) < 1, abs(size.height - expected.height) < 1 else {
                throw ReviewFailure(description: "Empty Outputs changed Settings size: expected \(expected), got \(size)")
            }
        }
        func capture(_ name: String) throws {
            let frame = window.contentView!.superview!
            let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)!
            frame.cacheDisplay(in: frame.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("settings-empty-outputs-\(name).png"))
        }
        func checkEmptyAndLibrary(_ size: NSSize, captureName: String? = nil) async throws {
            // Let AppKit perform its normal display pass. Do not force layout
            // or resize between tab changes: either would mask this regression.
            try await Task.sleep(nanoseconds: 100_000_000)
            try checkSize(size)
            precondition(outputs.table.numberOfRows == 0 && outputs.addOutputButton.isEnabled &&
                         !outputs.removeOutputButton.isEnabled && !outputs.defaultButton.isEnabled)
            if let captureName { try capture(captureName) }
            settings.settings.selectedTabViewItemIndex = 1
            try await Task.sleep(nanoseconds: 100_000_000)
            try checkSize(size)
            let pane = settings.settings.bibleLibrary
            guard pane.importButton.window === window, !pane.importButton.visibleRect.isEmpty,
                  !pane.removeButton.visibleRect.isEmpty, pane.table.numberOfRows == 2,
                  pane.table.visibleRect.width > 500, pane.table.visibleRect.height > 300,
                  pane.table.rowView(atRow: 0, makeIfNecessary: false) != nil else {
                throw ReviewFailure(description: "Bible Library did not lay out its translations immediately after empty Outputs")
            }
            if let captureName { try capture("library-" + captureName) }
            settings.settings.selectedTabViewItemIndex = 0
            try await Task.sleep(nanoseconds: 100_000_000)
            try checkSize(size)
        }
        try await checkEmptyAndLibrary(NSSize(width: 820, height: 650))
        for (name, appearance, size) in [("light", NSAppearance.Name.aqua, NSSize(width: 820, height: 650)),
                                         ("dark-compact", .darkAqua, NSSize(width: 780, height: 580)),
                                         ("dark-large", .darkAqua, NSSize(width: 920, height: 720))] {
            window.appearance = NSAppearance(named: appearance)
            window.setContentSize(size)
            try await checkEmptyAndLibrary(size, captureName: name)
        }
        let size = window.contentLayoutRect.size
        outputs.selectProfile(NativeOutputProfile.audienceID)
        try await Task.sleep(nanoseconds: 100_000_000)
        outputs.section.selectedSegment = 0
        NSApp.sendAction(outputs.section.action!, to: outputs.section.target, from: outputs.section)
        try await checkEmptyAndLibrary(size)
        outputs.addOutputButton.performClick(nil)
        try await Task.sleep(nanoseconds: 100_000_000)
        precondition(live.outputs.destinations.count == 1 && outputs.removeOutputButton.isEnabled)
        click(outputs.removeOutputButton, rect: outputs.removeOutputButton.bounds, window: window)
        try await checkEmptyAndLibrary(size)
        settings.close()
        // Reopening is a later user action, after AppKit finishes closing and
        // chooses the remaining passage window as key.
        try await Task.sleep(nanoseconds: 100_000_000)
        settings.showWindow(nil)
        try await waitUntil({ window.isKeyWindow }, diagnostic: { "Reopened empty Settings did not become key; active=\(NSApp.isActive), key=\(NSApp.keyWindow?.title ?? "none")" })
        try await checkEmptyAndLibrary(size)
        precondition(live.outputs.destinations.isEmpty && live.outputs.configuration.defaultDestinationID == nil &&
                     live.nativeOutputs.isEmpty && live.projector.projection == nil)
        reviewLog("PASS empty Outputs: initial/reopened Settings, last native removal, Profiles round trip, retained normal/compact/large sizes, immediate Bible Library rows and actions, light/dark renders without resizing between tabs")
    }

    @MainActor static func checkNativeSettings(output: URL, sources: BibleSources, inspecting: Bool = false) async throws {
        let suite = "ViewTheWord.NativeSettingsReview"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let keys = [AppDefaultsKey.fontSizeVerse, AppDefaultsKey.fontSizeVerseRef, AppDefaultsKey.projectorPadding]
        for (key, value) in zip(keys, [149.0, 27.0, 59.0]) { defaults.set(value, forKey: key) }
        let imported = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ENG_REVIEW.bible")
        var catalog = [sources.primary, sources.secondary!, imported]
        let library = BibleLibrary(preloadedURLs: catalog, catalogProvider: { catalog })

        let monitorFixtures = (1...4).map { index in
            let identity = String(repeating: "\(index)", count: 8) + "-1111-1111-1111-111111111111"
            let size = index == 4 ? CGSize(width: 2560, height: 1440) : CGSize(width: 1920, height: 1080)
            return ProjectionMonitor(id: UInt32(index), identity: identity, name: index == 4 ? "DELL U3223QE" : "Same TV",
                                     frame: CGRect(origin: CGPoint(x: -10000, y: -10000), size: size))
        }
        let monitors = ProjectionDisplayManager(displays: { monitorFixtures })
        for (monitor, name) in zip(monitorFixtures, ["Front Left", "Front Right", "Lobby"]) { monitors.rename(monitor.target, to: name) }
        let live = LiveProjectionController(library: library, defaults: defaults, projectionDisplays: monitors)
        live.nativeWindowFactory = { _, _, _ in nil }
        let confidenceID = live.outputs.addNative()
        var confidence = live.outputs.destination(confidenceID)!
        confidence.name = "Confidence"
        confidence.assignment = .native(.init(monitor: monitorFixtures[0].target, profileID: NativeOutputProfile.confidenceID))
        precondition(live.outputs.update(confidence) == nil)
        let settings = SettingsWindowController(library: library, liveProjection: live)
        let window = settings.window!
        positionFixtureWindow(window)
        settings.showWindow(nil)
        defer { settings.close(); live.shutdown(); defaults.removePersistentDomain(forName: suite) }
        try await waitUntil { window.isKeyWindow }
        func descendants(_ controller: NSViewController) -> [NSViewController] { [controller] + controller.children.flatMap(descendants) }
        precondition(!descendants(settings.settings).contains { String(describing: type(of: $0)).contains("NSHostingController") })
        if !inspecting {
            let outputs = settings.settings.outputs
            try await checkOutputListActions(outputs, window: window)
            try await checkProfileCreation(outputs, window: window)
            try await checkNativeOutputActions(outputs, window: window)
            try await checkReusedProfileEditing(outputs, window: window)
            outputs.selectDestination(confidenceID)
            try await waitUntil { outputs.enabledButton.window === window }
            window.contentView?.layoutSubtreeIfNeeded()
            func clickCheckbox(_ button: NSButton) {
                click(button, rect: NSRect(x: 4, y: 0, width: 14, height: button.bounds.height), window: window)
            }
            clickCheckbox(outputs.enabledButton)
            try await waitUntil { live.outputs.destination(confidenceID)?.enabled == true }
            precondition(live.nativeOutputs[confidenceID] != nil && live.projector.projection == nil && !live.windowOpened,
                         "Enabling Confidence must start a clock before a verse is committed")
            outputs.reload(); window.contentView?.layoutSubtreeIfNeeded()
            clickCheckbox(outputs.standbyClockButton)
            try await waitUntil { live.outputs.profile(NativeOutputProfile.confidenceID)?.standby == .hidden }
            precondition(live.nativeOutputs[confidenceID] == nil && live.outputs.profile(NativeOutputProfile.confidenceID)?.standby == .hidden)
            outputs.reload(); window.contentView?.layoutSubtreeIfNeeded()
            clickCheckbox(outputs.standbyClockButton)
            try await waitUntil { live.outputs.profile(NativeOutputProfile.confidenceID)?.standby == .clock }
            precondition(live.nativeOutputs[confidenceID] != nil && live.projector.projectionOwner == nil,
                         "The native clock checkbox must reopen standby without publishing")
            precondition(window.makeFirstResponder(outputs.nameField))
            let nameEditor = outputs.nameField.currentEditor() as! NSTextView
            nameEditor.selectAll(nil)
            nameEditor.insertText("Confidence renamed", replacementRange: nameEditor.selectedRange())
            let audienceID = live.outputs.destinations[0].id
            let audienceName = live.outputs.destination(audienceID)!.name
            outputs.selectDestination(audienceID)
            precondition(live.outputs.destination(confidenceID)?.name == "Confidence renamed" &&
                         live.outputs.destination(audienceID)?.name == audienceName && outputs.nameField.stringValue == audienceName,
                         "Switching destinations must finish the actual name editor against its original destination")
            outputs.selectDestination(confidenceID)
            reviewLog("PASS Confidence clock: native checkbox starts before scripture, turns off its standalone window, and reopens without live ownership")
            reviewLog("PASS output name editing: field-editor draft remains with its original destination across selection changes")
        }
        for (name, dark) in [("light", false), ("dark", true)] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for pane in ["outputs", "confidence", "profiles", "library"] {
                settings.settings.selectedTabViewItemIndex = pane == "library" ? 1 : 0
                if pane == "outputs" { settings.settings.outputs.selectDestination(live.outputs.destinations[0].id) }
                if pane == "confidence" { settings.settings.outputs.selectDestination(confidenceID) }
                if pane == "profiles" { settings.settings.outputs.selectProfile(NativeOutputProfile.audienceID) }
                try await Task.sleep(nanoseconds: 100_000_000)
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                let frame = window.contentView!.superview!
                let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)!
                frame.cacheDisplay(in: frame.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("settings-\(pane)-\(name).png"))
            }
        }
        if inspecting {
            settings.settings.selectedTabViewItemIndex = 0
            settings.settings.outputs.selectProfile(NativeOutputProfile.audienceID)
            while window.isVisible { try await Task.sleep(nanoseconds: 200_000_000) }
            return
        }
        settings.settings.selectedTabViewItemIndex = 0
        settings.settings.outputs.selectProfile(NativeOutputProfile.audienceID)
        try await waitUntil { settings.settings.outputs.profileEditor?.rows.first?.slider.window === window }
        try await Task.sleep(nanoseconds: 100_000_000)
        window.contentView?.layoutSubtreeIfNeeded()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        try await waitUntil { window.isKeyWindow && NSApp.isActive }
        for (row, index) in zip(settings.settings.outputs.profileEditor!.rows, [0, 1, 2, 3]) {
            let slider = row.slider
            _ = slider.scrollToVisible(slider.bounds)
            window.contentView?.layoutSubtreeIfNeeded()
            func savedValue() -> Double {
                let profile = live.outputs.profile(NativeOutputProfile.audienceID)!
                return [profile.verse.size, profile.reference.size, profile.translationNames.size, profile.padding][index]
            }
            let before = savedValue()
            let target = slider.target
            let action = slider.action!
            var trackingActions = 0
            let audit = ReviewSliderAction { sender in
                NSApp.sendAction(action, to: target, from: sender)
                if slider.isTrackingMouse {
                    trackingActions += 1
                    precondition(savedValue() == before, "Tracking must keep the saved value unchanged until mouse-up")
                    precondition(row.valueLabel.stringValue == "\(Int(slider.doubleValue.rounded())) pts", "The readout must follow the tracked value")
                }
            }
            slider.target = audit
            slider.action = #selector(ReviewSliderAction.changed(_:))
            click(slider, rect: NSRect(x: slider.bounds.width * 0.85, y: 0, width: 1, height: slider.bounds.height), window: window)
            slider.target = target
            slider.action = action
            precondition(trackingActions > 0 && slider.doubleValue > before,
                         "The slider must receive the window-dispatched track click: actions=\(trackingActions), before=\(before), after=\(slider.doubleValue)")
            precondition(savedValue() == slider.doubleValue && slider.doubleValue.rounded() == slider.doubleValue)
            window.makeFirstResponder(slider)
            for modifiers: NSEvent.ModifierFlags in [[], .option] {
                for initial in [slider.minValue, ((slider.minValue + slider.maxValue) / 2).rounded(), slider.maxValue] {
                    slider.doubleValue = initial
                    slider.sendAction(slider.action, to: slider.target)
                    for (key, code, step) in [("\u{F702}", UInt16(123), -1.0), ("\u{F703}", 124, 1.0),
                                              ("\u{F700}", 126, 1.0), ("\u{F701}", 125, -1.0)] {
                        let expected = min(slider.maxValue, max(slider.minValue, slider.doubleValue + step))
                        sendKey(key, code: code, modifiers: modifiers, window: window)
                        precondition(slider.doubleValue == expected,
                                     "Arrow keys must move exactly one point within the range: expected=\(expected), actual=\(slider.doubleValue)")
                    }
                    precondition(savedValue() == slider.doubleValue,
                                 "Keyboard adjustments must save immediately")
                }
            }
        }
        let saved = live.outputs.profile(NativeOutputProfile.audienceID)!
        settings.close(); settings.showWindow(nil)
        precondition(live.outputs.profile(NativeOutputProfile.audienceID) == saved, "Reopening Settings must restore the saved profile")
        precondition(keys.map { defaults.double(forKey: $0) } == [149, 27, 59], "Profile editing must never update legacy global appearance keys")

        settings.settings.selectedTabViewItemIndex = 1
        let pane = settings.settings.bibleLibrary
        try await waitUntil { pane.table.numberOfRows == 3 }
        let sorted = catalog.sorted { $0.lastPathComponent < $1.lastPathComponent }
        pane.table.selectRowIndexes(IndexSet(integer: sorted.firstIndex(of: sources.primary)!), byExtendingSelection: false)
        precondition(!pane.removeButton.isEnabled, "Included translations cannot be removed")
        pane.table.selectRowIndexes(IndexSet(integer: sorted.firstIndex(of: imported)!), byExtendingSelection: false)
        precondition(pane.removeButton.isEnabled, "Imported translations can be removed")
        pane.removeButton.performClick(nil)
        try await waitUntil { window.attachedSheet != nil }
        window.endSheet(window.attachedSheet!, returnCode: .alertSecondButtonReturn)
        try await waitUntil { window.attachedSheet == nil }
        precondition(library.urls.contains(imported), "Cancel must retain the imported translation")
        catalog = []
        library.refresh()
        try await waitUntil { pane.table.numberOfRows == 0 }
        precondition(!pane.emptyLabel.isHidden && !pane.removeButton.isEnabled && pane.importButton.isEnabled)
        window.contentView?.layoutSubtreeIfNeeded()
        let frame = window.contentView!.superview!
        let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)!
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("settings-library-empty.png"))
        reviewLog("PASS native Manage Outputs: light/dark destinations and profiles, tracking drafts, one-point arrows and Option-arrows with range limits, keyboard commits, reopening, library selection, removal cancellation, empty catalog")
    }