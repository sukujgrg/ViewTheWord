import AppKit
import Combine
import SwiftUI
import XCTest
@testable import ViewTheWordCore

@MainActor private final class OutputInventory {
    var monitors: [ProjectionMonitor]
    init(_ monitors: [ProjectionMonitor]) { self.monitors = monitors }
}
@MainActor private final class OutputWindow: NSWindow {
    var frontCount = 0
    override func orderFrontRegardless() { frontCount += 1 }
}

@MainActor
final class OutputProfilesTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let suite = "OutputProfiles.\(UUID())"
        let isolated = UserDefaults(suiteName: suite)!
        addTeardownBlock { isolated.removePersistentDomain(forName: suite) }; return isolated
    }
    private func monitor(_ id: Int) -> ProjectionMonitor {
        ProjectionMonitor(id: UInt32(id), identity: "\(String(repeating: String(id), count: 8))-1111-1111-1111-111111111111", name: "TV \(id)", frame: CGRect(x: -10000 - id * 1000, y: -10000, width: 800, height: 450))
    }
    private func projection(_ text: String = "Committed primary", secondary: String? = "Committed secondary") -> PreparedProjection {
        let reference = VerseReference(book: "John", chapter: 3, verse: 16)!
        return PreparedProjection(pair: .init(reference: reference, primary: .init(reference: reference, verse: text), secondary: secondary.map { .init(reference: reference, verse: $0) }), sources: .init(primary: URL(fileURLWithPath: "/tmp/ENG_NIV.bible"), secondary: URL(fileURLWithPath: "/tmp/ENG_NLT.bible"), revision: 1), owner: .verseRowSelection(reference))!
    }
    private func settle() async { for _ in 0..<12 { await Task.yield() } }
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<200 { if condition() { return }; try await Task.sleep(nanoseconds: 5_000_000) }
        XCTFail("Output state did not settle")
    }
    private func assign(_ store: OutputConfigurationStore, _ id: UUID, to monitor: ProjectionMonitor?, profile: UUID, enabled: Bool = true) {
        var destination = store.destination(id)!; destination.enabled = enabled
        destination.assignment = .native(.init(monitor: monitor?.target, profileID: profile)); XCTAssertNil(store.update(destination))
    }
    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    func testSettingsNavigationReusesFormsWithoutChangingCommittedOutput() async throws {
        _ = NSApplication.shared
        let live = LiveProjectionController(defaults: defaults(), projectionDisplays: ProjectionDisplayManager(displays: { [self.monitor(1)] }))
        defer { live.shutdown() }
        live.nativeWindowFactory = { _, _, _ in nil }
        let audience = live.outputs.destinations[0].id, native = live.outputs.addNative()
        assign(live.outputs, audience, to: monitor(1), profile: NativeOutputProfile.audienceID)
        live.publishRow(projection(), from: UUID())
        let configuration = live.outputs.configuration, data = live.projector.projectorViewData, revision = live.projector.revision
        let source = live.source
        let manager = ManageOutputsController(live: live); _ = manager.view
        let nativeForm = manager.monitorPicker.superview
        manager.selectProfile(NativeOutputProfile.audienceID)
        let form = try XCTUnwrap(manager.profileEditor), slider = form.rows[0].slider
        for _ in 0..<3 {
            for profile in live.outputs.profiles {
                manager.selectProfile(profile.id)
                XCTAssertTrue(manager.profileEditor === form && form.rows[0].slider === slider)
                XCTAssertEqual(form.profileID, profile.id); XCTAssertEqual(form.rows[0].slider.doubleValue, profile.verse.size)
            }
            for id in [audience, native, audience] { manager.selectDestination(id) }
            XCTAssertTrue(manager.monitorPicker.superview === nativeForm)
        }
        await settle()
        let nativeOutputs = Set(live.nativeOutputs.keys)
        manager.pauseUpdates()
        manager.enabledButton.performClick(nil); manager.standbyClockButton.performClick(nil)
        let close = try XCTUnwrap(descendants(manager.view).compactMap { $0 as? NSButton }.first { $0.title == "Close This Output" })
        close.performClick(nil)
        XCTAssertEqual(Set(live.nativeOutputs.keys), nativeOutputs, "Late actions from hidden native controls must not stop output")
        manager.resumeUpdates()
        XCTAssertEqual(manager.enabledButton.state, .on)
        XCTAssertEqual(live.outputs.configuration, configuration)
        XCTAssertEqual(live.projector.projectorViewData, data); XCTAssertEqual(live.projector.revision, revision); XCTAssertEqual(live.source, source)
    }
    func testReusedProfileFormCommitsOriginalDraftAndIgnoresLateOrHiddenCallbacks() throws {
        let live = LiveProjectionController(defaults: defaults(), projectionDisplays: ProjectionDisplayManager(displays: { [] }))
        defer { live.shutdown() }
        let manager = ManageOutputsController(live: live); _ = manager.view
        manager.selectProfile(NativeOutputProfile.audienceID)
        let editor = try XCTUnwrap(manager.profileEditor)
        editor.controlTextDidBeginEditing(.init(name: NSControl.textDidBeginEditingNotification, object: editor.nameField))
        editor.nameField.stringValue = "Original draft"
        editor.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: editor.nameField))
        manager.selectProfile(NativeOutputProfile.confidenceID)
        XCTAssertTrue(manager.profileEditor === editor)
        XCTAssertEqual(live.outputs.profile(NativeOutputProfile.audienceID)?.name, "Original draft")
        editor.controlTextDidEndEditing(.init(name: NSControl.textDidEndEditingNotification, object: editor.nameField))
        XCTAssertEqual(live.outputs.profile(NativeOutputProfile.confidenceID)?.name, "Confidence")
        var callbackID: UUID?
        editor.onStandbyChanged = { id, _ in callbackID = id }
        editor.standbyClockButton.performClick(nil)
        XCTAssertEqual(callbackID, NativeOutputProfile.confidenceID)
        manager.selectDestination(live.outputs.destinations[0].id)
        let saved = live.outputs.configuration
        let slider = editor.rows[0].slider; slider.doubleValue = 99
        slider.sendAction(slider.action, to: slider.target)
        XCTAssertEqual(live.outputs.configuration, saved, "Detached forms must ignore callbacks")
        editor.represent(UUID())
        editor.controlTextDidEndEditing(.init(name: NSControl.textDidEndEditingNotification, object: editor.nameField))
        slider.sendAction(slider.action, to: slider.target)
        XCTAssertEqual(live.outputs.configuration, saved, "An unavailable binding cannot save through stale controls")
    }


    func testRemovingLastDestinationAndReopeningManagerShowsEmptyState() throws {
        let live = LiveProjectionController(defaults: defaults(), projectionDisplays: ProjectionDisplayManager(displays: { [] }))
        defer { live.shutdown() }
        let manager = ManageOutputsController(live: live); _ = manager.view
        manager.removeOutputButton.performClick(nil)
        XCTAssertTrue(live.outputs.destinations.isEmpty)
        XCTAssertFalse(manager.nameField.isDescendant(of: manager.view), "Removed destinations must not leave their editable form behind")
        func hasEmptyHint(_ manager: ManageOutputsController) -> Bool {
            descendants(manager.view).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Add an output to get started." }
        }
        XCTAssertTrue(hasEmptyHint(manager))
        let reopened = ManageOutputsController(live: live); _ = reopened.view
        XCTAssertTrue(hasEmptyHint(reopened), "An already-empty saved configuration also needs a usable empty state")
    }
    func testOutputFooterCommitsDraftsMarksDefaultsAndKeepsHiddenActionsInactive() throws {
        _ = NSApplication.shared
        let live = LiveProjectionController(defaults: defaults(), projectionDisplays: ProjectionDisplayManager(displays: { [] }))
        defer { live.shutdown() }
        let manager = ManageOutputsController(live: live); _ = manager.view
        let audience = live.outputs.destinations[0].id
        XCTAssertNotNil(manager.addOutputMenu.itemArray.first?.image)
        XCTAssertEqual(manager.addOutputMenu.accessibilityLabel(), "Add output")
        XCTAssertEqual(manager.removeOutputButton.accessibilityLabel(), "Remove output")
        XCTAssertEqual(manager.table.focusRingType, .none)
        XCTAssertEqual(manager.defaultButton.title, "Default"); XCTAssertFalse(manager.defaultButton.isEnabled)
        XCTAssertTrue(manager.addProfileButton.isHiddenOrHasHiddenAncestor)
        manager.controlTextDidBeginEditing(.init(name: NSControl.textDidBeginEditingNotification, object: manager.nameField))
        manager.nameField.stringValue = "Audience renamed"
        manager.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: manager.nameField))
        NSApp.sendAction(manager.addNativeItem.action!, to: manager.addNativeItem.target, from: manager.addNativeItem)
        let added = try XCTUnwrap(live.outputs.destinations.last)
        XCTAssertEqual(live.outputs.destination(audience)?.name, "Audience renamed", "Add must finish the original name draft before changing selection")
        XCTAssertNotNil(added.native); XCTAssertFalse(added.enabled)
        XCTAssertEqual(manager.defaultButton.title, "Make Default"); XCTAssertTrue(manager.defaultButton.isEnabled)
        manager.defaultButton.performClick(nil)
        XCTAssertEqual(live.outputs.defaultDestination?.id, added.id)
        XCTAssertFalse(live.outputs.defaultDestination!.enabled, "Choosing a disabled default must not enable it")
        XCTAssertEqual(manager.defaultButton.title, "Default"); XCTAssertFalse(manager.defaultButton.isEnabled)
        let savedDefault = live.outputs.configuration
        manager.defaultButton.performClick(nil)
        XCTAssertEqual(live.outputs.configuration, savedDefault, "Default is a one-way action, not an on/off toggle")
        let row = try XCTUnwrap(live.outputs.destinations.firstIndex { $0.id == added.id })
        let cell = try XCTUnwrap(manager.tableView(manager.table, viewFor: manager.table.tableColumns[0], row: row))
        XCTAssertTrue(cell.accessibilityLabel()?.hasSuffix(", Default") == true)
        let marker = descendants(cell).compactMap { $0 as? NSTextField }.first { $0.stringValue == "Default" }
        XCTAssertEqual(marker?.isHidden, false)
        let selected = live.outputs.defaultDestination!.id
        let saved = live.outputs.configuration
        manager.selectProfile(NativeOutputProfile.audienceID)
        XCTAssertTrue(manager.addOutputMenu.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(manager.defaultButton.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(manager.addProfileButton.isHiddenOrHasHiddenAncestor)
        NSApp.sendAction(manager.addNativeItem.action!, to: manager.addNativeItem.target, from: manager.addNativeItem)
        NSApp.sendAction(manager.removeOutputButton.action!, to: manager.removeOutputButton.target, from: manager.removeOutputButton)
        NSApp.sendAction(manager.defaultButton.action!, to: manager.defaultButton.target, from: manager.defaultButton)
        XCTAssertEqual(live.outputs.configuration, saved)
        manager.selectDestination(selected)
        XCTAssertFalse(manager.addOutputMenu.isHiddenOrHasHiddenAncestor)
        XCTAssertNotNil(manager.addOutputMenu.itemArray.first?.image, "The add icon must survive section reattachment")
        XCTAssertFalse(manager.removeOutputButton.isHiddenOrHasHiddenAncestor)
        manager.removeOutputButton.performClick(nil)
        XCTAssertNil(live.outputs.defaultDestination, "Removing the default must leave None, without choosing the next row")
        manager.pauseUpdates()
        let stopped = live.outputs.configuration
        NSApp.sendAction(manager.addNativeItem.action!, to: manager.addNativeItem.target, from: manager.addNativeItem)
        NSApp.sendAction(manager.defaultButton.action!, to: manager.defaultButton.target, from: manager.defaultButton)
        NSApp.sendAction(manager.removeOutputButton.action!, to: manager.removeOutputButton.target, from: manager.removeOutputButton)
        XCTAssertEqual(live.outputs.configuration, stopped)
        XCTAssertTrue(live.nativeOutputs.isEmpty); XCTAssertNil(live.source); XCTAssertNil(live.projector.projectionOwner)
    }
    func testNameDraftRemainsBoundToItsDestinationWhenSelectionChanges() {
        let live = LiveProjectionController(defaults: defaults(), projectionDisplays: ProjectionDisplayManager(displays: { [] }))
        defer { live.shutdown() }
        let first = live.outputs.destinations[0].id, second = live.outputs.addNative()
        let secondName = live.outputs.destination(second)!.name
        let manager = ManageOutputsController(live: live); _ = manager.view; manager.selectDestination(first)
        let delegate = manager as NSTextFieldDelegate
        delegate.controlTextDidBeginEditing?(.init(name: NSControl.textDidBeginEditingNotification, object: manager.nameField))
        manager.nameField.stringValue = "Edited Audience"
        delegate.controlTextDidChange?(.init(name: NSControl.textDidChangeNotification, object: manager.nameField))
        manager.selectDestination(second)
        delegate.controlTextDidEndEditing?(.init(name: NSControl.textDidEndEditingNotification, object: manager.nameField))
        XCTAssertEqual(live.outputs.destination(first)?.name, "Edited Audience")
        XCTAssertEqual(live.outputs.destination(second)?.name, secondName)
        XCTAssertEqual(manager.nameField.stringValue, secondName)
    }
    func testInvalidProfileNameShowsValidationAndRetainsTheSavedAppearance() {
        let preferences = defaults(), store = OutputConfigurationStore(defaults: preferences, displays: ProjectionDisplayManager(displays: { [] }))
        let original = store.profiles[0], editor = OutputProfileEditor(store: store, profileID: original.id)
        _ = editor.view
        let data = preferences.data(forKey: AppDefaultsKey.outputConfiguration)
        for invalid in ["   ", String(repeating: "x", count: 81)] {
            editor.controlTextDidBeginEditing(.init(name: NSControl.textDidBeginEditingNotification, object: editor.nameField))
            editor.nameField.stringValue = invalid
            editor.controlTextDidEndEditing(.init(name: NSControl.textDidEndEditingNotification, object: editor.nameField))
            XCTAssertEqual(store.profile(original.id), original); XCTAssertEqual(preferences.data(forKey: AppDefaultsKey.outputConfiguration), data)
            XCTAssertEqual(editor.nameField.stringValue, original.name)
            XCTAssertEqual(editor.validationLabel.stringValue, "Use a profile name with 1 to 80 characters.")
        }
        editor.controlTextDidBeginEditing(.init(name: NSControl.textDidBeginEditingNotification, object: editor.nameField))
        editor.nameField.stringValue = " Renamed profile "
        editor.controlTextDidEndEditing(.init(name: NSControl.textDidEndEditingNotification, object: editor.nameField))
        XCTAssertEqual(store.profile(original.id)?.name, "Renamed profile"); XCTAssertTrue(editor.validationLabel.stringValue.isEmpty)
    }

    func testAudienceAndLowerThirdCanOptIntoStandbyClockWithoutProjection() {
        for profile in [NativeOutputProfile.audience, .lowerThird] {
            let live = LiveProjectionController(defaults: defaults(), projectionDisplays: ProjectionDisplayManager(displays: { [self.monitor(1)] }))
            defer { live.shutdown() }; live.nativeWindowFactory = { _, _, _ in nil }
            let id = live.outputs.destinations[0].id
            assign(live.outputs, id, to: monitor(1), profile: profile.id)
            let manager = ManageOutputsController(live: live); _ = manager.view; manager.selectDestination(id)
            XCTAssertFalse(descendants(manager.view).compactMap { $0 as? NSButton }.contains { $0.title == "Show Standby Clock" })
            XCTAssertEqual(manager.standbyClockButton.state, .off, "Confidence is the only clock-on default")
            manager.standbyClockButton.performClick(nil)
            XCTAssertEqual(live.nativeOutputs[id]?.appearance.profile.standby, .clock)
            XCTAssertNil(live.projector.projection); XCTAssertNil(live.source); XCTAssertFalse(live.windowOpened)
            manager.standbyClockButton.performClick(nil)
            XCTAssertNil(live.nativeOutputs[id]); XCTAssertEqual(live.outputs.profile(profile.id)?.standby, .hidden)
        }
    }
    func testVersionedMigrationPreservesAppearanceAndMonitorWithoutCompetingBindings() throws {
        let defaults = defaults(), screen = monitor(1)
        defaults.set(137.0, forKey: AppDefaultsKey.fontSizeVerse); defaults.set(47.0, forKey: AppDefaultsKey.fontSizeVerseRef)
        defaults.set(61.0, forKey: AppDefaultsKey.projectorPadding); defaults.set("right", forKey: AppDefaultsKey.projectorTextAlignment)
        defaults.set("rightToLeft", forKey: AppDefaultsKey.projectorReadingDirection); defaults.set(true, forKey: AppDefaultsKey.projectorDualLayoutVertical)
        defaults.set(false, forKey: AppDefaultsKey.projectorShowTranslationInfo); defaults.set(true, forKey: AppDefaultsKey.transparentBackground)
        defaults.set(screen.id, forKey: AppDefaultsKey.projectorScreenDisplayID)
        let displays = ProjectionDisplayManager(defaults: defaults, displays: { [screen] }), store = OutputConfigurationStore(defaults: defaults, displays: displays)
        let audience = store.profile(NativeOutputProfile.audienceID)!
        XCTAssertEqual([audience.verse.size, audience.reference.size, audience.padding], [137, 47, 61])
        XCTAssertEqual(audience.alignment, .right); XCTAssertEqual(audience.readingDirection, .rightToLeft)
        XCTAssertEqual(audience.translationLayout, .vertical); XCTAssertTrue(audience.transparent); XCTAssertFalse(audience.showTranslationNames)
        XCTAssertEqual(store.destinations.count, 1); XCTAssertTrue(store.destinations[0].enabled)
        XCTAssertEqual(store.destinations[0].native?.monitor, screen.target)
        defaults.set(50, forKey: AppDefaultsKey.fontSizeVerse); defaults.set("left", forKey: AppDefaultsKey.projectorTextAlignment)
        let restored = OutputConfigurationStore(defaults: defaults, displays: displays)
        XCTAssertEqual(restored.profile(audience.id), audience, "Legacy keys never override a migrated profile")
    }
    private func outputDocument(profiles: [NativeOutputProfile] = [.audience],
                                destinations: [[String: Any]],
                                defaultDestinationID: UUID?) throws -> Data {
        var payload: [String: Any] = [
            "version": 1,
            "profiles": try profiles.map { try JSONSerialization.jsonObject(with: try JSONEncoder().encode($0)) },
            "destinations": destinations
        ]
        if let defaultDestinationID { payload["defaultDestinationID"] = defaultDestinationID.uuidString }
        else { payload["defaultDestinationID"] = NSNull() }
        return try JSONSerialization.data(withJSONObject: payload)
    }
    private func nativeDestination(_ id: UUID, name: String = "Audience", profileID: UUID = NativeOutputProfile.audienceID,
                                   enabled: Bool = true) -> [String: Any] {
        ["id": id.uuidString, "name": name, "enabled": enabled, "assignment": ["native": ["profileID": profileID.uuidString]]]
    }
    private func remoteDestination(_ id: UUID, name: String = "AltView") -> [String: Any] {
        ["id": id.uuidString, "name": name, "enabled": true, "assignment": ["altView": ["template": "scripture"]]]
    }
    func testSavedConfigurationDropsFormerRemoteDestinations() throws {
        let defaults = defaults()
        let nativeID = UUID(), remoteID = UUID()
        defaults.set(try outputDocument(destinations: [nativeDestination(nativeID), remoteDestination(remoteID)],
                                        defaultDestinationID: remoteID), forKey: AppDefaultsKey.outputConfiguration)
        let store = OutputConfigurationStore(defaults: defaults, displays: ProjectionDisplayManager(displays: { [] }))
        XCTAssertEqual(store.destinations.map(\.id), [nativeID])
        XCTAssertNil(store.configuration.defaultDestinationID, "A default that pointed at a dropped remote destination becomes None")
        XCTAssertEqual(store.removedRemoteOutputsNotice, "Former AltView outputs were removed. Remaining outputs and profiles were kept.")
        let persisted = try XCTUnwrap(defaults.data(forKey: AppDefaultsKey.outputConfiguration))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: persisted) as? [String: Any])
        let destinations = try XCTUnwrap(object["destinations"] as? [[String: Any]])
        XCTAssertEqual(destinations.count, 1)
        XCTAssertNil((destinations[0]["assignment"] as? [String: Any])?["altView"])
        XCTAssertEqual(object["defaultDestinationID"] as? String, nil)
        store.dismissRemovedRemoteOutputsNotice()
        XCTAssertNil(store.removedRemoteOutputsNotice)
    }
    func testSavedConfigurationPreservesNativeDefaultWhenDroppingRemotes() throws {
        let defaults = defaults()
        let nativeID = UUID(), remoteID = UUID()
        defaults.set(try outputDocument(destinations: [nativeDestination(nativeID), remoteDestination(remoteID)],
                                        defaultDestinationID: nativeID), forKey: AppDefaultsKey.outputConfiguration)
        let store = OutputConfigurationStore(defaults: defaults, displays: ProjectionDisplayManager(displays: { [] }))
        XCTAssertEqual(store.destinations.map(\.id), [nativeID])
        XCTAssertEqual(store.configuration.defaultDestinationID, nativeID)
        XCTAssertNotNil(store.removedRemoteOutputsNotice)
        let persisted = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(defaults.data(forKey: AppDefaultsKey.outputConfiguration))) as? [String: Any])
        XCTAssertEqual(persisted["defaultDestinationID"] as? String, nativeID.uuidString)
        XCTAssertEqual((persisted["destinations"] as? [[String: Any]])?.count, 1)
    }
    func testRemoteOnlyConfigurationBecomesEmptyWithOperatorNotice() throws {
        let defaults = defaults()
        let remoteID = UUID()
        defaults.set(try outputDocument(destinations: [remoteDestination(remoteID)], defaultDestinationID: remoteID),
                     forKey: AppDefaultsKey.outputConfiguration)
        let store = OutputConfigurationStore(defaults: defaults, displays: ProjectionDisplayManager(displays: { [] }))
        XCTAssertTrue(store.destinations.isEmpty)
        XCTAssertNil(store.configuration.defaultDestinationID)
        XCTAssertTrue(store.canEdit)
        XCTAssertEqual(store.removedRemoteOutputsNotice, "Former AltView outputs were removed. Add an output to continue.")
        _ = NSApplication.shared
        let live = LiveProjectionController(defaults: defaults,
                                            projectionDisplays: ProjectionDisplayManager(displays: { [] }),
                                            outputs: store)
        defer { live.shutdown() }
        let manager = ManageOutputsController(live: live); _ = manager.view
        XCTAssertTrue(descendants(manager.view).compactMap { $0 as? NSTextField }
            .contains { $0.stringValue.contains("Former AltView outputs were removed") })
        let added = store.addNative()
        XCTAssertEqual(store.destinations.map(\.id), [added])
        XCTAssertNil(store.removedRemoteOutputsNotice)
        let persisted = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(defaults.data(forKey: AppDefaultsKey.outputConfiguration))) as? [String: Any])
        XCTAssertFalse(((persisted["destinations"] as? [[String: Any]]) ?? []).contains {
            ($0["assignment"] as? [String: Any])?["altView"] != nil
        })
    }
    func testNetworkDestinationsRoundTripAndRemainIndependentOfNativeMonitors() throws {
        let defaults = defaults()
        let store = OutputConfigurationStore(defaults: defaults, displays: ProjectionDisplayManager(displays: { [] }))
        let ndi = store.addNetwork(.ndi)
        let omt = store.addNetwork(.omt)
        XCTAssertEqual(store.destination(ndi)?.networkTechnology, .ndi)
        XCTAssertEqual(store.destination(omt)?.networkTechnology, .omt)
        // Source names are unique per technology; NDI and OMT may share a label.
        XCTAssertEqual(store.destination(ndi)?.network?.settings.sourceName, "ViewTheWord")
        XCTAssertEqual(store.destination(omt)?.network?.settings.sourceName, "ViewTheWord")
        XCTAssertNil(store.conflict(for: store.destination(ndi)!))
        let reloaded = OutputConfigurationStore(defaults: defaults, displays: ProjectionDisplayManager(displays: { [] }))
        XCTAssertEqual(Set(reloaded.destinations.compactMap(\.networkTechnology)), [.ndi, .omt])
        XCTAssertEqual(reloaded.destination(ndi)?.network?.settings.sourceID, store.destination(ndi)?.network?.settings.sourceID)
        XCTAssertNil(store.editNetworkDestination(ndi) { $0.settings.sourceName = "ViewTheWord Pulpit" })
        XCTAssertEqual(store.destination(ndi)?.network?.settings.sourceName, "ViewTheWord Pulpit")
        XCTAssertNil(store.editNetworkDestination(omt) { $0.settings.sourceName = "ViewTheWord Pulpit" })
        let ndi2 = store.addNetwork(.ndi)
        // First NDI was renamed, so the default label is free again within NDI.
        XCTAssertEqual(store.destination(ndi2)?.network?.settings.sourceName, "ViewTheWord")
        XCTAssertNotNil(store.editNetworkDestination(ndi2) { $0.settings.sourceName = "ViewTheWord Pulpit" })
        XCTAssertNil(store.editNetworkDestination(ndi2) { $0.settings.sourceName = "ViewTheWord Stage" })
    }
    func testNetworkContentRouteSelectsOnceUntilInvalidated() {
        let route = NetworkContentRoute()
        let first = route.select()
        XCTAssertEqual(first.epoch, 1)
        XCTAssertTrue(first.changed)
        let again = route.select()
        XCTAssertEqual(again.epoch, 1)
        XCTAssertFalse(again.changed)
        XCTAssertTrue(route.isCurrent(1))
        route.invalidate()
        XCTAssertFalse(route.isCurrent(1))
        let after = route.select()
        XCTAssertFalse(after.changed)
    }
    func testNetworkRenderAdmissionRejectsOversizedFields() {
        let huge = String(repeating: "a", count: 8_193)
        let content = NetworkScriptureContent(primary: huge)
        XCTAssertNotNil(NetworkRenderAdmission.problem(content: content, profile: .audience))
        XCTAssertNil(NetworkRenderAdmission.problem(content: .init(primary: "In the beginning"), profile: .audience))
    }
    func testCorruptNativeAssignmentRemainsRecoverableInsteadOfSilentDrop() throws {
        let defaults = defaults()
        let nativeID = UUID()
        let payload: [String: Any] = [
            "version": 1,
            "profiles": [try JSONSerialization.jsonObject(with: try JSONEncoder().encode(NativeOutputProfile.audience))],
            "destinations": [[
                "id": nativeID.uuidString, "name": "Audience", "enabled": true,
                "assignment": ["native": ["profileID": "not-a-uuid"]]
            ]],
            "defaultDestinationID": nativeID.uuidString
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        defaults.set(data, forKey: AppDefaultsKey.outputConfiguration)
        let store = OutputConfigurationStore(defaults: defaults, displays: ProjectionDisplayManager(displays: { [] }))
        XCTAssertFalse(store.canEdit)
        XCTAssertNil(store.removedRemoteOutputsNotice)
        XCTAssertEqual(defaults.data(forKey: AppDefaultsKey.outputConfiguration), data)
    }
    func testAudienceMigrationUsesTheFormerProjectorDarkPaletteWithLightOperatorAppearance() throws {
        let preferences = defaults(), displays = ProjectionDisplayManager(displays: { [] })
        var migrated: NativeOutputProfile?
        try XCTUnwrap(NSAppearance(named: .aqua)).performAsCurrentDrawingAppearance {
            migrated = OutputConfigurationStore(defaults: preferences, displays: displays).profile(NativeOutputProfile.audienceID)
        }
        var reference: OutputColor?, names: OutputColor?
        try XCTUnwrap(NSAppearance(named: .darkAqua)).performAsCurrentDrawingAppearance {
            reference = OutputColor(NSColor.controlAccentColor.withAlphaComponent(0.95))
            names = OutputColor(NSColor.systemTeal.withAlphaComponent(0.92))
        }
        XCTAssertEqual(migrated?.referenceColor, reference)
        XCTAssertEqual(migrated?.translationNamesColor, names, "The old projector forced dark appearance independently of the operator")
    }
    func testMissingLegacyRuntimeIDCannotBeGuessedOnLaterLaunchAndNoneNeverFallsBack() {
        for old: Any in [0, 999, true, "invalid"] {
            let defaults = defaults(); defaults.set(old, forKey: AppDefaultsKey.projectorScreenDisplayID)
            let first = ProjectionDisplayManager(defaults: defaults, displays: { [self.monitor(1)] })
            let saved = OutputConfigurationStore(defaults: defaults, displays: first).destinations[0].native?.monitor
            let reused = ProjectionMonitor(id: 999, identity: monitor(2).identity, name: "TV", frame: monitor(2).frame)
            let second = ProjectionDisplayManager(defaults: defaults, displays: { [reused] })
            let restored = OutputConfigurationStore(defaults: defaults, displays: second)
            XCTAssertEqual(restored.destinations[0].native?.monitor, saved)
            XCTAssertNil(saved.flatMap(second.resolve))
        }
        let defaults = defaults(), displays = ProjectionDisplayManager(displays: { [self.monitor(1)] })
        let store = OutputConfigurationStore(defaults: defaults, displays: displays)
        XCTAssertNil(store.destinations[0].native?.monitor)
    }
    func testCorruptAndFutureConfigurationRemainRecoverableAndNeverEnableOutput() throws {
        let valid = OutputConfiguration(profiles: [.audience], destinations: [])
        var future = valid; future.version = 99
        for data in [Data("broken".utf8), try JSONEncoder().encode(future)] {
            let defaults = defaults(); defaults.set(data, forKey: AppDefaultsKey.outputConfiguration)
            let store = OutputConfigurationStore(defaults: defaults, displays: ProjectionDisplayManager(displays: { [] }))
            XCTAssertFalse(store.canEdit); XCTAssertTrue(store.destinations.allSatisfy { !$0.enabled })
            store.updateProfile(.lowerThird); XCTAssertEqual(defaults.data(forKey: AppDefaultsKey.outputConfiguration), data)
            store.restoreDefaults()
            XCTAssertTrue(store.canEdit)
            let backups = defaults.dictionaryRepresentation().filter { $0.key.hasPrefix(AppDefaultsKey.outputRecoveryPrefix) }
            XCTAssertEqual(backups.count, 1); XCTAssertEqual(backups.first?.value as? Data, data)
        }
    }
    func testProfilesSelectOnlyCommittedComponentsAndCollapseMissingSecondary() {
        let data = projection().data
        let audience = NativeOutputProfile.audience, confidence = NativeOutputProfile.confidence, lower = NativeOutputProfile.lowerThird
        XCTAssertEqual(confidence.components(in: data).secondary, "Committed secondary")
        XCTAssertEqual(confidence.components(in: data).secondaryName, "English · NLT")
        XCTAssertEqual(audience.components(in: data).reference, "John 3:16")
        XCTAssertNil(lower.components(in: data).secondary)
        for secondary: String? in [nil, " \n", "\u{200c}"] {
            let components = confidence.components(in: projection(secondary: secondary).data)
            XCTAssertNil(components.secondary); XCTAssertNil(components.secondaryName)
        }
        var onlySecondary = confidence; onlySecondary.showPrimary = false; onlySecondary.showReference = false
        XCTAssertNil(onlySecondary.components(in: data).primary); XCTAssertNil(onlySecondary.components(in: data).primaryName)
        XCTAssertEqual(onlySecondary.components(in: data).secondary, "Committed secondary")
        XCTAssertNil(onlySecondary.components(in: data).reference)
    }
    func testDuplicationEditsIndependentlyAndRoundTrips() throws {
        let defaults = defaults(), displays = ProjectionDisplayManager(displays: { [] })
        let live = LiveProjectionController(defaults: defaults, projectionDisplays: displays)
        defer { live.shutdown() }
        let store = live.outputs, original = store.profiles[0]
        let manager = ManageOutputsController(live: live); _ = manager.view; manager.selectProfile(original.id)
        let assignments = store.destinations
        manager.addProfileButton.performClick(nil)
        let duplicateID = try XCTUnwrap(manager.profileEditor?.profileID)
        XCTAssertNotEqual(duplicateID, original.id); XCTAssertEqual(store.destinations, assignments)
        var duplicate = store.profile(duplicateID)!; duplicate.verse.size = 44; duplicate.background = .chromaGreen; store.updateProfile(duplicate)
        XCTAssertEqual(store.profile(original.id), original)
        let encoded = try JSONEncoder().encode(store.configuration); defaults.set(encoded, forKey: AppDefaultsKey.outputConfiguration)
        let restored = OutputConfigurationStore(defaults: defaults, displays: displays)
        XCTAssertEqual(restored.profile(duplicateID), duplicate)
    }
    func testProfilesWithTheSameNameRemainIndividuallySelectable() throws {
        let live = LiveProjectionController(defaults: defaults(), projectionDisplays: ProjectionDisplayManager(displays: { [] }))
        defer { live.shutdown() }
        let firstCopy = try XCTUnwrap(live.outputs.duplicateProfile(NativeOutputProfile.audienceID))
        let secondCopy = try XCTUnwrap(live.outputs.duplicateProfile(NativeOutputProfile.audienceID))
        let id = live.outputs.destinations[0].id
        assign(live.outputs, id, to: nil, profile: firstCopy)
        let manager = ManageOutputsController(live: live); _ = manager.view
        let copies = manager.profilePicker.itemArray.filter { $0.title == "Audience Copy" }
        manager.profilePicker.menu?.update()
        XCTAssertTrue(copies.allSatisfy(\.isEnabled))
        XCTAssertEqual(Set(copies.compactMap { $0.representedObject as? UUID }), [firstCopy, secondCopy])
        XCTAssertEqual(manager.profilePicker.selectedItem?.representedObject as? UUID, firstCopy)
        let secondItem = try XCTUnwrap(copies.first { $0.representedObject as? UUID == secondCopy })
        manager.profilePicker.select(secondItem)
        NSApp.sendAction(manager.profilePicker.action!, to: manager.profilePicker.target, from: manager.profilePicker)
        XCTAssertEqual(live.outputs.destination(id)?.native?.profileID, secondCopy)
        manager.profilePicker.select(try XCTUnwrap(copies.first { $0.representedObject as? UUID == firstCopy }))
        NSApp.sendAction(manager.profilePicker.action!, to: manager.profilePicker.target, from: manager.profilePicker)
        XCTAssertEqual(live.outputs.destination(id)?.native?.profileID, firstCopy)
    }
    func testMonitorConflictsDisabledAndMissingAssignments() {
        let inventory = OutputInventory([monitor(1), monitor(2)])
        let manager = ProjectionDisplayManager(displays: { inventory.monitors }), store = OutputConfigurationStore(defaults: defaults(), displays: manager)
        let first = store.destinations[0].id, second = store.addNative()
        assign(store, first, to: inventory.monitors[0], profile: NativeOutputProfile.audienceID)
        var conflicting = store.destination(second)!; conflicting.enabled = true; conflicting.assignment = store.destination(first)!.assignment
        XCTAssertNotNil(store.update(conflicting))
        conflicting.enabled = false; XCTAssertNil(store.update(conflicting))
        inventory.monitors = []; manager.refresh(); conflicting.enabled = true; XCTAssertNil(store.update(conflicting), "Disconnected assignments reserve no monitor")
        inventory.monitors = [monitor(1)]; manager.refresh()
        XCTAssertNotNil(store.conflict(for: store.destination(first)!)); XCTAssertNotNil(store.conflict(for: store.destination(second)!))
        var renamed = store.destination(second)!; renamed.name = "Retained assignment"
        XCTAssertNil(store.update(renamed), "A returning conflict must not block ordinary name/profile editing")
    }
    func testIndependentWindowsFullFramePartialLossBlankStopAndSleep() async throws {
        _ = NSApplication.shared
        let inventory = OutputInventory([monitor(1), monitor(2)])
        let displays = ProjectionDisplayManager(displays: { inventory.monitors }), defaults = defaults()
        var begins = 0, ends = 0
        let sleep = ProjectionSleepPrevention(beginActivity: { _, _ in begins += 1; return NSObject() }, endActivity: { _ in ends += 1 })
        let live = LiveProjectionController(defaults: defaults, projectionDisplays: displays, sleepPrevention: sleep)
        defer { live.shutdown() }
        let audience = live.outputs.destinations[0].id, confidence = live.outputs.addNative()
        assign(live.outputs, audience, to: monitor(1), profile: NativeOutputProfile.audienceID)
        assign(live.outputs, confidence, to: monitor(2), profile: NativeOutputProfile.confidenceID)
        live.nativeWindowFactory = { _, _, _ in
            let window = OutputWindow(contentRect: .init(x: -10000, y: -10000, width: 10, height: 10), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; return window
        }
        live.showStandby(confidence)
        XCTAssertFalse(live.windowOpened); XCTAssertNil(live.source); XCTAssertNil(live.projector.projectionOwner)
        XCTAssertEqual(live.nativeOutputs[confidence]?.window?.frame, monitor(2).frame); XCTAssertEqual(begins, 1)
        live.publishRow(projection(), from: UUID()); XCTAssertEqual(live.nativeOutputs.count, 2)
        for (id, number) in [(audience, 1), (confidence, 2)] { XCTAssertEqual(live.nativeOutputs[id]?.window?.frame, monitor(number).frame) }
        XCTAssertEqual(begins, 1)
        let revision = live.projector.revision
        var profile = live.outputs.profile(NativeOutputProfile.confidenceID)!; profile.verse.size = 55; profile.transparent = true
        live.outputs.updateProfile(profile); live.refreshPreferences()
        XCTAssertEqual(live.nativeOutputs[confidence]?.appearance.profile.verse.size, 55)
        XCTAssertEqual(live.nativeOutputs[audience]?.appearance.profile.verse.size, 100)
        XCTAssertEqual(live.projector.revision, revision, "Appearance editing cannot publish")
        live.toggleBlank(); XCTAssertTrue(live.projector.isBlanked); XCTAssertEqual(live.projector.projectorViewData, projection().data)
        inventory.monitors = [monitor(2)]; displays.refresh(); await settle()
        XCTAssertNil(live.nativeOutputs[audience]); XCTAssertNotNil(live.nativeOutputs[confidence]); XCTAssertTrue(live.windowOpened)
        XCTAssertEqual(ends, 0); XCTAssertEqual(live.outputs.destination(audience)?.native?.monitor, monitor(1).target)
        inventory.monitors = [monitor(1), monitor(2)]; displays.refresh(); await settle()
        XCTAssertNil(live.nativeOutputs[audience], "Reconnect does not reopen")
        live.closeProjector(); await settle(); XCTAssertNil(live.projector.projectionOwner); XCTAssertFalse(live.windowOpened)
        XCTAssertNotNil(live.nativeOutputs[confidence], "Stop retains Confidence standby")
        XCTAssertEqual(ends, 0); live.closeNativeOutput(confidence); XCTAssertEqual(ends, 1)
        live.publishRow(projection(), from: UUID()); XCTAssertEqual(live.nativeOutputs.count, 2)
        XCTAssertEqual(begins, 2); live.shutdown(); XCTAssertEqual(ends, 2)
    }
    func testLaunchStartsOnlyConfiguredClocksWithoutScriptureAndReconnectRequiresExplicitReopening() async throws {
        _ = NSApplication.shared
        let inventory = OutputInventory([monitor(1), monitor(2), monitor(3)])
        let displays = ProjectionDisplayManager(displays: { inventory.monitors }), savedDefaults = defaults()
        let saved = OutputConfigurationStore(defaults: savedDefaults, displays: displays)
        let audience = saved.destinations[0].id, confidence = saved.addNative(), disabled = saved.addNative(), missing = saved.addNative()
        assign(saved, audience, to: monitor(1), profile: NativeOutputProfile.audienceID)
        assign(saved, confidence, to: monitor(2), profile: NativeOutputProfile.confidenceID)
        assign(saved, disabled, to: monitor(3), profile: NativeOutputProfile.confidenceID, enabled: false)
        assign(saved, missing, to: monitor(4), profile: NativeOutputProfile.confidenceID)
        var begins = 0, ends = 0
        let sleep = ProjectionSleepPrevention(beginActivity: { _, _ in begins += 1; return NSObject() }, endActivity: { _ in ends += 1 })
        let live = LiveProjectionController(defaults: savedDefaults, projectionDisplays: displays, sleepPrevention: sleep)
        defer { live.shutdown() }
        live.nativeWindowFactory = { _, _, _ in
            let window = OutputWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; return window
        }
        live.restoreOutputConnections()
        XCTAssertEqual(Set(live.nativeOutputs.keys), [confidence])
        let window = try XCTUnwrap(live.nativeOutputs[confidence]?.window as? OutputWindow)
        XCTAssertEqual(window.frame, monitor(2).frame); XCTAssertEqual(window.frontCount, 1)
        XCTAssertFalse(live.windowOpened); XCTAssertNil(live.source); XCTAssertNil(live.projector.projectionOwner)
        XCTAssertNil(live.projector.projection); XCTAssertEqual(begins, 1)
        live.restoreOutputConnections(); XCTAssertEqual(window.frontCount, 1, "Startup runs once")
        inventory.monitors = [monitor(1), monitor(3)]; displays.refresh(); await settle()
        XCTAssertTrue(live.nativeOutputs.isEmpty); XCTAssertEqual(ends, 1)
        inventory.monitors = [monitor(1), monitor(2), monitor(3), monitor(4)]; displays.refresh(); await settle()
        live.refreshPreferences(); live.restoreOutputConnections()
        XCTAssertTrue(live.nativeOutputs.isEmpty, "Neither returning nor initially missing monitors reopen through passive work")
        live.showStandby(confidence)
        XCTAssertNotNil(live.nativeOutputs[confidence]); XCTAssertEqual(begins, 2)
        live.closeNativeOutput(confidence); live.restoreOutputConnections()
        XCTAssertTrue(live.nativeOutputs.isEmpty); XCTAssertEqual(ends, 2)
        let manager = ManageOutputsController(live: live); _ = manager.view; manager.selectDestination(confidence)
        manager.enabledButton.performClick(nil); manager.enabledButton.performClick(nil)
        XCTAssertNotNil(live.nativeOutputs[confidence], "Explicit re-enabling opens standby without an extra clock action")
        XCTAssertEqual(live.outputs.destination(confidence)?.native?.monitor, monitor(2).target)
        XCTAssertNil(live.projector.projectionOwner); XCTAssertEqual(begins, 3)
    }
    func testManageOutputsClockCheckboxStartsBeforeVerseAndNeverChangesCommittedContent() async throws {
        _ = NSApplication.shared
        let savedDefaults = defaults()
        let live = LiveProjectionController(defaults: savedDefaults, projectionDisplays: ProjectionDisplayManager(displays: { [self.monitor(1), self.monitor(2)] }))
        defer { live.shutdown() }
        live.nativeWindowFactory = { _, _, _ in nil }
        let audience = live.outputs.destinations[0].id, confidence = live.outputs.addNative()
        assign(live.outputs, audience, to: monitor(1), profile: NativeOutputProfile.audienceID)
        assign(live.outputs, confidence, to: nil, profile: NativeOutputProfile.confidenceID, enabled: false)
        let manager = ManageOutputsController(live: live); _ = manager.view
        manager.selectDestination(confidence)
        XCTAssertEqual(manager.standbyClockButton.state, .on)
        manager.enabledButton.performClick(nil)
        XCTAssertNil(live.nativeOutputs[confidence], "None never selects a fallback screen")
        let monitorItem = try XCTUnwrap(manager.monitorPicker.itemArray.first { ($0.representedObject as? ProjectionMonitorTarget)?.identity == self.monitor(2).identity })
        manager.monitorPicker.select(monitorItem)
        NSApp.sendAction(manager.monitorPicker.action!, to: manager.monitorPicker.target, from: manager.monitorPicker)
        XCTAssertNotNil(live.nativeOutputs[confidence], "Assigning an enabled Confidence monitor starts its empty clock")
        XCTAssertNil(live.projector.projectionOwner); XCTAssertNil(live.source); XCTAssertFalse(live.windowOpened)
        manager.standbyClockButton.performClick(nil)
        XCTAssertNil(live.nativeOutputs[confidence]); XCTAssertEqual(live.outputs.profile(NativeOutputProfile.confidenceID)?.standby, .hidden)
        manager.standbyClockButton.performClick(nil)
        XCTAssertNotNil(live.nativeOutputs[confidence])
        manager.selectProfile(NativeOutputProfile.confidenceID)
        try XCTUnwrap(manager.profileEditor).standbyClockButton.performClick(nil)
        XCTAssertNil(live.nativeOutputs[confidence], "The profile editor uses the same clock setting")
        manager.selectDestination(confidence); XCTAssertEqual(manager.standbyClockButton.state, .off)
        manager.standbyClockButton.performClick(nil)
        let reopened = OutputConfigurationStore(defaults: savedDefaults, displays: live.projectionDisplays)
        XCTAssertEqual(reopened.profile(NativeOutputProfile.confidenceID)?.standby, .clock)
        live.publishRow(projection(), from: UUID())
        let source = live.source, revision = live.projector.revision, data = live.projector.projectorViewData
        manager.reload(); manager.standbyClockButton.performClick(nil)
        XCTAssertNotNil(live.nativeOutputs[confidence], "Turning off the clock must retain live scripture")
        XCTAssertNotNil(live.nativeOutputs[audience]); XCTAssertEqual(live.projector.projectorViewData, data)
        XCTAssertEqual(live.projector.revision, revision); XCTAssertEqual(live.source, source)
        live.toggleBlank(); manager.reload()
        let blankRevision = live.projector.revision
        manager.standbyClockButton.performClick(nil)
        XCTAssertTrue(live.projector.isBlanked); XCTAssertEqual(live.projector.projectorViewData, data)
        XCTAssertEqual(live.projector.revision, blankRevision)
        live.closeProjector(); await settle()
        XCTAssertNotNil(live.nativeOutputs[confidence]); XCTAssertNil(live.source)
        manager.reload(); manager.standbyClockButton.performClick(nil)
        XCTAssertNil(live.nativeOutputs[confidence], "Clock off after Stop releases the standalone window")
    }
    func testClockOffDuringVersePreparationDoesNotRevokeThePendingProjection() async {
        let live = LiveProjectionController(defaults: defaults(), projectionDisplays: ProjectionDisplayManager(displays: { [self.monitor(1)] }))
        defer { live.shutdown() }; live.nativeWindowFactory = { _, _, _ in nil }
        let confidence = live.outputs.destinations[0].id
        assign(live.outputs, confidence, to: monitor(1), profile: NativeOutputProfile.confidenceID)
        live.showStandby(confidence)
        let model = VerseTargetModel(), next = projection("Prepared while clock was hidden"), tab = UUID()
        let token = live.beginIntent(from: tab, sources: next.sources, using: model)
        let manager = ManageOutputsController(live: live); _ = manager.view; manager.selectDestination(confidence)
        manager.standbyClockButton.performClick(nil)
        XCTAssertTrue(live.isProjecting); XCTAssertNil(live.projector.projectionOwner)
        live.publish(next, intent: token)
        XCTAssertEqual(live.projector.projectorViewData.primaryText, "Prepared while clock was hidden")
        XCTAssertEqual(live.source?.tabID, tab); XCTAssertNotNil(live.nativeOutputs[confidence])
        XCTAssertEqual(live.outputs.profile(NativeOutputProfile.confidenceID)?.standby, .hidden)
        live.closeProjector(); await settle(); XCTAssertNil(live.nativeOutputs[confidence])
    }
    func testCancelingPreparationClosesAnEmptyOutputWhoseClockWasTurnedOff() async {
        _ = NSApplication.shared
        var begins = 0, ends = 0
        let sleep = ProjectionSleepPrevention(beginActivity: { _, _ in begins += 1; return NSObject() }, endActivity: { _ in ends += 1 })
        let live = LiveProjectionController(defaults: defaults(), projectionDisplays: ProjectionDisplayManager(displays: { [self.monitor(1)] }), sleepPrevention: sleep)
        defer { live.shutdown() }
        live.nativeWindowFactory = { _, _, _ in
            let window = OutputWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; return window
        }
        let id = live.outputs.destinations[0].id, tab = UUID(), model = VerseTargetModel()
        assign(live.outputs, id, to: monitor(1), profile: NativeOutputProfile.confidenceID)
        live.showStandby(id)
        let token = live.beginIntent(from: tab, sources: projection().sources, using: model)
        var profile = live.outputs.profile(NativeOutputProfile.confidenceID)!
        profile.standby = .hidden; XCTAssertNil(live.outputs.updateProfile(profile)); live.refreshPreferences()
        await settle()
        XCTAssertNotNil(live.nativeOutputs[id], "An explicit verse still preparing retains its window")
        live.detachTab(tab); await settle()
        XCTAssertFalse(live.isProjecting); XCTAssertNil(live.projector.projectionOwner)
        XCTAssertNil(live.nativeOutputs[id], "After cancellation an empty output with clock off must close")
        XCTAssertFalse(live.projectionDisplays.isLocked); XCTAssertEqual(begins, 1); XCTAssertEqual(ends, 1)
        live.publish(projection(), intent: token)
        XCTAssertNil(live.projector.projectionOwner); XCTAssertNil(live.nativeOutputs[id])
    }
    func testRasterRenderingKeepsProfilesIndependentAndConfidenceClockVisibleOnBlank() throws {
        let model = ProjectorViewModel(); model.project(projection(secondary: nil).data, owner: projection().owner)
        func bitmap(_ profile: NativeOutputProfile) throws -> NSBitmapImageRep {
            let renderer = ImageRenderer(content: ProjectorView(profile: profile).environmentObject(model).frame(width: 800, height: 450))
            renderer.proposedSize = .init(width: 800, height: 450)
            return try XCTUnwrap(renderer.nsImage?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        }
        let audience = try bitmap(.audience), lower = try bitmap(.lowerThird)
        let black = try XCTUnwrap(audience.colorAt(x: 20, y: 20)?.usingColorSpace(.sRGB))
        let green = try XCTUnwrap(lower.colorAt(x: 20, y: 20)?.usingColorSpace(.sRGB))
        XCTAssertLessThan(black.greenComponent, 0.05); XCTAssertGreaterThan(green.greenComponent, 0.95)
        XCTAssertLessThan(green.redComponent, 0.05)
        func brightPixels(_ image: NSBitmapImageRep) -> Int {
            var count = 0
            for y in stride(from: 0, to: image.pixelsHigh, by: 4) {
                for x in stride(from: 0, to: image.pixelsWide, by: 4) {
                    if let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.redComponent > 0.7 { count += 1 }
                }
            }
            return count
        }
        model.toggleBlank()
        XCTAssertEqual(brightPixels(try bitmap(.audience)), 0)
        XCTAssertGreaterThan(brightPixels(try bitmap(.confidence)), 50, "Blank confidence retains the centered clock")
        var clockOff = NativeOutputProfile.confidence; clockOff.standby = .hidden
        XCTAssertEqual(brightPixels(try bitmap(clockOff)), 0, "The clock checkbox can hide the blanked clock without exposing scripture")
        model.clearProjection()
        XCTAssertGreaterThan(brightPixels(try bitmap(.confidence)), 50, "Empty confidence retains the clock")
        XCTAssertEqual(brightPixels(try bitmap(clockOff)), 0)
    }
    func testClosingDestinationRevokesOnlyItsPendingOpeningAndReconnectCannotReopenIt() async {
        let inventory = OutputInventory([monitor(1), monitor(2)])
        let displays = ProjectionDisplayManager(displays: { inventory.monitors })
        let live = LiveProjectionController(defaults: defaults(), projectionDisplays: displays)
        defer { live.shutdown() }; live.nativeWindowFactory = { _, _, _ in nil }
        let first = live.outputs.destinations[0].id, second = live.outputs.addNative()
        assign(live.outputs, first, to: monitor(1), profile: NativeOutputProfile.audienceID)
        live.publishRow(projection(), from: UUID())
        assign(live.outputs, second, to: monitor(2), profile: NativeOutputProfile.audienceID)
        let model = VerseTargetModel(), next = projection("Pending scripture"), tab = UUID()
        let token = live.beginIntent(from: tab, sources: next.sources, using: model)
        live.closeNativeOutput(first)
        inventory.monitors = [monitor(2)]; displays.refresh()
        await settle()
        XCTAssertTrue(live.isProjecting, "Another ready destination retains its preparation")
        XCTAssertNil(live.projector.projectionOwner)
        inventory.monitors = [monitor(1), monitor(2)]; displays.refresh()
        live.publish(next, intent: token)
        XCTAssertNil(live.nativeOutputs[first], "An older pending intent cannot reopen a closed/reconnected destination")
        XCTAssertNotNil(live.nativeOutputs[second]); XCTAssertEqual(live.projector.projectorViewData.primaryText, "Pending scripture")
        live.publishRow(next, from: tab)
        XCTAssertNotNil(live.nativeOutputs[first], "A fresh explicit projection reopens it")
    }
    func testInitialPendingNativeOpeningIsInvalidatedByMonitorLossOrReassignment() async {
        for reassign in [false, true] {
            let inventory = OutputInventory([monitor(1), monitor(2)])
            let displays = ProjectionDisplayManager(displays: { inventory.monitors })
            let live = LiveProjectionController(defaults: defaults(), projectionDisplays: displays)
            defer { live.shutdown() }; live.nativeWindowFactory = { _, _, _ in nil }
            let id = live.outputs.destinations[0].id
            assign(live.outputs, id, to: monitor(1), profile: NativeOutputProfile.audienceID)
            let model = VerseTargetModel(), next = projection(), tab = UUID()
            let token = live.beginIntent(from: tab, sources: next.sources, using: model)
            if reassign { assign(live.outputs, id, to: monitor(2), profile: NativeOutputProfile.audienceID) }
            else {
                inventory.monitors = [monitor(2)]; displays.refresh()
                inventory.monitors = [monitor(1), monitor(2)]; displays.refresh()
            }
            live.publish(next, intent: token); await settle()
            XCTAssertTrue(live.nativeOutputs.isEmpty, "A stale intent cannot open a reconnected or newly assigned monitor")
            XCTAssertNil(live.projector.projectionOwner)
            live.publishRow(next, from: tab)
            XCTAssertNotNil(live.nativeOutputs[id], "Fresh explicit projection authorizes the current assignment")
        }
    }
    func testPendingNativeOpeningCannotRegainPermissionByRestoringItsAssignment() async {
        for disable in [false, true] {
            let live = LiveProjectionController(defaults: defaults(), projectionDisplays: ProjectionDisplayManager(displays: { [self.monitor(1), self.monitor(2)] }))
            defer { live.shutdown() }; live.nativeWindowFactory = { _, _, _ in nil }
            let id = live.outputs.destinations[0].id, other = live.outputs.addNative()
            assign(live.outputs, id, to: monitor(1), profile: NativeOutputProfile.audienceID)
            // A separate destination keeps the pending projection eligible.
            assign(live.outputs, other, to: monitor(2), profile: NativeOutputProfile.audienceID)
            let next = projection("Pending scripture"), model = VerseTargetModel(), tab = UUID()
            let token = live.beginIntent(from: tab, sources: next.sources, using: model)
            assign(live.outputs, id, to: disable ? monitor(1) : nil, profile: NativeOutputProfile.audienceID, enabled: !disable)
            assign(live.outputs, id, to: monitor(1), profile: NativeOutputProfile.audienceID)
            live.publish(next, intent: token); await settle()
            XCTAssertNil(live.nativeOutputs[id], "Restoring a previous assignment or enable state cannot revive an older opening permission")
            XCTAssertNotNil(live.nativeOutputs[other]); XCTAssertEqual(live.projector.projectorViewData, next.data)
            live.publishRow(next, from: tab)
            XCTAssertNotNil(live.nativeOutputs[id], "A fresh explicit projection authorizes the restored assignment")
        }
    }

    func testNativeWindowHostingUsesFullScreenFrameAndOperatorWindowLevel() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first), model = ProjectorViewModel()
        let window = ProjectorView(profile: .confidence).environmentObject(model).makeProjectorWindow(with: "Clock", on: screen)
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.frame, screen.frame); XCTAssertEqual(window.contentView?.bounds.size, screen.frame.size)
        XCTAssertEqual(window.level, .screenSaver); XCTAssertFalse(window.canBecomeMain)
        XCTAssertTrue(window.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
    }



    func testQuickControlsStaySeparateFromSharedProjectionCommandsAndSettings() {
        let live = LiveProjectionController(defaults: defaults(), projectionDisplays: selectedTestProjectionDisplays())
        defer { live.shutdown() }
        let workspace = MainWorkspaceController(liveProjection: live); _ = workspace.view; workspace.rebuildOptionMenus()
        let titles = workspace.projectionOptions.menu!.items.filter { !$0.isHidden && !$0.isSeparatorItem }.map(\.title)
        XCTAssertEqual(titles, ["Project selected passage", "Blank", "Stop", "Manage Outputs…"])
        XCTAssertTrue(workspace.projectionOptions.menu!.items.allSatisfy { $0.submenu == nil })
        XCTAssertEqual(workspace.outputOptions.title, "Output")
        XCTAssertNotNil(workspace.outputOptions.menu?.items.first { $0.title == "Text alignment" }?.submenu)
        let outputMenu = workspace.outputOptions.menu
        workspace.rebuildOptionMenus()
        XCTAssertTrue(workspace.outputOptions.menu === outputMenu, "Routine refreshes must preserve the attached quick-control menu")
        let settings = NativeSettingsController(library: live.library, liveProjection: live)
        XCTAssertEqual(settings.tabViewItems.map(\.label), ["Manage Outputs", "Bible Library"])
        workspace.shutdown()
    }

    func testDefaultOutputMigrationSelectionDisableRemovalAndRecoveryRoundTrip() throws {
        let saved = defaults(), displays = ProjectionDisplayManager(displays: { [] })
        let store = OutputConfigurationStore(defaults: saved, displays: displays)
        let audience = store.destinations[0].id, other = store.addNative()
        XCTAssertEqual(store.defaultDestination?.id, audience)
        // A pre-default-output versioned document selects its first native output.
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: saved.data(forKey: AppDefaultsKey.outputConfiguration)!) as? [String: Any])
        legacy.removeValue(forKey: "defaultDestinationID")
        saved.set(try JSONSerialization.data(withJSONObject: legacy), forKey: AppDefaultsKey.outputConfiguration)
        let migrated = OutputConfigurationStore(defaults: saved, displays: displays)
        XCTAssertEqual(migrated.defaultDestination?.id, audience)
        migrated.setDefaultDestination(other)
        XCTAssertEqual(migrated.defaultDestination?.enabled, false, "Choosing a default cannot enable it")
        let restored = OutputConfigurationStore(defaults: saved, displays: displays)
        XCTAssertEqual(restored.defaultDestination?.id, other)
        restored.remove(other)
        XCTAssertNil(OutputConfigurationStore(defaults: saved, displays: displays).defaultDestination, "Removal must not silently retarget controls")
        restored.setDefaultDestination(audience); restored.setDefaultDestination(nil)
        XCTAssertNil(OutputConfigurationStore(defaults: saved, displays: displays).defaultDestination)
        restored.setDefaultDestination(UUID()); XCTAssertNil(restored.defaultDestination)
        saved.set(Data("{}".utf8), forKey: AppDefaultsKey.outputConfiguration)
        let recovery = OutputConfigurationStore(defaults: saved, displays: displays)
        let configuration = recovery.configuration
        recovery.setDefaultDestination(configuration.destinations[0].id)
        XCTAssertEqual(recovery.configuration, configuration)
        XCTAssertNotNil(recovery.editDefaultProfile(destinationID: configuration.destinations[0].id) { $0.transparent.toggle() })
        XCTAssertEqual(saved.data(forKey: AppDefaultsKey.outputConfiguration), Data("{}".utf8))
    }

    func testQuickAppearanceEditsDetachAndReuseOnlyTheDefaultOutputsProfile() throws {
        let saved = defaults(), displays = ProjectionDisplayManager(displays: { [] })
        let store = OutputConfigurationStore(defaults: saved, displays: displays)
        let audience = store.destinations[0].id, other = store.addNative()
        let original = try XCTUnwrap(store.profile(NativeOutputProfile.audienceID)), before = store.configuration
        XCTAssertNil(store.editDefaultProfile(destinationID: audience) { $0.verse.size = original.verse.size })
        XCTAssertEqual(store.configuration, before, "A no-op must not create a private copy")
        XCTAssertNil(store.editDefaultProfile(destinationID: audience) { $0.verse.size = 48; $0.transparent = true })
        let copyID = try XCTUnwrap(store.destination(audience)?.native?.profileID)
        XCTAssertNotEqual(copyID, original.id)
        XCTAssertEqual(store.profile(original.id), original, "Quick edits preserve the reusable profile")
        XCTAssertEqual(store.destination(other)?.native?.profileID, original.id, "Even disabled outputs keep their appearance")
        XCTAssertEqual(store.profile(copyID)?.verse.size, 48)
        XCTAssertNil(store.editDefaultProfile(destinationID: audience) { $0.padding = 16 })
        XCTAssertEqual(store.destination(audience)?.native?.profileID, copyID)
        XCTAssertEqual(store.profiles.count, before.profiles.count + 1)
        let restored = OutputConfigurationStore(defaults: saved, displays: displays)
        XCTAssertNil(restored.editDefaultProfile(destinationID: audience) { $0.alignment = .left })
        XCTAssertEqual(restored.destination(audience)?.native?.profileID, copyID, "Private copy survives relaunch")
        assign(restored, other, to: nil, profile: copyID, enabled: false)
        let shared = restored.profile(copyID)
        XCTAssertNil(restored.editDefaultProfile(destinationID: audience) { $0.padding = 24 })
        XCTAssertNotEqual(restored.destination(audience)?.native?.profileID, copyID)
        XCTAssertEqual(restored.profile(copyID), shared, "Reusing a customized profile elsewhere makes the next quick edit independent again")
        let unchanged = restored.configuration
        XCTAssertNotNil(restored.editDefaultProfile(destinationID: audience) { $0.verse.size = .nan })
        XCTAssertEqual(restored.configuration, unchanged, "Invalid edits must be atomic")
    }

    func testDefaultOutputMenusIgnoreDisabledRemovedAndRetargetedActions() throws {
        _ = NSApplication.shared
        let live = LiveProjectionController(defaults: defaults(), projectionDisplays: ProjectionDisplayManager(displays: { [self.monitor(1)] }))
        defer { live.shutdown() }
        live.nativeWindowFactory = { _, _, _ in nil }
        let workspace = MainWorkspaceController(liveProjection: live); _ = workspace.view
        defer { workspace.shutdown() }
        let audience = live.outputs.destinations[0].id, other = live.outputs.addNative()
        let menu = try XCTUnwrap(workspace.outputOptions.menu)
        let stale = try XCTUnwrap(menu.items.first { $0.title == "Transparent background" })
        let manager = ManageOutputsController(live: live); _ = manager.view; manager.selectDestination(other)
        manager.defaultButton.performClick(nil)
        XCTAssertEqual(live.outputs.defaultDestination?.id, other)
        XCTAssertEqual(live.outputs.defaultDestination?.enabled, false)
        workspace.rebuildOptionMenus()
        let disabled = try XCTUnwrap(workspace.outputOptions.menu)
        XCTAssertTrue(disabled.items.contains { $0.title == "Default output is disabled." })
        for title in ["Text alignment", "Projection monitor", "Reading direction", "Transparent background", "Verse size"] {
            XCTAssertEqual(disabled.items.first { $0.title == title }?.isEnabled, false)
        }
        XCTAssertEqual(disabled.items.first { $0.title == "Manage Outputs…" }?.isEnabled, true)
        let unchanged = live.outputs.configuration
        NSApp.sendAction(stale.action!, to: stale.target, from: stale)
        XCTAssertEqual(live.outputs.configuration, unchanged, "An old menu cannot edit its former default or the new selection")
        XCTAssertNotNil(live.outputs.editDefaultProfile(destinationID: other) { $0.transparent.toggle() })
        manager.selectDestination(audience); live.outputs.setDefaultDestination(audience); manager.reload()
        XCTAssertEqual(manager.defaultButton.title, "Default"); XCTAssertFalse(manager.defaultButton.isEnabled)
        manager.defaultButton.performClick(nil)
        XCTAssertEqual(live.outputs.defaultDestination?.id, audience, "The Default action must never toggle the current default off")
        live.outputs.setDefaultDestination(other)
        manager.selectDestination(audience); manager.defaultButton.performClick(nil)
        workspace.rebuildOptionMenus()
        let active = try XCTUnwrap(workspace.outputOptions.menu?.items.first { $0.title == "Transparent background" })
        NSApp.sendAction(active.action!, to: active.target, from: active)
        XCTAssertEqual(live.outputs.destination(audience)?.native.flatMap { live.outputs.profile($0.profileID)?.transparent }, true)
        XCTAssertEqual(live.outputs.destination(other)?.native.flatMap { live.outputs.profile($0.profileID)?.transparent }, false)
        live.outputs.remove(audience)
        let afterRemoval = live.outputs.configuration
        NSApp.sendAction(active.action!, to: active.target, from: active)
        XCTAssertEqual(live.outputs.configuration, afterRemoval)
        workspace.rebuildOptionMenus()
        XCTAssertEqual(workspace.outputOptions.title, "Output")
        XCTAssertNotNil(workspace.outputOptions.menu?.items.first { $0.title == "Default output: None" })
        XCTAssertTrue(live.nativeOutputs.isEmpty); XCTAssertNil(live.projector.projectionOwner)
    }

    func testDisabledDefaultDoesNotRestrictProjectBlankStopOrPublishDuringQuickEdits() async throws {
        _ = NSApplication.shared
        let live = LiveProjectionController(defaults: defaults(), projectionDisplays: ProjectionDisplayManager(displays: { [self.monitor(1), self.monitor(2)] }))
        defer { live.shutdown() }
        live.nativeWindowFactory = { _, _, _ in nil }
        let audience = live.outputs.destinations[0].id, other = live.outputs.addNative(), disabled = live.outputs.addNative()
        assign(live.outputs, audience, to: monitor(1), profile: NativeOutputProfile.audienceID)
        assign(live.outputs, other, to: monitor(2), profile: NativeOutputProfile.audienceID)
        live.outputs.setDefaultDestination(disabled)
        let workspace = MainWorkspaceController(liveProjection: live); _ = workspace.view
        defer { workspace.shutdown() }
        live.publishRow(projection(), from: workspace.tabID)
        XCTAssertEqual(Set(live.nativeOutputs.keys), Set([audience, other]))
        workspace.rebuildOptionMenus()
        let blank = try XCTUnwrap(workspace.projectionOptions.menu?.items.first { $0.title == "Blank" })
        let outputMenu = workspace.outputOptions.menu
        XCTAssertTrue(blank.isEnabled); NSApp.sendAction(blank.action!, to: blank.target, from: blank)
        workspace.rebuildOptionMenus()
        XCTAssertTrue(workspace.outputOptions.menu === outputMenu, "Blanking must not replace quick controls")
        XCTAssertTrue(live.projector.isBlanked)
        let revision = live.projector.revision, source = live.source
        live.outputs.setDefaultDestination(audience); workspace.rebuildOptionMenus()
        let align = try XCTUnwrap(workspace.outputOptions.menu?.items.first { $0.title == "Text alignment" }?.submenu?.items.first { $0.title == "Left" })
        NSApp.sendAction(align.action!, to: align.target, from: align)
        XCTAssertEqual(live.nativeOutputs[audience]?.appearance.profile.alignment, .left)
        XCTAssertEqual(live.nativeOutputs[other]?.appearance.profile.alignment, .center)
        XCTAssertTrue(live.projector.isBlanked); XCTAssertEqual(live.projector.revision, revision); XCTAssertEqual(live.source, source)
        live.outputs.setDefaultDestination(disabled); workspace.rebuildOptionMenus()
        let stop = try XCTUnwrap(workspace.projectionOptions.menu?.items.first { $0.title == "Stop" })
        XCTAssertTrue(stop.isEnabled); NSApp.sendAction(stop.action!, to: stop.target, from: stop)
        await settle()
        XCTAssertTrue(live.nativeOutputs.isEmpty); XCTAssertNil(live.projector.projectionOwner)
    }

    func testQuickMonitorSelectionKeepsConflictAndActiveWindowGuards() throws {
        _ = NSApplication.shared
        let live = LiveProjectionController(defaults: defaults(), projectionDisplays: ProjectionDisplayManager(displays: { [self.monitor(1), self.monitor(2), self.monitor(3)] }))
        defer { live.shutdown() }
        live.nativeWindowFactory = { _, _, _ in nil }
        let audience = live.outputs.destinations[0].id, other = live.outputs.addNative()
        assign(live.outputs, audience, to: monitor(1), profile: NativeOutputProfile.audienceID)
        assign(live.outputs, other, to: monitor(2), profile: NativeOutputProfile.audienceID)
        let workspace = MainWorkspaceController(liveProjection: live); _ = workspace.view
        defer { workspace.shutdown() }
        let menu = try XCTUnwrap(workspace.outputOptions.menu?.items.first { $0.title == "Projection monitor" }?.submenu)
        let occupied = live.projectionDisplays.label(for: monitor(2).target), available = live.projectionDisplays.label(for: monitor(3).target)
        XCTAssertEqual(menu.items.first { $0.title == occupied }?.isEnabled, false)
        let stale = try XCTUnwrap(menu.items.first { $0.title == available })
        XCTAssertTrue(stale.isEnabled)
        live.publishRow(projection(), from: UUID())
        workspace.rebuildOptionMenus()
        XCTAssertEqual(workspace.outputOptions.menu?.items.first { $0.title == "Projection monitor" }?.isEnabled, false)
        NSApp.sendAction(stale.action!, to: stale.target, from: stale)
        XCTAssertEqual(live.outputs.destination(audience)?.native?.monitor, monitor(1).target)
        live.closeProjector()
        NSApp.sendAction(stale.action!, to: stale.target, from: stale)
        XCTAssertEqual(live.outputs.destination(audience)?.native?.monitor, monitor(3).target)
        XCTAssertEqual(live.outputs.destination(other)?.native?.monitor, monitor(2).target)
        XCTAssertTrue(live.nativeOutputs.isEmpty, "Changing a non-clock monitor assignment cannot open output")
    }

    func testCloseProjectorRetainsNetworkClockStandbyAndStopsOthers() async throws {
        let network = RecordingNetworkDriver()
        let live = LiveProjectionController(
            defaults: defaults(),
            projectionDisplays: ProjectionDisplayManager(displays: { [] }),
            network: network)
        defer { live.shutdown() }
        live.nativeWindowFactory = { _, _, _ in nil }
        var audience = live.outputs.destinations[0]
        audience.enabled = false
        XCTAssertNil(live.outputs.update(audience))
        let clock = live.outputs.addNetwork(.omt)
        var clockDestination = live.outputs.destination(clock)!
        clockDestination.enabled = true
        clockDestination.assignment = .omt(.init(settings: clockDestination.network!.settings,
                                                 profileID: NativeOutputProfile.confidenceID))
        XCTAssertNil(live.outputs.update(clockDestination))
        let plain = live.outputs.addNetwork(.ndi)
        var plainDestination = live.outputs.destination(plain)!
        plainDestination.enabled = true
        XCTAssertNil(live.outputs.update(plainDestination))
        live.publishRow(projection(), from: UUID())
        XCTAssertEqual(Set(network.started), [clock, plain])
        network.stopped.removeAll()
        live.closeProjector()
        await settle()
        XCTAssertEqual(Set(network.stopped), [plain])
        XCTAssertTrue(network.activeIDs.contains(clock))
        XCTAssertFalse(network.activeIDs.contains(plain))
        XCTAssertTrue(network.published.contains(where: \.blanked))
    }

    func testStartNetworkOutputAdmitsRawSnapshotWithDestinationProfile() throws {
        let network = RecordingNetworkDriver()
        let live = LiveProjectionController(
            defaults: defaults(),
            projectionDisplays: ProjectionDisplayManager(displays: { [] }),
            network: network)
        defer { live.shutdown() }
        live.nativeWindowFactory = { _, _, _ in nil }
        let omt = live.outputs.addNetwork(.omt)
        var destination = live.outputs.destination(omt)!
        destination.enabled = true
        destination.assignment = .omt(.init(settings: destination.network!.settings,
                                            profileID: NativeOutputProfile.lowerThirdID))
        XCTAssertNil(live.outputs.update(destination))
        let prepared = projection()
        live.projector.project(prepared.data, owner: prepared.owner)
        XCTAssertNil(live.startNetworkOutput(omt))
        XCTAssertEqual(network.started, [omt])
        XCTAssertEqual(network.published.last?.content.primary, "Committed primary")
        XCTAssertEqual(network.published.last?.content.secondary, "Committed secondary")
    }

    func testSwitchingBetweenNativeAndNetworkDestinationsPreservesProfileControlsAndCommitsSourceName() throws {
        _ = NSApplication.shared
        let live = LiveProjectionController(defaults: defaults(), projectionDisplays: ProjectionDisplayManager(displays: { [] }))
        defer { live.shutdown() }
        let audience = live.outputs.destinations[0].id
        let ndi = live.outputs.addNetwork(.ndi)
        let omt = live.outputs.addNetwork(.omt)
        let manager = ManageOutputsController(live: live); _ = manager.view
        XCTAssertTrue(manager.profilePicker.isDescendant(of: manager.view))
        XCTAssertFalse(manager.profilePicker.isHiddenOrHasHiddenAncestor)
        manager.selectDestination(ndi)
        XCTAssertTrue(manager.profilePicker.isDescendant(of: manager.view))
        XCTAssertFalse(manager.profilePicker.isHiddenOrHasHiddenAncestor)
        let ndiEditor = try XCTUnwrap(manager.children.compactMap { $0 as? NetworkOutputSettingsEditor }.first)
        ndiEditor.controlTextDidBeginEditing(.init(name: NSControl.textDidBeginEditingNotification, object: ndiEditor.sourceName))
        ndiEditor.sourceName.stringValue = "Main Pulpit"
        ndiEditor.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: ndiEditor.sourceName))
        // Switching destinations without pressing Return must commit the draft.
        manager.selectDestination(omt)
        XCTAssertEqual(live.outputs.destination(ndi)?.network?.settings.sourceName, "Main Pulpit")
        let omtEditor = try XCTUnwrap(manager.children.compactMap { $0 as? NetworkOutputSettingsEditor }.first)
        let savedOMTName = try XCTUnwrap(live.outputs.destination(omt)?.network?.settings.sourceName)
        omtEditor.controlTextDidBeginEditing(.init(name: NSControl.textDidBeginEditingNotification, object: omtEditor.sourceName))
        omtEditor.sourceName.stringValue = "Invalid/Name"
        omtEditor.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: omtEditor.sourceName))
        omtEditor.controlTextDidEndEditing(.init(name: NSControl.textDidEndEditingNotification, object: omtEditor.sourceName))
        XCTAssertEqual(live.outputs.destination(omt)?.network?.settings.sourceName, savedOMTName)
        XCTAssertEqual(omtEditor.sourceName.stringValue, savedOMTName, "Invalid source name must restore the saved value")
        XCTAssertFalse(omtEditor.validationLabel.isHidden)
        // Switching back to Native must still display Profile picker and actions.
        manager.selectDestination(audience)
        XCTAssertTrue(manager.profilePicker.isDescendant(of: manager.view))
        XCTAssertFalse(manager.profilePicker.isHiddenOrHasHiddenAncestor)
    }

    func testNetworkOutputRouterAlphaKeyingStandbyClockTickingAndMultiHelperShutdown() async throws {
        var senders: [FakeNetworkSender] = []
        let clockBox = LockedDateBox(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 9, minute: 15, second: 30))!)
        let router = NetworkOutputRouter(senderFactory: { handler in
            let sender = FakeNetworkSender(handler: handler)
            senders.append(sender)
            return sender
        }, now: { clockBox.date })

        let store = OutputConfigurationStore(defaults: defaults(), displays: ProjectionDisplayManager(displays: { [] }))
        let ndiID = store.addNetwork(.ndi)
        var ndi = store.destination(ndiID)!
        ndi.enabled = true
        XCTAssertNil(store.update(ndi))
        let omtID = store.addNetwork(.omt)
        var omt = store.destination(omtID)!
        omt.enabled = true
        omt.assignment = .omt(.init(settings: omt.network!.settings, profileID: NativeOutputProfile.confidenceID))
        XCTAssertNil(store.update(omt))

        XCTAssertTrue(router.start(store.destination(ndiID)!))
        XCTAssertTrue(router.start(store.destination(omtID)!))
        XCTAssertEqual(senders.count, 2)
        senders[0].emitReady()
        senders[1].emitReady()
        await settle()

        let liveContent = NetworkScriptureContent(primary: "For God so loved the world", reference: "John 3:16")
        router.publish(.init(content: liveContent, blanked: false, revision: 1), destinations: store.destinations, profiles: store.profiles)
        let ndiLive = try XCTUnwrap(senders[0].rendered.last)
        XCTAssertTrue(ndiLive.transparent, "Transparent Alpha must key live scripture transparent even when Audience profile.transparent is false")
        XCTAssertFalse(ndiLive.standbyClock)
        XCTAssertNil(ndiLive.standbyClockText)

        XCTAssertNil(store.editNetworkDestination(ndiID) {
            $0.settings.keyMode = .chroma
            $0.settings.chromaColor = OutputColor(red: 0, green: 0, blue: 1)
        })
        router.reconcile(store.destinations)
        router.publish(.init(content: liveContent, blanked: false, revision: 2), destinations: store.destinations, profiles: store.profiles)
        XCTAssertEqual(senders[0].rendered.last?.transparent, false, "Chroma Colour must fill with this destination's chroma colour")
        XCTAssertEqual(senders[0].rendered.last?.profile.background, OutputColor(red: 0, green: 0, blue: 1))
        XCTAssertEqual(store.profile(NativeOutputProfile.audienceID)?.background, .black, "Per-destination chroma colour must not mutate the shared Audience profile")

        router.publish(.init(content: .empty, blanked: true, revision: 3), destinations: store.destinations, profiles: store.profiles)
        let omtClock1 = try XCTUnwrap(senders[1].rendered.last)
        XCTAssertTrue(omtClock1.standbyClock)
        XCTAssertFalse(omtClock1.transparent, "Opaque Confidence standby clock must retain its profile background under Transparent Alpha")
        XCTAssertEqual(omtClock1.standbyClockText, "09:15")

        clockBox.date = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 9, minute: 16, second: 0))!
        router.publish(.init(content: .empty, blanked: true, revision: 3), destinations: store.destinations, profiles: store.profiles)
        XCTAssertEqual(senders[1].rendered.last?.standbyClockText, "09:16")

        var transparentConfidence = store.profile(NativeOutputProfile.confidenceID)!
        transparentConfidence.transparent = true
        XCTAssertNil(store.updateProfile(transparentConfidence))
        router.publish(.init(content: .empty, blanked: true, revision: 3), destinations: store.destinations, profiles: store.profiles)
        XCTAssertEqual(senders[1].rendered.last?.transparent, true)

        senders[0].stopDelayNanoseconds = 0
        senders[1].stopDelayNanoseconds = 40_000_000
        await router.shutdown()
        XCTAssertTrue(senders[0].didFinishStopAndWait)
        XCTAssertTrue(senders[1].didFinishStopAndWait, "shutdown() must wait for all active helpers, not just the first")
    }

    func testStoppingOrFailingLastNetworkOutputClearsLiveStateAndReleasesSingleSleepActivity() async throws {
        var senders: [FakeNetworkSender] = []
        let router = NetworkOutputRouter(senderFactory: { handler in
            let sender = FakeNetworkSender(handler: handler)
            senders.append(sender)
            return sender
        })
        var begins = 0, ends = 0
        let sleep = ProjectionSleepPrevention(beginActivity: { _, _ in begins += 1; return NSObject() }, endActivity: { _ in ends += 1 })
        let live = LiveProjectionController(defaults: defaults(), projectionDisplays: ProjectionDisplayManager(displays: { [] }),
                                            sleepPrevention: sleep, network: router)
        defer { live.shutdown() }
        var audience = live.outputs.destinations[0]; audience.enabled = false
        XCTAssertNil(live.outputs.update(audience))
        let ndiID = live.outputs.addNetwork(.ndi)
        var ndi = live.outputs.destination(ndiID)!; ndi.enabled = true
        XCTAssertNil(live.outputs.update(ndi))

        live.publishRow(projection(), from: UUID())
        XCTAssertTrue(live.windowOpened); XCTAssertEqual(begins, 1); XCTAssertEqual(ends, 0)
        senders[0].emitReady(); await settle()
        live.stopNetworkOutput(ndiID)
        await settle()
        XCTAssertFalse(live.windowOpened, "Stopping the final network output must clear live state")
        XCTAssertNil(live.source); XCTAssertNil(live.projector.projection)
        XCTAssertEqual(ends, 1)
        senders[0].emitExited(); await settle()

        live.publishRow(projection(), from: UUID())
        XCTAssertTrue(live.windowOpened); XCTAssertEqual(begins, 2)
        senders[1].emitFailed("NDI runtime missing")
        senders[1].emitExited()
        await settle()
        XCTAssertFalse(live.windowOpened, "Failing the final network output must clear live state")
        XCTAssertNil(live.source); XCTAssertNil(live.projector.projection)
        XCTAssertEqual(live.message, "NDI runtime missing")
        XCTAssertEqual(ends, 2)
    }

    func testDefaultOutputMenuSupportsNetworkAppearanceAndWorkspaceControlsTrackOpenNetworkOutputs() throws {
        _ = NSApplication.shared
        let network = RecordingNetworkDriver()
        let live = LiveProjectionController(defaults: defaults(), projectionDisplays: ProjectionDisplayManager(displays: { [] }), network: network)
        defer { live.shutdown() }
        let omtID = live.outputs.addNetwork(.omt)
        var omt = live.outputs.destination(omtID)!; omt.enabled = true
        XCTAssertNil(live.outputs.update(omt))
        live.outputs.setDefaultDestination(omtID)

        let workspace = MainWorkspaceController(liveProjection: live); _ = workspace.view
        defer { workspace.shutdown() }
        workspace.rebuildOptionMenus()
        let menu = try XCTUnwrap(workspace.outputOptions.menu)
        XCTAssertEqual(menu.items.first { $0.title == "Projection monitor" }?.isEnabled, false)
        XCTAssertEqual(menu.items.first { $0.title == "Verse size" }?.isEnabled, true)
        XCTAssertEqual(menu.items.first { $0.title == "Text alignment" }?.isEnabled, true)
        let left = try XCTUnwrap(menu.items.first { $0.title == "Text alignment" }?.submenu?.items.first { $0.title == "Left" })
        NSApp.sendAction(left.action!, to: left.target, from: left)
        let editedProfileID = try XCTUnwrap(live.outputs.destination(omtID)?.network?.profileID)
        XCTAssertNotEqual(editedProfileID, NativeOutputProfile.audienceID)
        XCTAssertEqual(live.outputs.profile(editedProfileID)?.alignment, .left)
        XCTAssertEqual(live.outputs.profile(NativeOutputProfile.audienceID)?.alignment, .center)

        XCTAssertNil(live.startNetworkOutput(omtID))
        workspace.render()
        XCTAssertTrue(workspace.stopButton.isEnabled, "Standalone started network outputs must enable Stop")
        XCTAssertTrue(workspace.previewButton.isEnabled, "Standalone started network outputs must enable Preview")
    }

    func testNetworkOutputRouterRejectsStartWhileRetiringAndRecoversAfterExit() async throws {
        var senders: [FakeNetworkSender] = []
        let router = NetworkOutputRouter(senderFactory: { handler in
            let sender = FakeNetworkSender(handler: handler)
            senders.append(sender)
            return sender
        })
        let store = OutputConfigurationStore(defaults: defaults(), displays: ProjectionDisplayManager(displays: { [] }))
        let ndiID = store.addNetwork(.ndi)
        var ndi = store.destination(ndiID)!; ndi.enabled = true
        XCTAssertNil(store.update(ndi))

        XCTAssertTrue(router.start(ndi))
        XCTAssertEqual(senders.count, 1)
        senders[0].emitReady(); await settle()

        router.stop(ndiID)
        XCTAssertEqual(router.state(ndiID), .stopping(nil))
        XCTAssertFalse(router.start(ndi), "start() during retirement must fail instead of spawning a second helper")
        XCTAssertEqual(senders.count, 1)

        senders[0].emitExited(); await settle()
        XCTAssertEqual(router.state(ndiID), .stopped)
        XCTAssertTrue(router.start(ndi), "start() must succeed once the retiring generation has exited")
        XCTAssertEqual(senders.count, 2)
    }

    func testNetworkChromaColourEditorIsPerDestinationAndLegacySettingsDecodeDefaultChroma() throws {
        let legacyJSON = Data("""
            {"sourceID":"11111111-1111-1111-1111-111111111111","sourceName":"Legacy","width":1920,"height":1080,"frameRateNumerator":30,"frameRateDenominator":1,"keyMode":"chroma"}
            """.utf8)
        let decoded = try JSONDecoder().decode(NetworkOutputSettings.self, from: legacyJSON)
        XCTAssertEqual(decoded.chromaColor, .chromaGreen)

        _ = NSApplication.shared
        let live = LiveProjectionController(defaults: defaults(), projectionDisplays: ProjectionDisplayManager(displays: { [] }))
        defer { live.shutdown() }
        let ndiID = live.outputs.addNetwork(.ndi)
        let editor = NetworkOutputSettingsEditor(live: live, destinationID: ndiID); _ = editor.view
        editor.chromaColour.color = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 0.5)
        NSApp.sendAction(editor.chromaColour.action!, to: editor.chromaColour.target, from: editor.chromaColour)
        XCTAssertEqual(live.outputs.destination(ndiID)?.network?.settings.chromaColor, OutputColor(red: 0, green: 0, blue: 1, alpha: 1))
        XCTAssertEqual(live.outputs.profile(NativeOutputProfile.audienceID)?.background, .black, "Editing chroma colour must never mutate the shared profile")
    }
}

private final class LockedDateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ value: Date) { self.value = value }
    var date: Date {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

private final class FakeNetworkSender: NetworkSenderDriving, @unchecked Sendable {
    private let lock = NSLock()
    private let handler: @Sendable (NetworkSenderEvent) -> Void
    private var generation = UUID()
    private(set) var rendered: [NetworkTextRenderRequest] = []
    var stopDelayNanoseconds: UInt64 = 0
    private(set) var didFinishStopAndWait = false

    init(handler: @escaping @Sendable (NetworkSenderEvent) -> Void) { self.handler = handler }
    func startSender(generation: UUID, configuration: NetworkHelperConfiguration) {
        lock.withLock { self.generation = generation }
    }
    func selectContent(epoch: UInt64) {}
    func render(_ request: NetworkTextRenderRequest) {
        lock.withLock { rendered.append(request) }
    }
    func stop() {}
    func stopAndWait() async {
        let delay = lock.withLock { stopDelayNanoseconds }
        if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
        lock.withLock { didFinishStopAndWait = true }
    }
    func emitReady() { handler(.ready(lock.withLock { generation })) }
    func emitFailed(_ reason: String) { handler(.failed(lock.withLock { generation }, reason)) }
    func emitExited() { handler(.exited(lock.withLock { generation })) }
}

@MainActor
private final class RecordingNetworkDriver: NetworkOutputDriving {
    var stateChanged: ((UUID, NetworkOutputState) -> Void)?
    private(set) var started: [UUID] = []
    var stopped: [UUID] = []
    private(set) var published: [NetworkProjectionSnapshot] = []
    private var states: [UUID: NetworkOutputState] = [:]
    var activeIDs: Set<UUID> { Set(states.compactMap { $0.value.active ? $0.key : nil }) }
    func state(_ id: UUID) -> NetworkOutputState { states[id] ?? .stopped }
    func start(_ destination: OutputDestination) -> Bool {
        started.append(destination.id)
        states[destination.id] = .publishing
        return true
    }
    func stop(_ id: UUID) {
        stopped.append(id)
        states[id] = .stopped
    }
    func reconcile(_ destinations: [OutputDestination]) {}
    func publish(_ snapshot: NetworkProjectionSnapshot, destinations: [OutputDestination], profiles: [NativeOutputProfile]) {
        published.append(snapshot)
    }
    func shutdown() async {
        for id in Array(activeIDs) { stop(id) }
    }
}

