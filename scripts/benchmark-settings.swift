import AppKit

extension NativeWorkspaceReview {
    /// Same main-thread actions before/after, including queued UI updates,
    /// AppKit constraints, intrinsic text sizes, layout and window display.
    @MainActor static func benchmarkSettings(output: URL) async throws {
        let suite = "ViewTheWord.SettingsBenchmark.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let monitors = (1...4).map { index in
            ProjectionMonitor(id: UInt32(index), identity: "\(String(repeating: String(index), count: 8))-1111-1111-1111-111111111111",
                              name: "Benchmark TV \(index)", frame: CGRect(x: -10000, y: -10000, width: 1920, height: 1080))
        }
        let displays = ProjectionDisplayManager(defaults: defaults, displays: { monitors })
        let library = BibleLibrary(preloadedURLs: [])
        let live = LiveProjectionController(library: library, defaults: defaults, projectionDisplays: displays)
        live.nativeWindowFactory = { _, _, _ in preconditionFailure("Settings navigation must not open output") }
        let nativeIDs = [live.outputs.destinations[0].id, live.outputs.addNative(), live.outputs.addNative()]
        for (index, id) in nativeIDs.enumerated() {
            var destination = live.outputs.destination(id)!
            destination.enabled = false
            destination.assignment = .native(.init(monitor: monitors[index].target, profileID: live.outputs.profiles[index].id))
            precondition(live.outputs.update(destination) == nil)
        }
        live.refreshPreferences()
        let settings = SettingsWindowController(library: library, liveProjection: live), window = settings.window!
        let manager = settings.settings.outputs
        settings.showWindow(nil)
        window.center(); NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
        defer { settings.close(); live.shutdown(); defaults.removePersistentDomain(forName: suite) }
        for _ in 0..<20 { await Task.yield() }
        func layout() {
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        layout()
        let original = live.outputs.configuration, revision = live.projector.revision
        var results: [[String: Any]] = []
        func measure(_ name: String, _ action: (Int) -> Void) async {
            var samples: [Double] = []
            for iteration in 0..<88 {
                let start = DispatchTime.now().uptimeNanoseconds
                action(iteration)
                for _ in 0..<12 { await Task.yield() }
                layout()
                let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                if iteration >= 8 { samples.append(milliseconds) }
            }
            samples.sort()
            let median = samples[samples.count / 2], p95 = samples[Int(Double(samples.count) * 0.95)]
            results.append(["action": name, "samples": samples.count, "median_ms": median, "p95_ms": p95])
            FileHandle.standardOutput.write(Data(String(format: "%@: median %.3f ms, p95 %.3f ms\n", name, median, p95).utf8))
        }
        await measure("Outputs / Profiles") { index in
            manager.section.selectedSegment = index % 2
            manager.section.sendAction(manager.section.action, to: manager.section.target)
        }
        manager.selectProfile(live.outputs.profiles[0].id); layout()
        await measure("Profile rows") { index in manager.table.selectRowIndexes(IndexSet(integer: index % 3), byExtendingSelection: false) }
        manager.selectDestination(nativeIDs[0]); layout()
        await measure("Native output rows") { index in manager.table.selectRowIndexes(IndexSet(integer: index % 3), byExtendingSelection: false) }
        await measure("Native status unchanged") { _ in live.objectWillChange.send() }
        await measure("Native destination switches") { index in manager.table.selectRowIndexes(IndexSet(integer: index % 3), byExtendingSelection: false) }
        manager.selectProfile(live.outputs.profiles[0].id); layout()
        settings.settings.selectedTabViewItemIndex = 1; layout()
        await measure("Status with Library") { _ in live.objectWillChange.send() }
        settings.close()
        await measure("Status closed Settings") { _ in live.objectWillChange.send() }
        precondition(live.outputs.configuration == original && live.projector.revision == revision)
        precondition(live.source == nil && live.nativeOutputs.isEmpty && !live.windowOpened)
        let labelIndex = CommandLine.arguments.firstIndex(of: "--benchmark-label")
        let label = labelIndex.flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil } ?? "latest"
        let data = try JSONSerialization.data(withJSONObject: ["label": label, "iterations": 80, "includes_layout_and_display": true, "results": results], options: [.prettyPrinted, .sortedKeys])
        try data.write(to: output.appendingPathComponent("settings-benchmark-\(label).json"))
    }
}
