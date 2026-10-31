import AppKit
import Combine

struct OutputColor: Codable, Equatable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double = 1
    static let white = Self(red: 1, green: 1, blue: 1)
    static let black = Self(red: 0, green: 0, blue: 0)
    static let reference = Self(red: 0.1, green: 0.48, blue: 1)
    static let names = Self(red: 0.18, green: 0.7, blue: 0.75)
    static let chromaGreen = Self(red: 0, green: 1, blue: 0)
    var isValid: Bool { [red, green, blue, alpha].allSatisfy { $0.isFinite && (0...1).contains($0) } }
    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }
    init(_ color: NSColor) {
        let rgb = color.usingColorSpace(.sRGB) ?? .white
        self.init(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent, alpha: rgb.alphaComponent)
    }
}

enum OutputFontFamily: String, Codable, CaseIterable, Sendable { case system, serif, rounded, monospaced }
enum OutputFontWeight: String, Codable, CaseIterable, Sendable { case regular, medium, bold, heavy }
enum OutputTranslationLayout: String, Codable, CaseIterable, Sendable { case horizontal, vertical }
enum OutputPlacement: String, Codable, CaseIterable, Sendable { case fullFrame, lowerThird }
enum OutputStandby: String, Codable, CaseIterable, Sendable { case hidden, clock }

struct OutputTypography: Codable, Equatable, Sendable {
    var size: Double
    var family: OutputFontFamily = .system
    var weight: OutputFontWeight = .heavy
    var isValid: Bool { size.isFinite && (1...200).contains(size) }
    var nsWeight: NSFont.Weight {
        switch weight { case .regular: .regular; case .medium: .medium; case .bold: .bold; case .heavy: .heavy }
    }
    func font(size: CGFloat? = nil) -> NSFont {
        let size = size ?? self.size
        if family == .monospaced { return .monospacedSystemFont(ofSize: size, weight: nsWeight) }
        let base = NSFont.systemFont(ofSize: size, weight: nsWeight)
        let design: NSFontDescriptor.SystemDesign = family == .serif ? .serif : family == .rounded ? .rounded : .default
        return base.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }
}

/// Appearance only. Bible selection and fetching belong to the passage workflow.
struct NativeOutputProfile: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var verse = OutputTypography(size: AppDefaults.verseFontSize)
    var reference = OutputTypography(size: AppDefaults.referenceFontSize, weight: .bold)
    var translationNames = OutputTypography(size: AppDefaults.referenceFontSize, weight: .bold)
    var primaryColor = OutputColor.white
    var secondaryColor = OutputColor.white
    var referenceColor = OutputColor.reference
    var translationNamesColor = OutputColor.names
    var background = OutputColor.black
    var transparent = false
    var padding = AppDefaults.projectorPadding
    var alignment = ProjectorTextAlignmentMode.center
    var readingDirection = ProjectorReadingDirectionMode.auto
    var translationLayout = OutputTranslationLayout.horizontal
    var placement = OutputPlacement.fullFrame
    var showPrimary = true
    var showSecondary = true
    var showReference = true
    var showTranslationNames = true
    // Standby clocks are available to every native profile. Confidence opts in by default.
    var standby = OutputStandby.hidden

    static let audienceID = UUID(uuidString: "A0000000-0000-0000-0000-000000000001")!
    static let confidenceID = UUID(uuidString: "A0000000-0000-0000-0000-000000000002")!
    static let lowerThirdID = UUID(uuidString: "A0000000-0000-0000-0000-000000000003")!
    static var audience: Self { Self(id: audienceID, name: "Audience") }
    static var confidence: Self {
        var profile = Self(id: confidenceID, name: "Confidence")
        profile.translationLayout = .vertical; profile.standby = .clock
        return profile
    }
    static var lowerThird: Self {
        var profile = Self(id: lowerThirdID, name: "Lower Third")
        profile.verse.size = 48; profile.reference.size = 28; profile.translationNames.size = 22
        profile.background = .chromaGreen; profile.placement = .lowerThird
        profile.alignment = .left; profile.showSecondary = false
        return profile
    }
    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 80 &&
        verse.isValid && reference.isValid && translationNames.isValid &&
        [primaryColor, secondaryColor, referenceColor, translationNamesColor, background].allSatisfy(\.isValid) &&
        padding.isFinite && (0...200).contains(padding)
    }
    /// Used by both output and preview. Missing secondary consumes no layout space.
    func components(in data: ProjectorViewData) -> OutputScriptureComponents {
        let secondary = data.secondaryText.flatMap { text in
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text == "\u{200c}" ? nil : text
        }
        return OutputScriptureComponents(primary: showPrimary ? data.primaryText : nil,
            secondary: showSecondary ? secondary : nil, reference: showReference ? data.title : nil,
            primaryName: showTranslationNames && showPrimary ? data.primaryTranslationName : nil,
            secondaryName: showTranslationNames && showSecondary && secondary != nil ? data.secondaryTranslationName : nil)
    }
}

struct OutputScriptureComponents: Equatable {
    let primary: String?
    let secondary: String?
    let reference: String?
    let primaryName: String?
    let secondaryName: String?
}

struct NativeOutputAssignment: Codable, Equatable, Sendable {
    var monitor: ProjectionMonitorTarget?
    var profileID: UUID
    // Quick edits reuse this copy while it belongs exclusively to this output.
    var quickEditProfileID: UUID?
}
enum OutputAssignment: Equatable, Sendable {
    case native(NativeOutputAssignment)

    /// Keep the keyed `{"native":…}` wire format even with one case, so older
    /// documents and FlexibleDestination migration stay compatible.
    private enum CodingKeys: String, CodingKey { case native }
}
extension OutputAssignment: Codable {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self = .native(try values.decode(NativeOutputAssignment.self, forKey: .native))
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        guard case .native(let assignment) = self else { return }
        try values.encode(assignment, forKey: .native)
    }
}
struct OutputDestination: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var enabled: Bool
    var assignment: OutputAssignment
    var native: NativeOutputAssignment? { if case .native(let value) = assignment { value } else { nil } }
}
struct OutputConfiguration: Codable, Equatable {
    var version = 1
    var profiles: [NativeOutputProfile]
    var destinations: [OutputDestination]
    var defaultDestinationID: UUID?

    private enum CodingKeys: String, CodingKey { case version, profiles, destinations, defaultDestinationID }
    init(version: Int = 1, profiles: [NativeOutputProfile], destinations: [OutputDestination], defaultDestinationID: UUID? = nil) {
        self.version = version; self.profiles = profiles; self.destinations = destinations
        self.defaultDestinationID = defaultDestinationID
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        profiles = try values.decode([NativeOutputProfile].self, forKey: .profiles)
        // Drop only former remote destinations. Corrupt native rows fail the document.
        let raw = try values.decode([FlexibleDestination].self, forKey: .destinations)
        destinations = raw.compactMap(\.destination)
        // Older documents select their first native output. An explicit null
        // preserves a deliberately cleared default.
        if values.contains(.defaultDestinationID) {
            let saved = try values.decodeIfPresent(UUID.self, forKey: .defaultDestinationID)
            defaultDestinationID = saved.flatMap { id in destinations.contains { $0.id == id } ? id : nil }
        } else {
            defaultDestinationID = destinations.first?.id
        }
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(version, forKey: .version)
        try values.encode(profiles, forKey: .profiles)
        try values.encode(destinations, forKey: .destinations)
        try values.encode(defaultDestinationID, forKey: .defaultDestinationID)
    }
    var isValid: Bool {
        version == 1 && !profiles.isEmpty && profiles.allSatisfy(\.isValid) &&
        (defaultDestinationID == nil || destinations.contains { $0.id == defaultDestinationID }) &&
        Set(profiles.map(\.id)).count == profiles.count && Set(destinations.map(\.id)).count == destinations.count &&
        destinations.allSatisfy { destination in
            guard !destination.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, destination.name.count <= 80 else { return false }
            guard case .native(let value) = destination.assignment else { return false }
            return profiles.contains { $0.id == value.profileID }
        }
    }

    /// Decodes native rows; former `altView` assignments become `nil` without failing the document.
    private struct FlexibleDestination: Decodable {
        let destination: OutputDestination?
        private enum CodingKeys: String, CodingKey { case id, name, enabled, assignment }
        private enum AssignmentKeys: String, CodingKey { case native, altView }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let id = try values.decode(UUID.self, forKey: .id)
            let name = try values.decode(String.self, forKey: .name)
            let enabled = try values.decode(Bool.self, forKey: .enabled)
            let assignment = try values.nestedContainer(keyedBy: AssignmentKeys.self, forKey: .assignment)
            if assignment.contains(.native) {
                let native = try assignment.decode(NativeOutputAssignment.self, forKey: .native)
                destination = OutputDestination(id: id, name: name, enabled: enabled, assignment: .native(native))
                return
            }
            if assignment.contains(.altView) {
                destination = nil
                return
            }
            throw DecodingError.dataCorruptedError(forKey: .assignment, in: values, debugDescription: "Missing native assignment.")
        }
    }
}

/// The only saved output configuration. Old keys are migration inputs, never live bindings.
@MainActor
final class OutputConfigurationStore: ObservableObject {
    @Published private(set) var configuration: OutputConfiguration
    @Published private(set) var recoveryNotice: String?
    /// One-time operator notice after former remote destinations were removed on load.
    @Published private(set) var removedRemoteOutputsNotice: String?
    private let defaults: UserDefaults
    private let displays: ProjectionDisplayManager
    private var unreadableValue: Any?
    var canEdit: Bool { recoveryNotice == nil }
    var profiles: [NativeOutputProfile] { configuration.profiles }
    var destinations: [OutputDestination] { configuration.destinations }
    var defaultDestination: OutputDestination? { configuration.defaultDestinationID.flatMap(destination) }

    init(defaults: UserDefaults, displays: ProjectionDisplayManager) {
        self.defaults = defaults; self.displays = displays
        if defaults.object(forKey: AppDefaultsKey.outputConfiguration) != nil {
            let data = defaults.data(forKey: AppDefaultsKey.outputConfiguration) ?? Data()
            if let saved = try? JSONDecoder().decode(OutputConfiguration.self, from: data), saved.isValid {
                configuration = saved
                if Self.containsFormerRemoteDestinations(in: data) {
                    // Persist the native-only document and explain the removal once.
                    save()
                    removedRemoteOutputsNotice = saved.destinations.isEmpty
                        ? "Former AltView outputs were removed. Add a native monitor output to continue."
                        : "Former AltView outputs were removed. Native outputs and profiles were kept."
                }
            } else {
                unreadableValue = defaults.object(forKey: AppDefaultsKey.outputConfiguration)
                recoveryNotice = "Saved outputs are unreadable or from a newer version. They are preserved. Restore defaults to edit outputs; a recovery copy will be retained."
                configuration = Self.initial(audience: .audience, monitor: nil)
                configuration.destinations[0].enabled = false
            }
        } else {
            var audience = NativeOutputProfile.audience
            // The former projector forced dark appearance even with a light operator workspace.
            if let legacyAppearance = NSAppearance(named: .darkAqua) {
                legacyAppearance.performAsCurrentDrawingAppearance {
                    audience.referenceColor = OutputColor(NSColor.controlAccentColor.withAlphaComponent(0.95))
                    audience.translationNamesColor = OutputColor(NSColor.systemTeal.withAlphaComponent(0.92))
                }
            }
            func number(_ key: String, fallback: Double, range: ClosedRange<Double>) -> Double {
                let value = (defaults.object(forKey: key) as? NSNumber)?.doubleValue ?? fallback
                return value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
            }
            audience.verse.size = number(AppDefaultsKey.fontSizeVerse, fallback: audience.verse.size, range: 1...200)
            audience.reference.size = number(AppDefaultsKey.fontSizeVerseRef, fallback: audience.reference.size, range: 1...200)
            audience.translationNames.size = audience.reference.size
            audience.padding = number(AppDefaultsKey.projectorPadding, fallback: audience.padding, range: 0...200)
            audience.alignment = defaults.string(forKey: AppDefaultsKey.projectorTextAlignment).flatMap(ProjectorTextAlignmentMode.init) ?? .center
            audience.readingDirection = defaults.string(forKey: AppDefaultsKey.projectorReadingDirection).flatMap(ProjectorReadingDirectionMode.init) ?? .auto
            audience.translationLayout = defaults.bool(forKey: AppDefaultsKey.projectorDualLayoutVertical) ? .vertical : .horizontal
            audience.transparent = defaults.bool(forKey: AppDefaultsKey.transparentBackground)
            audience.showTranslationNames = defaults.object(forKey: AppDefaultsKey.projectorShowTranslationInfo) == nil || defaults.bool(forKey: AppDefaultsKey.projectorShowTranslationInfo)
            configuration = Self.initial(audience: audience, monitor: displays.legacyAssignment)
            save()
        }
    }
    private static func initial(audience: NativeOutputProfile, monitor: ProjectionMonitorTarget?) -> OutputConfiguration {
        let destinations = [OutputDestination(name: "Audience", enabled: true, assignment: .native(.init(monitor: monitor, profileID: audience.id)))]
        return OutputConfiguration(profiles: [audience, .confidence, .lowerThird], destinations: destinations,
                                   defaultDestinationID: destinations[0].id)
    }
    func profile(_ id: UUID) -> NativeOutputProfile? { profiles.first { $0.id == id } }
    func destination(_ id: UUID) -> OutputDestination? { destinations.first { $0.id == id } }
    /// Only connected, usable native assignments reserve a physical monitor.
    func conflict(for destination: OutputDestination, in candidates: [OutputDestination]? = nil) -> String? {
        guard destination.enabled else { return nil }
        let others = (candidates ?? destinations).filter { $0.id != destination.id && $0.enabled }
        if let target = destination.native?.monitor, displays.resolve(target) != nil,
           let other = others.first(where: { $0.native?.monitor?.identity == target.identity }) {
            return "\(other.name) already uses this monitor. Disable it or choose another monitor."
        }
        return nil
    }
    @discardableResult func update(_ destination: OutputDestination) -> String? {
        guard canEdit else { return recoveryNotice }
        if let current = self.destination(destination.id), displays.isOutputLocked(destination.id),
           current.native?.monitor?.identity != destination.native?.monitor?.identity {
            return "Close this output before changing its monitor."
        }
        if let previous = self.destination(destination.id) {
            let changesReservation = (!previous.enabled && destination.enabled) ||
                previous.native?.monitor?.identity != destination.native?.monitor?.identity
            if changesReservation, let conflict = conflict(for: destination) { return conflict }
        }
        var next = configuration
        guard let index = next.destinations.firstIndex(where: { $0.id == destination.id }) else { return "Output no longer exists." }
        next.destinations[index] = destination
        guard next.isValid else { return "Use a name up to 80 characters and a valid assignment." }
        configuration = next; save(); return nil
    }
    @discardableResult func addNative() -> UUID {
        let output = OutputDestination(name: "Native Output", enabled: false, assignment: .native(.init(monitor: nil, profileID: profiles.first(where: { $0.id == NativeOutputProfile.audienceID })?.id ?? profiles[0].id)))
        if canEdit {
            configuration.destinations.append(output); save()
            dismissRemovedRemoteOutputsNotice()
        }
        return output.id
    }
    func dismissRemovedRemoteOutputsNotice() { removedRemoteOutputsNotice = nil }
    func remove(_ id: UUID) {
        guard canEdit else { return }
        var next = configuration
        next.destinations.removeAll { $0.id == id }
        if next.defaultDestinationID == id { next.defaultDestinationID = nil }
        configuration = next; save()
    }
    func setDefaultDestination(_ id: UUID?) {
        guard canEdit, configuration.defaultDestinationID != id else { return }
        if let id, destination(id) == nil { return }
        configuration.defaultDestinationID = id; save()
    }
    /// Commit appearance and its assignment together; reusable/shared profiles
    /// never change as a side effect of a toolbar action.
    @discardableResult func editDefaultProfile(destinationID: UUID, _ edit: (inout NativeOutputProfile) -> Void) -> String? {
        guard canEdit else { return recoveryNotice }
        guard let output = defaultDestination, output.id == destinationID, output.enabled,
              var assignment = output.native, let original = profile(assignment.profileID) else { return "Default output is unavailable." }
        var edited = original
        edit(&edited)
        guard edited != original else { return nil }
        guard edited.isValid, edited.id == original.id else { return "Use valid appearance settings." }
        var next = configuration
        guard let index = next.destinations.firstIndex(where: { $0.id == output.id }) else { return "Output no longer exists." }
        let shared = destinations.contains { $0.id != output.id && $0.native?.profileID == original.id }
        if assignment.quickEditProfileID != original.id || shared {
            edited.id = UUID(); edited.name = String(output.name.prefix(70)) + " Custom"
            next.profiles.append(edited)
            assignment.profileID = edited.id; assignment.quickEditProfileID = edited.id
        } else if let index = next.profiles.firstIndex(where: { $0.id == original.id }) {
            next.profiles[index] = edited
        }
        next.destinations[index].assignment = .native(assignment)
        configuration = next; save(); return nil
    }
    @discardableResult func updateProfile(_ profile: NativeOutputProfile) -> String? {
        guard canEdit else { return recoveryNotice }
        guard !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, profile.name.count <= 80 else {
            return "Use a profile name with 1 to 80 characters."
        }
        guard profile.isValid else { return "Use valid typography, colours and padding for this profile." }
        guard let index = configuration.profiles.firstIndex(where: { $0.id == profile.id }) else { return "Profile no longer exists." }
        configuration.profiles[index] = profile; save(); return nil
    }
    @discardableResult func duplicateProfile(_ id: UUID) -> UUID? {
        guard canEdit, var profile = profile(id) else { return nil }
        profile.id = UUID(); profile.name = String(profile.name.prefix(70)) + " Copy"
        configuration.profiles.append(profile); save(); return profile.id
    }
    func restoreDefaults() {
        guard let unreadableValue else { return }
        defaults.set(unreadableValue, forKey: AppDefaultsKey.outputRecoveryPrefix + UUID().uuidString)
        self.unreadableValue = nil; recoveryNotice = nil; removedRemoteOutputsNotice = nil
        configuration = Self.initial(audience: .audience, monitor: nil); save()
    }
    private func save() {
        guard canEdit, let data = try? JSONEncoder().encode(configuration) else { return }
        defaults.set(data, forKey: AppDefaultsKey.outputConfiguration)
    }
    /// True when the on-disk document still contains a former remote assignment.
    private static func containsFormerRemoteDestinations(in data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let destinations = object["destinations"] as? [[String: Any]] else { return false }
        return destinations.contains { destination in
            (destination["assignment"] as? [String: Any])?["altView"] != nil
        }
    }
}

/// Former monitor preference, read once during versioned output migration.
@MainActor
enum LegacyOutputSettings {
    static func monitor(defaults: UserDefaults?, displays: [ProjectionMonitor]) -> ProjectionMonitorTarget? {
        guard let defaults else { return nil }
        if defaults.object(forKey: AppDefaultsKey.projectionMonitorAssignment) != nil {
            do { return try JSONDecoder().decode(ProjectionMonitorTarget?.self, from: defaults.data(forKey: AppDefaultsKey.projectionMonitorAssignment) ?? Data()) }
            catch { return ProjectionMonitorTarget(identity: "unreadable", name: "Saved monitor (choose again)") }
        }
        guard let old = defaults.object(forKey: AppDefaultsKey.projectorScreenDisplayID) else { return nil }
        guard let number = old as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), let id = UInt32(exactly: number.doubleValue) else {
            return ProjectionMonitorTarget(identity: "legacy:invalid", name: "Saved monitor (choose again)")
        }
        guard id != 0 else { return nil }
        let matches = displays.filter { $0.id == id }
        if matches.count == 1, let match = matches.first, let identity = match.identity, UUID(uuidString: identity) != nil,
           displays.filter({ $0.identity == identity }).count == 1 { return match.target }
        return ProjectionMonitorTarget(identity: "legacy:\(id)", name: "Saved monitor (choose again)")
    }
}
