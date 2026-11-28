import AppKit
import Combine

/// The single native destination and reusable-profile editor, embedded in Settings.
@MainActor
final class ManageOutputsController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    let live: LiveProjectionController
    var displays: ProjectionDisplayManager { live.projectionDisplays }
    let table = NSTableView()
    let section = NSSegmentedControl(labels: ["Outputs", "Profiles"], trackingMode: .selectOne, target: nil, action: nil)
    let monitorPicker = NSPopUpButton()
    let profilePicker = NSPopUpButton()
    let nameField = NSTextField()
    let enabledButton = NSButton(checkboxWithTitle: "Enabled", target: nil, action: nil)
    let defaultButton = NSButton(title: "Make Default", target: nil, action: nil)
    let standbyClockButton = NSButton(checkboxWithTitle: "Show clock when empty or blanked", target: nil, action: nil)
    let statusLabel = NSTextField(wrappingLabelWithString: "")
    let validationLabel = NSTextField(wrappingLabelWithString: "")
    private let detailHost = NSView()
    let addOutputMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    let addNativeItem = NSMenuItem(title: "Native Monitor Output", action: nil, keyEquivalent: "")
    let addNDIItem = NSMenuItem(title: "NDI Output", action: nil, keyEquivalent: "")
    let addOMTItem = NSMenuItem(title: "OMT Output", action: nil, keyEquivalent: "")
    let removeOutputButton = NSButton(image: NSImage(named: NSImage.removeTemplateName)!, target: nil, action: nil)
    private let outputActions = NSStackView()
    let addProfileButton = NSButton(image: NSImage(named: NSImage.addTemplateName)!, target: nil, action: nil)
    private let profileActions = NSStackView()
    private var isReloadingTable = false
    private var formIssue: String?
    private var networkEditor: NetworkOutputSettingsEditor?
    private let networkBody = NSStackView()
    private var networkBodyBuilt = false
    private struct MonitorEntry: Equatable {
        var title: String
        var target: ProjectionMonitorTarget?
        var enabled: Bool
    }
    private var monitorEntries: [MonitorEntry] = []
    private var profileEntries: [String] = []
    private let closeButton = NSButton(title: "Close This Output", target: nil, action: nil)
    private let editProfileButton = NSButton(title: "Edit Profile…", target: nil, action: nil)
    private let clearBackgroundButton = NSButton(title: "Clear Background", target: nil, action: nil)
    private let identifyButton = NSButton(title: "Identify", target: nil, action: nil)
    private let monitorNameButton = NSButton(title: "Name Monitor…", target: nil, action: nil)
    private var selectedID: UUID?
    private enum DetailKey: Equatable { case native(UUID), network(UUID), profile(UUID), empty, recovery(String) }
    private var detailKey: DetailKey?
    private var selectedDetailKey: DetailKey {
        if let notice = live.outputs.recoveryNotice { return .recovery(notice) }
        guard let selectedID else { return .empty }
        if profilesMode { return .profile(selectedID) }
        return live.outputs.destination(selectedID)?.isNetworkDestination == true ? .network(selectedID) : .native(selectedID)
    }
    private struct NameEdit { let destinationID: UUID; var text: String }
    private var nameEdit: NameEdit?
    private var child: NSViewController?
    private var reusableProfileEditor: OutputProfileEditor?
    private var destinationForm: NSView?
    private let removedRemoteNoticeLabel = NSTextField(wrappingLabelWithString: "")
    private let destinationHeading = nativeLabel(weight: .semibold)
    private let nativeBody = NSStackView()
    private var nativeBodyBuilt = false
    private struct ListRow: Equatable { let id: UUID; let title: String; let subtitle: String; var isDefault = false }
    private var listRows: [ListRow] = []
    private var listSection = -1
    private var updatesEnabled = true
    private struct NativeInput: Equatable {
        let output: OutputDestination
        let configuration: OutputConfiguration
        let displayRevision: Int
        let openOutputs: Set<UUID>
        let hasScripture: Bool
        let blanked: Bool
        let issue: String?
    }
    private var nativeInput: NativeInput?
    private var subscriptions = Set<AnyCancellable>()
    private var reloadTask: Task<Void, Never>?
    var profileEditor: OutputProfileEditor? { child as? OutputProfileEditor }
    private var profilesMode: Bool { section.selectedSegment == 1 }
    private var editedDestination: OutputDestination? {
        guard updatesEnabled, !profilesMode else { return nil }
        return selectedID.flatMap(live.outputs.destination)
    }
    private var identifiers: [UUID] { profilesMode ? live.outputs.profiles.map(\.id) : live.outputs.destinations.map(\.id) }

    init(live: LiveProjectionController) {
        self.live = live
        super.init(nibName: nil, bundle: nil)
        addNativeItem.target = self; addNativeItem.action = #selector(addNativeOutput(_:))
        addNDIItem.target = self; addNDIItem.action = #selector(addNDIOutput(_:))
        addOMTItem.target = self; addOMTItem.action = #selector(addOMTOutput(_:))
        let menu = NSMenu(); menu.autoenablesItems = false
        let glyph = NSMenuItem(title: "+", action: nil, keyEquivalent: "")
        glyph.image = NSImage(named: NSImage.addTemplateName)
        menu.addItem(glyph); menu.addItem(addNativeItem); menu.addItem(addNDIItem); menu.addItem(addOMTItem)
        addOutputMenu.menu = menu; addOutputMenu.imagePosition = .imageOnly
        addOutputMenu.setAccessibilityLabel("Add output")
        addOutputMenu.toolTip = "Add a native, NDI, or OMT output."
        for publisher in [live.outputs.objectWillChange, live.objectWillChange, displays.objectWillChange] {
            publisher.sink { [weak self] _ in self?.scheduleReload() }.store(in: &subscriptions)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { reloadTask?.cancel() }
    override func loadView() {
        view = NSView()
        section.selectedSegment = 0; section.target = self; section.action = #selector(changeSection(_:))
        table.addTableColumn(NSTableColumn(identifier: .init("outputs")))
        table.headerView = nil; table.style = .sourceList; table.rowHeight = 48
        table.focusRingType = .none
        table.delegate = self; table.dataSource = self; table.allowsEmptySelection = false
        table.setAccessibilityLabel("Outputs and profiles")
        let list = NSScrollView(); list.hasVerticalScroller = true; list.documentView = table
        list.borderType = .bezelBorder; list.focusRingType = .none
        removeOutputButton.target = self; removeOutputButton.action = #selector(removeOutput(_:))
        removeOutputButton.setAccessibilityLabel("Remove output"); removeOutputButton.toolTip = "Remove the selected output."
        defaultButton.target = self; defaultButton.action = #selector(makeDefault(_:))
        for button in [addOutputMenu, removeOutputButton, defaultButton, addProfileButton] {
            button.bezelStyle = .rounded; button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let creationActions = horizontalStack([addOutputMenu, removeOutputButton], spacing: 4)
        for item in [creationActions, NSView(), defaultButton] { outputActions.addArrangedSubview(item) }
        outputActions.orientation = .horizontal; outputActions.alignment = .centerY; outputActions.spacing = 8
        addProfileButton.target = self; addProfileButton.action = #selector(addProfile(_:))
        addProfileButton.toolTip = "Create a profile from the selected profile."
        addProfileButton.setAccessibilityLabel("Add profile")
        profileActions.addArrangedSubview(addProfileButton); profileActions.addArrangedSubview(NSView())
        profileActions.orientation = .horizontal; profileActions.alignment = .centerY; profileActions.spacing = 0
        // This row detaches in Outputs mode. Keep its own dimensions so its
        // hit area survives reattachment instead of losing parent constraints.
        let sidebarWidth: CGFloat = 200
        for actions in [outputActions, profileActions] {
            NSLayoutConstraint.activate([actions.widthAnchor.constraint(equalToConstant: sidebarWidth),
                                         actions.heightAnchor.constraint(equalToConstant: 24)])
        }
        let listGroup = NSStackView(views: [list, outputActions, profileActions])
        listGroup.orientation = .vertical; listGroup.alignment = .leading; listGroup.spacing = 4
        for item in [list, outputActions, profileActions] { item.widthAnchor.constraint(equalTo: listGroup.widthAnchor).isActive = true }
        let sidebar = NSStackView(views: [section, listGroup])
        sidebar.orientation = .vertical; sidebar.alignment = .leading; sidebar.spacing = 8
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(sidebar); detailHost.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(detailHost)
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            sidebar.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
            sidebar.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16), sidebar.widthAnchor.constraint(equalToConstant: sidebarWidth),
            detailHost.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 16),
            detailHost.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            detailHost.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
            detailHost.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16)
        ])
        for item in sidebar.arrangedSubviews { item.widthAnchor.constraint(equalTo: sidebar.widthAnchor).isActive = true }
        nameField.delegate = self; nameField.setAccessibilityLabel("Output name")
        enabledButton.target = self; enabledButton.action = #selector(enabledChanged(_:))
        monitorPicker.target = self; monitorPicker.action = #selector(monitorChanged(_:))
        monitorPicker.setAccessibilityLabel("Monitor assignment"); monitorPicker.autoenablesItems = false
        profilePicker.target = self; profilePicker.action = #selector(profileChanged(_:)); profilePicker.setAccessibilityLabel("Appearance profile")
        statusLabel.font = .systemFont(ofSize: 12); statusLabel.textColor = .secondaryLabelColor
        validationLabel.font = .systemFont(ofSize: 12); validationLabel.textColor = .systemOrange
        removedRemoteNoticeLabel.font = .systemFont(ofSize: 12); removedRemoteNoticeLabel.textColor = .secondaryLabelColor
        reload()
    }
    override func viewDidAppear() {
        super.viewDidAppear()
        if view.window?.isVisible == true && !view.isHiddenOrHasHiddenAncestor { displays.refresh(); resumeUpdates() }
    }
    override func viewWillDisappear() { super.viewWillDisappear(); pauseUpdates() }
    func resumeUpdates() {
        updatesEnabled = true
        if let profileEditor { profileEditor.represent(profileEditor.profileID) }
        reload()
    }
    func pauseUpdates() {
        endNameEditing()
        updatesEnabled = false; reloadTask?.cancel(); reloadTask = nil; nativeInput = nil
        profileEditor?.deactivate()
    }
    private func scheduleReload() {
        guard updatesEnabled, isViewLoaded, reloadTask == nil else { return }
        reloadTask = Task { @MainActor [weak self] in
            await Task.yield(); guard let self, !Task.isCancelled else { return }
            self.reloadTask = nil; self.reload()
        }
    }
    func reload() {
        guard isViewLoaded, updatesEnabled else { return }
        if selectedID == nil || !identifiers.contains(selectedID!) { endNameEditing(); formIssue = nil; selectedID = identifiers.first }
        let rows = profilesMode ? live.outputs.profiles.map { ListRow(id: $0.id, title: $0.name, subtitle: "Reusable appearance") }
            : live.outputs.destinations.map {
                let kind = $0.networkTechnology?.title ?? "Native"
                return ListRow(id: $0.id, title: $0.name, subtitle: kind + ($0.enabled ? " · Enabled" : " · Disabled"),
                               isDefault: $0.id == live.outputs.configuration.defaultDestinationID)
            }
        isReloadingTable = true
        if rows != listRows || listSection != section.selectedSegment {
            listRows = rows; listSection = section.selectedSegment; table.reloadData()
        }
        if let id = selectedID, let index = listRows.firstIndex(where: { $0.id == id }), table.selectedRow != index {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        isReloadingTable = false
        if outputActions.isHidden != profilesMode {
            outputActions.isHidden = profilesMode
        }
        if profileActions.isHidden != !profilesMode { profileActions.isHidden = !profilesMode }
        addProfileButton.isEnabled = profilesMode && selectedID != nil && live.outputs.canEdit
        let canAdd = !profilesMode && live.outputs.canEdit && live.outputs.destinations.count < 16
        addOutputMenu.isEnabled = canAdd
        addNativeItem.isEnabled = canAdd
        addNDIItem.isEnabled = canAdd
        addOMTItem.isEnabled = canAdd
        removeOutputButton.isEnabled = editedDestination != nil && live.outputs.canEdit
        let isDefault = editedDestination?.id == live.outputs.configuration.defaultDestinationID && editedDestination != nil
        let defaultTitle = isDefault ? "Default" : "Make Default"
        if defaultButton.title != defaultTitle { defaultButton.title = defaultTitle }
        defaultButton.isEnabled = editedDestination != nil && !isDefault && live.outputs.canEdit
        defaultButton.toolTip = isDefault ? "This output is the default for the top-right controls."
            : "Make the selected output the default for the top-right controls without enabling it."
        defaultButton.setAccessibilityLabel(isDefault ? "Default output" : "Make selected output default")
        if detailKey != selectedDetailKey { buildDetail() }
        renderDestination()
        profileEditor?.refresh()
    }
    func numberOfRows(in tableView: NSTableView) -> Int { listRows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard listRows.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("outputRow")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? OutputListCell ?? OutputListCell()
        cell.identifier = identifier
        cell.textField?.stringValue = listRows[row].title; cell.detail.stringValue = listRows[row].subtitle
        cell.defaultLabel.isHidden = !listRows[row].isDefault
        cell.setAccessibilityLabel(listRows[row].title + ", " + listRows[row].subtitle + (listRows[row].isDefault ? ", Default" : ""))
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isReloadingTable, listRows.indices.contains(table.selectedRow) else { return }
        let id = listRows[table.selectedRow].id
        if selectedID != id { endNameEditing(); formIssue = nil; selectedID = id; reload() }
    }
    func selectDestination(_ id: UUID) { section.selectedSegment = 0; select(id) }
    func selectProfile(_ id: UUID) { section.selectedSegment = 1; select(id) }
    private func select(_ id: UUID) { endNameEditing(); formIssue = nil; selectedID = id; reload() }
    private func endNameEditing() {
        if nameField.currentEditor() != nil || profileEditor?.nameField.currentEditor() != nil || networkEditor?.sourceName.currentEditor() != nil {
            view.window?.makeFirstResponder(nil)
        }
        profileEditor?.finishNameEditing()
        networkEditor?.finishSourceNameEditing()
        if nameEdit != nil { controlTextDidEndEditing(.init(name: NSControl.textDidEndEditingNotification, object: nameField)) }
    }
    private func showDetail(_ content: NSView, controller: NSViewController? = nil) {
        if child !== controller {
            profileEditor?.deactivate()
            child?.removeFromParent(); child = controller
            if let controller { addChild(controller) }
        }
        if content.superview !== detailHost {
            pin(content, to: detailHost)
        }
        // Keep the two reusable forms attached, preserving AppKit's solved
        // constraints and text sizes across section changes. Hidden forms have
        // no UI subscriptions or active editing callbacks.
        let retainForms = selectedID != nil && live.outputs.recoveryNotice == nil
        for subview in detailHost.subviews {
            if subview !== content && (!retainForms || (subview !== destinationForm && subview !== reusableProfileEditor?.view)) {
                subview.removeFromSuperview()
            } else if subview.isHidden != (subview !== content) { subview.isHidden = subview !== content }
        }
    }
    private func buildDetail() {
        detailKey = selectedDetailKey
        if let notice = live.outputs.recoveryNotice {
            let label = NSTextField(wrappingLabelWithString: notice)
            let restore = NSButton(title: "Restore Defaults", target: self, action: #selector(restoreDefaults(_:)))
            let stack = NSStackView(views: [label, restore]); stack.orientation = .vertical; stack.alignment = .leading
            showDetail(stack); return
        }
        guard let id = selectedID else {
            // The detail fills Settings. Pinning a label itself to all four
            // edges also makes its intrinsic height the pane's maximum height.
            let empty = NSView()
            let message = live.outputs.removedRemoteOutputsNotice ?? "Add an output to get started."
            let label = nativeLabel(message)
            label.translatesAutoresizingMaskIntoConstraints = false
            empty.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: empty.leadingAnchor),
                label.topAnchor.constraint(equalTo: empty.topAnchor),
                label.trailingAnchor.constraint(lessThanOrEqualTo: empty.trailingAnchor)
            ])
            showDetail(empty); return
        }
        if profilesMode {
            let editor = reusableProfileEditor ?? OutputProfileEditor(store: live.outputs, profileID: id)
            reusableProfileEditor = editor
            editor.onStandbyChanged = { [weak live] profileID, enabled in
                live?.refreshPreferences()
                if enabled { live?.showStandbyOutputs(using: profileID) }
            }
            editor.represent(id)
            showDetail(editor.view, controller: editor); return
        }
        guard let destination = live.outputs.destination(id) else { return }
        if destinationForm == nil { destinationForm = makeDestinationForm() }
        let heading = destination.networkTechnology.map { $0.title + " output" } ?? "Native output"
        if destinationHeading.stringValue != heading { destinationHeading.stringValue = heading }
        if !nativeBodyBuilt { buildNativeBody(); nativeBodyBuilt = true }
        if !networkBodyBuilt { buildNetworkBody(); networkBodyBuilt = true }
        nativeBody.isHidden = destination.isNetworkDestination
        networkBody.isHidden = !destination.isNetworkDestination
        if destination.isNetworkDestination {
            if networkEditor?.destinationID != id {
                networkEditor?.finishSourceNameEditing()
                networkEditor?.removeFromParent()
                let editor = NetworkOutputSettingsEditor(live: live, destinationID: id)
                networkEditor = editor; addChild(editor)
                networkBody.arrangedSubviews.forEach { networkBody.removeArrangedSubview($0); $0.removeFromSuperview() }
                networkBody.addArrangedSubview(editor.view)
                networkBody.addArrangedSubview(editor.configurationView)
                for item in networkBody.arrangedSubviews { item.widthAnchor.constraint(equalTo: networkBody.widthAnchor).isActive = true }
            }
            networkEditor?.render()
        }
        showDetail(destinationForm!)
    }
    private func makeDestinationForm() -> NSView {
        editProfileButton.target = self; editProfileButton.action = #selector(editProfile(_:))
        clearBackgroundButton.target = self; clearBackgroundButton.action = #selector(clearBackground(_:))
        clearBackgroundButton.toolTip = "Make the background transparent for every output using this profile."
        let profileRow = pickerRow("Profile", profilePicker, actions: [editProfileButton, clearBackgroundButton])
        let stack = WorkspaceColumnStack(content: [removedRemoteNoticeLabel, destinationHeading, outputRow("Name", nameField), validationLabel, enabledButton, profileRow, nativeBody, networkBody])
        stack.spacing = 12
        nativeBody.orientation = .vertical; nativeBody.alignment = .leading; nativeBody.spacing = 12
        networkBody.orientation = .vertical; networkBody.alignment = .leading; networkBody.spacing = 12
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        let document = OutputEditorDocumentView(); document.translatesAutoresizingMaskIntoConstraints = false; scroll.documentView = document
        stack.translatesAutoresizingMaskIntoConstraints = false; document.addSubview(stack)
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 8), stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 8), stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -16)
        ])
        return scroll
    }
    private func buildNetworkBody() {
        // Populated per selected destination in buildDetail().
    }
    private func buildNativeBody() {
        let stack = nativeBody
        identifyButton.target = self; identifyButton.action = #selector(identifyMonitor(_:))
        monitorNameButton.target = self; monitorNameButton.action = #selector(nameMonitor(_:))
        stack.addArrangedSubview(pickerRow("Monitor", monitorPicker, actions: [identifyButton, monitorNameButton]))
        stack.addArrangedSubview(statusLabel)
        standbyClockButton.target = self; standbyClockButton.action = #selector(standbyClockChanged(_:))
        standbyClockButton.toolTip = "Applies to every output using the selected profile."
        stack.addArrangedSubview(standbyClockButton)
        closeButton.target = self; closeButton.action = #selector(closeOutput(_:)); stack.addArrangedSubview(closeButton)
        let hint = NSTextField(wrappingLabelWithString: "All outputs follow the committed passage. The clock setting belongs to the selected profile. Close this output before changing its monitor. Missing monitors retain their assignments and require explicit reopening.")
        hint.font = .systemFont(ofSize: 12); hint.textColor = .secondaryLabelColor; stack.addArrangedSubview(hint)
        for item in stack.arrangedSubviews { item.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
    }
    private func pickerRow(_ title: String, _ picker: NSPopUpButton, actions: [NSButton]) -> NSView {
        for button in actions {
            button.bezelStyle = .rounded; button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
            button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        // Equal widths derive from the larger intrinsic button size. The
        // compact action group shares the picker's leading edge.
        let actionRow = horizontalStack(actions, spacing: 8)
        actions[0].widthAnchor.constraint(equalTo: actions[1].widthAnchor).isActive = true
        let group = NSStackView(views: [picker, actionRow])
        group.orientation = .vertical; group.alignment = .leading; group.spacing = 6
        picker.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
        let row = outputRow(title, group)
        row.alignment = .top
        return row
    }
    private func renderDestination() {
        guard !profilesMode, let id = selectedID, let output = live.outputs.destination(id) else { return }
        let remoteNotice = live.outputs.removedRemoteOutputsNotice
        if removedRemoteNoticeLabel.stringValue != (remoteNotice ?? "") { removedRemoteNoticeLabel.stringValue = remoteNotice ?? "" }
        if removedRemoteNoticeLabel.isHidden != (remoteNotice == nil) { removedRemoteNoticeLabel.isHidden = remoteNotice == nil }
        if nameField.currentEditor() == nil, nameField.stringValue != output.name { nameField.stringValue = output.name }
        if validationLabel.stringValue != (formIssue ?? "") { validationLabel.stringValue = formIssue ?? "" }
        if validationLabel.isHidden != (formIssue == nil) { validationLabel.isHidden = formIssue == nil }
        if enabledButton.state != (output.enabled ? .on : .off) { enabledButton.state = output.enabled ? .on : .off }
        let profileID = output.profileID
        let profileEntries = live.outputs.profiles.map { $0.id.uuidString + ":" + $0.name }
        if profileEntries != self.profileEntries {
            self.profileEntries = profileEntries; profilePicker.removeAllItems()
            for profile in live.outputs.profiles {
                let item = NSMenuItem(title: profile.name, action: nil, keyEquivalent: "")
                item.representedObject = profile.id; profilePicker.menu?.addItem(item)
            }
        }
        if let profileID {
            profilePicker.select(profilePicker.itemArray.first { $0.representedObject as? UUID == profileID })
            editProfileButton.isEnabled = live.outputs.canEdit
            clearBackgroundButton.isEnabled = live.outputs.canEdit && live.outputs.profile(profileID)?.transparent == false
        }
        if let assignment = output.network {
            networkEditor?.render()
            _ = assignment
            return
        }
        guard let assignment = output.native else { return }
        let input = NativeInput(output: output, configuration: live.outputs.configuration, displayRevision: displays.revision,
                                openOutputs: Set(live.nativeOutputs.keys), hasScripture: live.projector.projection != nil,
                                blanked: live.projector.isBlanked, issue: formIssue)
        guard input != nativeInput else { return }
        nativeInput = input
        var entries = [MonitorEntry(title: "None", target: nil, enabled: true)]
        let connected = displays.displays.map(\.target)
        var targets = connected + displays.knownTargets.filter { target in !connected.contains { $0.identity == target.identity } }
        if let target = assignment.monitor, !targets.contains(where: { $0.identity == target.identity }) { targets.append(target) }
        for target in targets {
            var candidate = output; candidate.assignment = .native(.init(monitor: target, profileID: assignment.profileID))
            entries.append(MonitorEntry(title: displays.label(for: target) + (displays.resolve(target) == nil ? " · Unavailable" : ""),
                target: target, enabled: displays.problem(for: target) == nil && live.outputs.conflict(for: candidate) == nil))
        }
        if entries != monitorEntries {
            monitorEntries = entries; monitorPicker.removeAllItems()
            for entry in entries {
                monitorPicker.addItem(withTitle: entry.title)
                monitorPicker.lastItem?.representedObject = entry.target; monitorPicker.lastItem?.isEnabled = entry.enabled
            }
        }
        if assignment.monitor == nil { monitorPicker.selectItem(at: 0) }
        if let item = monitorPicker.itemArray.first(where: { ($0.representedObject as? ProjectionMonitorTarget)?.identity == assignment.monitor?.identity }), assignment.monitor != nil { monitorPicker.select(item) }
        monitorPicker.isEnabled = live.nativeOutputs[id] == nil
        let showsClock = live.outputs.profile(assignment.profileID)?.standby == .clock
        standbyClockButton.state = showsClock ? .on : .off
        standbyClockButton.isEnabled = live.outputs.canEdit
        closeButton.isEnabled = live.nativeOutputs[id] != nil
        identifyButton.isEnabled = assignment.monitor.map(displays.canIdentify) ?? false
        monitorNameButton.isEnabled = assignment.monitor.map(displays.canRename) ?? false
        statusLabel.stringValue = live.outputs.conflict(for: output) ?? assignment.monitor.flatMap { displays.problem(for: $0) }
            ?? (assignment.monitor == nil ? "Choose a monitor, or keep None to leave this output unassigned."
                : !output.enabled ? "Enable this output to use its assigned monitor."
                : live.nativeOutputs[id] != nil ? (showsClock && (live.projector.projection == nil || live.projector.isBlanked)
                    ? "Clock standby." : "Output open. Its appearance follows this profile.")
                : showsClock && (live.projector.projection == nil || live.projector.isBlanked)
                    ? "Re-enable this output to reopen its clock, or project a passage."
                    : "Project a passage to open this output.")
    }
    func controlTextDidBeginEditing(_ notification: Notification) {
        guard notification.object as? NSTextField === nameField, !profilesMode, let selectedID else { return }
        nameEdit = NameEdit(destinationID: selectedID, text: nameField.stringValue)
    }
    func controlTextDidChange(_ notification: Notification) {
        guard notification.object as? NSTextField === nameField else { return }
        nameEdit?.text = nameField.stringValue
    }
    func controlTextDidEndEditing(_ notification: Notification) {
        guard notification.object as? NSTextField === nameField, let edit = nameEdit else { return }
        nameEdit = nil
        guard var output = live.outputs.destination(edit.destinationID) else { return }
        // The same NSTextField is reused as selection changes. Its visible value
        // may already belong to another output when the old editor ends.
        let text = selectedID == edit.destinationID && !profilesMode ? nameField.stringValue : edit.text
        output.name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let issue = live.outputs.update(output)
        if selectedID == edit.destinationID && !profilesMode {
            formIssue = issue
            // AppKit can retain currentEditor during the end notification, so
            // renderDestination's active-draft guard cannot restore this value.
            nameField.stringValue = live.outputs.destination(edit.destinationID)?.name ?? output.name
        }
        reload()
    }
    @objc private func changeSection(_ sender: Any?) { endNameEditing(); formIssue = nil; selectedID = nil; detailKey = nil; reload() }
    @objc private func addNativeOutput(_ sender: Any?) {
        guard updatesEnabled, !profilesMode, live.outputs.canEdit else { return }
        endNameEditing(); selectDestination(live.outputs.addNative())
    }
    @objc private func addNDIOutput(_ sender: Any?) {
        guard updatesEnabled, !profilesMode, live.outputs.canEdit else { return }
        endNameEditing(); selectDestination(live.outputs.addNetwork(.ndi))
    }
    @objc private func addOMTOutput(_ sender: Any?) {
        guard updatesEnabled, !profilesMode, live.outputs.canEdit else { return }
        endNameEditing(); selectDestination(live.outputs.addNetwork(.omt))
    }
    @objc private func addProfile(_ sender: Any?) {
        guard updatesEnabled, profilesMode, let selectedID else { return }
        endNameEditing()
        if let id = live.outputs.duplicateProfile(selectedID) { selectProfile(id) }
    }
    @objc private func removeOutput(_ sender: Any?) { if let id = editedDestination?.id { endNameEditing(); live.outputs.remove(id); live.refreshPreferences(); selectedID = nil; detailKey = nil; reload() } }
    @objc private func enabledChanged(_ sender: Any?) {
        guard var output = editedDestination else { return }
        output.enabled = enabledButton.state == .on
        formIssue = live.outputs.update(output); live.refreshPreferences(); reload()
        if formIssue == nil, output.enabled { live.showStandby(output.id); reload() }
    }
    @objc private func makeDefault(_ sender: Any?) {
        guard let output = editedDestination else { return }
        endNameEditing()
        live.outputs.setDefaultDestination(output.id)
        reload()
    }
    @objc private func monitorChanged(_ sender: Any?) {
        guard var output = editedDestination, var assignment = output.native else { return }
        assignment.monitor = monitorPicker.selectedItem?.representedObject as? ProjectionMonitorTarget
        output.assignment = .native(assignment)
        formIssue = live.outputs.update(output); live.refreshPreferences()
        if formIssue == nil { live.showStandby(output.id) }
        reload()
    }
    @objc private func profileChanged(_ sender: Any?) {
        guard var output = editedDestination,
              let id = profilePicker.selectedItem?.representedObject as? UUID else { return }
        switch output.assignment {
        case .native(var assignment):
            assignment.profileID = id; assignment.quickEditProfileID = nil
            output.assignment = .native(assignment)
        case .ndi(var assignment):
            assignment.profileID = id; assignment.quickEditProfileID = nil
            output.assignment = .ndi(assignment)
        case .omt(var assignment):
            assignment.profileID = id; assignment.quickEditProfileID = nil
            output.assignment = .omt(assignment)
        }
        formIssue = live.outputs.update(output)
        live.refreshPreferences()
        if formIssue == nil, output.native != nil { live.showStandby(output.id) }
        detailKey = nil; reload()
    }
    @objc private func standbyClockChanged(_ sender: NSButton) {
        guard let id = editedDestination?.profileID,
              var profile = live.outputs.profile(id) else { return }
        profile.standby = sender.state == .on ? .clock : .hidden
        live.outputs.updateProfile(profile); live.refreshPreferences()
        if profile.standby == .clock { live.showStandbyOutputs(using: id) }
        reload()
    }
    @objc private func editProfile(_ sender: Any?) { if let id = editedDestination?.profileID { selectProfile(id) } }
    @objc private func clearBackground(_ sender: Any?) {
        guard let id = editedDestination?.profileID,
              var profile = live.outputs.profile(id) else { return }
        profile.transparent = true
        formIssue = live.outputs.updateProfile(profile)
        live.refreshPreferences(); reload()
    }
    @objc private func identifyMonitor(_ sender: Any?) { if let target = editedDestination?.native?.monitor { displays.identify(target) } }
    @objc private func nameMonitor(_ sender: Any?) {
        guard let target = editedDestination?.native?.monitor, let parent = view.window, parent.attachedSheet == nil else { return }
        let sheet = NSWindow(contentRect: .init(x: 0, y: 0, width: 440, height: 310), styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false; sheet.contentViewController = ProjectionMonitorNameController(displays: displays, target: target)
        parent.beginSheet(sheet) { _ in sheet.orderOut(nil) }
    }
    @objc private func closeOutput(_ sender: Any?) { if let id = editedDestination?.id { live.closeNativeOutput(id); reload() } }
    @objc private func restoreDefaults(_ sender: Any?) { guard updatesEnabled else { return }; live.outputs.restoreDefaults(); selectedID = nil; detailKey = nil; reload() }
}

@MainActor
final class OutputEditorDocumentView: NSView { override var isFlipped: Bool { true } }

@MainActor
private final class OutputListCell: NSTableCellView {
    let detail = nativeLabel(size: 11)
    let defaultLabel = nativeLabel("Default", size: 10, weight: .medium)
    init() {
        super.init(frame: .zero)
        let label = nativeLabel(weight: .medium)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        detail.textColor = .secondaryLabelColor
        defaultLabel.textColor = .secondaryLabelColor
        defaultLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let heading = horizontalStack([label, defaultLabel], spacing: 6)
        let stack = NSStackView(views: [heading, detail]); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 3
        heading.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        textField = label; pin(stack, to: self, inset: 6)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

@MainActor
func outputRow(_ title: String, _ control: NSView) -> NSStackView {
    let label = nativeLabel(title); label.widthAnchor.constraint(equalToConstant: 112).isActive = true
    return horizontalStack([label, control], spacing: 12)
}
