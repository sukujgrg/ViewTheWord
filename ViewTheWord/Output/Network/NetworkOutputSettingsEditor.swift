import AppKit
import Combine

/// Operations stay above the destination's scrolling configuration form.
@MainActor
final class NetworkOutputSettingsEditor: NSViewController, NSTextFieldDelegate {
    let live: LiveProjectionController
    let destinationID: UUID
    let sourceName = NSTextField()
    let formatLabel = NSTextField(wrappingLabelWithString: "")
    let informationButton = NSButton()
    let keyMode = NSPopUpButton()
    let chromaColour = NSColorWell()
    let transparencyNotice = NSTextField(wrappingLabelWithString: "")
    let configurationView = NSStackView()
    let startButton = NSButton(title: "Start Output", target: nil, action: nil)
    let statusLabel = NSTextField(wrappingLabelWithString: "")
    let publishedNameLabel = NSTextField(wrappingLabelWithString: "")
    let performanceLabel = NSTextField(wrappingLabelWithString: "")
    let warningLabel = NSTextField(wrappingLabelWithString: "")
    let validationLabel = NSTextField(wrappingLabelWithString: "")
    private var subscription: AnyCancellable?
    private var chromaColourRow: NSView?
    private var sourceNameDraft: String?
    private var sourceNameProblem: String?
    private var actionProblem: String?
    private var destination: OutputDestination? { live.outputs.destination(destinationID) }
    private var technology: NetworkOutputTechnology { destination?.networkTechnology ?? .ndi }
    private var network: any NetworkOutputDriving { live.network }

    init(live: LiveProjectionController, destinationID: UUID) {
        self.live = live; self.destinationID = destinationID
        super.init(nibName: nil, bundle: nil)
        if let router = live.network as? NetworkOutputRouter {
            subscription = router.objectWillChange.sink { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, self.isViewLoaded, self.view.window?.isVisible == true, !self.view.isHiddenOrHasHiddenAncestor else { return }
                    self.render()
                }
            }
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func loadView() {
        let operations = NSStackView(); operations.orientation = .vertical; operations.alignment = .leading; operations.spacing = 6
        view = operations
        let title = heading(technology.title + " Output")
        startButton.target = self; startButton.action = #selector(toggle(_:)); startButton.bezelStyle = .rounded
        startButton.setContentHuggingPriority(.required, for: .horizontal)
        startButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        operations.addArrangedSubview(horizontal([title, NSView(), startButton]))
        publishedNameLabel.maximumNumberOfLines = 2; publishedNameLabel.lineBreakMode = .byTruncatingMiddle
        for label in [statusLabel, publishedNameLabel, performanceLabel, warningLabel] {
            styleSecondary(label)
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            operations.addArrangedSubview(label)
        }
        warningLabel.textColor = .systemOrange
        for child in operations.arrangedSubviews { child.widthAnchor.constraint(equalTo: operations.widthAnchor).isActive = true }
        operations.setHuggingPriority(.required, for: .vertical)

        let form = configurationView; form.orientation = .vertical; form.alignment = .leading; form.spacing = 10
        sourceName.delegate = self; sourceName.setAccessibilityLabel(technology.title + " source name")
        sourceName.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        form.addArrangedSubview(row("Source Name", sourceName))
        styleSecondary(validationLabel); validationLabel.textColor = .systemOrange; form.addArrangedSubview(validationLabel)
        formatLabel.stringValue = technology == .ndi
            ? "1920 × 1080 · 30 fps · NDI High Bandwidth"
            : "1920 × 1080 · 30 fps · OMT VMX"
        styleSecondary(formatLabel); form.addArrangedSubview(formatLabel)
        keyMode.addItems(withTitles: ["Transparent Alpha", "Chroma Colour"])
        keyMode.target = self; keyMode.action = #selector(keyChanged(_:)); keyMode.setAccessibilityLabel(technology.title + " transparency")
        form.addArrangedSubview(row("Transparency", keyMode))
        styleSecondary(transparencyNotice); form.addArrangedSubview(transparencyNotice)
        chromaColour.target = self; chromaColour.action = #selector(chromaColourChanged(_:))
        chromaColour.setAccessibilityLabel("Chroma Colour")
        chromaColour.toolTip = "Sets the chroma-key background colour for this network output."
        let colourRow = row("Chroma Colour", chromaColour)
        chromaColourRow = colourRow; form.addArrangedSubview(colourRow)
        let hint = NSTextField(wrappingLabelWithString: "Receivers discover the source by name after you start it. Source name changes stop the output; start it again after Stopping finishes. Projection updates a live source; browsing never starts one.")
        styleSecondary(hint); form.addArrangedSubview(hint)
        informationButton.title = technology == .ndi ? "NDI Runtime and Information…" : "OMT Information…"
        informationButton.target = self; informationButton.action = #selector(openInformation(_:))
        informationButton.bezelStyle = .rounded
        form.addArrangedSubview(informationButton)
        for child in form.arrangedSubviews { child.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true }
        render()
    }
    func render() {
        guard isViewLoaded, let destination, let assignment = destination.network else { return }
        let settings = assignment.settings
        if sourceName.currentEditor() == nil {
            let value = sourceNameDraft ?? settings.sourceName
            if sourceName.stringValue != value { sourceName.stringValue = value }
        }
        let validation = sourceNameProblem ?? actionProblem
        if validationLabel.stringValue != (validation ?? "") { validationLabel.stringValue = validation ?? "" }
        if validationLabel.isHidden != (validation == nil) { validationLabel.isHidden = validation == nil }
        keyMode.selectItem(at: settings.keyMode == .alpha ? 0 : 1)
        chromaColour.color = settings.chromaColor.nsColor
        chromaColourRow?.isHidden = settings.keyMode != .chroma
        transparencyNotice.stringValue = settings.keyMode == .alpha
            ? "Transparent Alpha keys live scripture and empty frames transparent at receivers that support alpha. Standby clocks keep their profile's background setting."
            : "Chroma Colour fills the canvas with this output's selected chroma colour for receivers that key on that colour."
        let state = network.state(destinationID)
        statusLabel.stringValue = state.title(for: technology)
        publishedNameLabel.stringValue = state.active ? "Published as \(settings.sourceName)" : "Not publishing"
        performanceLabel.stringValue = network.performanceNotice(destinationID) ?? ""
        performanceLabel.isHidden = performanceLabel.stringValue.isEmpty
        warningLabel.stringValue = state.failureReason ?? network.publicationWarning(destinationID) ?? ""
        warningLabel.isHidden = warningLabel.stringValue.isEmpty
        let busy = !state.canStart && state.active == false && {
            if case .stopping = state { return true }; return false
        }()
        startButton.title = state.active ? "Stop Output" : (state.canStart ? (state.failureReason == nil ? "Start Output" : "Retry") : "Stopping…")
        startButton.isEnabled = destination.enabled && (state.active || state.canStart) && !busy
    }
    @objc private func toggle(_ sender: Any?) {
        actionProblem = nil
        let state = network.state(destinationID)
        if state.active { live.stopNetworkOutput(destinationID) }
        else { actionProblem = live.startNetworkOutput(destinationID) }
        render()
    }
    @objc private func keyChanged(_ sender: Any?) {
        let mode: NetworkOutputSettings.KeyMode = keyMode.indexOfSelectedItem == 0 ? .alpha : .chroma
        _ = live.outputs.editNetworkDestination(destinationID) { $0.settings.keyMode = mode }
        live.refreshNetworkPublication(); render()
    }
    @objc private func chromaColourChanged(_ sender: Any?) {
        let sampled = OutputColor(chromaColour.color)
        let opaque = OutputColor(red: sampled.red, green: sampled.green, blue: sampled.blue, alpha: 1)
        _ = live.outputs.editNetworkDestination(destinationID) { $0.settings.chromaColor = opaque }
        live.refreshNetworkPublication(); render()
    }
    @objc private func openInformation(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = technology == .ndi ? "NDI Runtime" : "OMT Runtime"
        alert.informativeText = technology == .ndi
            ? "NDI uses the separately installed macOS runtime. Only the ViewTheWord network helper loads it. Native projection does not require NDI."
            : "OMT uses the bundled libraries inside ViewTheWord. Native projection does not require OMT."
        if let window = view.window {
            guard window.attachedSheet == nil else { return }
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
    func controlTextDidBeginEditing(_ notification: Notification) {
        guard notification.object as? NSTextField === sourceName else { return }
        sourceNameDraft = sourceName.stringValue; sourceNameProblem = nil
    }
    func controlTextDidChange(_ notification: Notification) {
        guard notification.object as? NSTextField === sourceName else { return }
        sourceNameDraft = sourceName.stringValue
        sourceNameProblem = NetworkOutputSettings.validName(sourceName.stringValue) ? nil : "Use a source name up to 120 characters without \\ / : * ? \" < > |."
        render()
    }
    func controlTextDidEndEditing(_ notification: Notification) {
        guard notification.object as? NSTextField === sourceName else { return }
        finishSourceNameEditing()
    }
    func finishSourceNameEditing() {
        guard let raw = sourceNameDraft ?? (sourceName.currentEditor() != nil ? sourceName.stringValue : nil) else { return }
        let draft = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        sourceNameDraft = nil
        if !NetworkOutputSettings.validName(draft) {
            sourceNameProblem = "Use a source name up to 120 characters without \\ / : * ? \" < > |."
            // AppKit can retain currentEditor during the end notification, so
            // render()'s active-draft guard cannot restore the saved value.
            sourceName.stringValue = destination?.network?.settings.sourceName ?? ""
            render(); return
        }
        sourceNameProblem = live.outputs.editNetworkDestination(destinationID) { $0.settings.sourceName = draft }
        sourceName.stringValue = destination?.network?.settings.sourceName ?? draft
        render()
    }
    private func heading(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        return label
    }
    private func styleSecondary(_ label: NSTextField) {
        label.isEditable = false; label.isBordered = false; label.drawsBackground = false
        label.font = .systemFont(ofSize: 12); label.textColor = .secondaryLabelColor
        label.maximumNumberOfLines = 0
    }
    private func row(_ title: String, _ control: NSView) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let stack = NSStackView(views: [label, control]); stack.orientation = .horizontal; stack.alignment = .centerY; stack.spacing = 8
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return stack
    }
    private func horizontal(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views); stack.orientation = .horizontal; stack.alignment = .centerY; stack.spacing = 8
        return stack
    }
}
