import AppKit
import Combine

struct NativeOutputAssignment: Codable, Equatable, Sendable {
    var monitor: ProjectionMonitorTarget?
    var profileID: UUID
    // Quick edits reuse this copy while it belongs exclusively to this output.
    var quickEditProfileID: UUID?
}
enum OutputAssignment: Equatable, Sendable {
    case native(NativeOutputAssignment)
    case ndi(NetworkOutputAssignment)
    case omt(NetworkOutputAssignment)

    private enum CodingKeys: String, CodingKey { case native, ndi, omt }
}
extension OutputAssignment: Codable {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if values.contains(.native) {
            self = .native(try values.decode(NativeOutputAssignment.self, forKey: .native))
        } else if values.contains(.ndi) {
            self = .ndi(try values.decode(NetworkOutputAssignment.self, forKey: .ndi))
        } else if values.contains(.omt) {
            self = .omt(try values.decode(NetworkOutputAssignment.self, forKey: .omt))
        } else {
            throw DecodingError.dataCorruptedError(forKey: .native, in: values, debugDescription: "Missing output assignment.")
        }
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .native(let assignment): try values.encode(assignment, forKey: .native)
        case .ndi(let assignment): try values.encode(assignment, forKey: .ndi)
        case .omt(let assignment): try values.encode(assignment, forKey: .omt)
        }
    }
}
struct OutputDestination: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var enabled: Bool
    var assignment: OutputAssignment
    var native: NativeOutputAssignment? { if case .native(let value) = assignment { value } else { nil } }
    var network: NetworkOutputAssignment? {
        switch assignment {
        case .ndi(let value), .omt(let value): value
        case .native: nil
        }
    }
    var networkTechnology: NetworkOutputTechnology? {
        switch assignment {
        case .ndi: .ndi
        case .omt: .omt
        case .native: nil
        }
    }
    var isNetworkDestination: Bool { networkTechnology != nil }
    var profileID: UUID? {
        switch assignment {
        case .native(let value): value.profileID
        case .ndi(let value), .omt(let value): value.profileID
        }
    }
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
        let network = destinations.compactMap(\.network)
        guard version == 1, !profiles.isEmpty, profiles.allSatisfy(\.isValid),
              network.allSatisfy({ $0.settings.isValid }),
              Set(network.map(\.settings.sourceID)).count == network.count,
              (defaultDestinationID == nil || destinations.contains { $0.id == defaultDestinationID }),
              Set(profiles.map(\.id)).count == profiles.count,
              Set(destinations.map(\.id)).count == destinations.count,
              destinations.count <= 16 else { return false }
        return destinations.allSatisfy { destination in
            guard !destination.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  destination.name.count <= 80,
                  let profileID = destination.profileID else { return false }
            return profiles.contains { $0.id == profileID }
        }
    }

    /// Decodes native/NDI/OMT rows; former `altView` assignments become `nil` without failing the document.
    private struct FlexibleDestination: Decodable {
        let destination: OutputDestination?
        private enum CodingKeys: String, CodingKey { case id, name, enabled, assignment }
        private enum AssignmentKeys: String, CodingKey { case native, ndi, omt, altView }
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
            if assignment.contains(.ndi) {
                let network = try assignment.decode(NetworkOutputAssignment.self, forKey: .ndi)
                destination = OutputDestination(id: id, name: name, enabled: enabled, assignment: .ndi(network))
                return
            }
            if assignment.contains(.omt) {
                let network = try assignment.decode(NetworkOutputAssignment.self, forKey: .omt)
                destination = OutputDestination(id: id, name: name, enabled: enabled, assignment: .omt(network))
                return
            }
            if assignment.contains(.altView) {
                destination = nil
                return
            }
            throw DecodingError.dataCorruptedError(forKey: .assignment, in: values, debugDescription: "Missing output assignment.")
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
                        ? "Former AltView outputs were removed. Add an output to continue."
                        : "Former AltView outputs were removed. Remaining outputs and profiles were kept."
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
        let output = OutputDestination(name: unusedName(prefix: "Native Output"), enabled: false,
                                       assignment: .native(.init(monitor: nil, profileID: defaultProfileID)))
        return append(output)
    }
    @discardableResult func addNetwork(_ technology: NetworkOutputTechnology) -> UUID {
        let settings = NetworkOutputSettings(sourceName: unusedSourceName(for: technology))
        let assignment = NetworkOutputAssignment(settings: settings, profileID: defaultProfileID)
        let output = OutputDestination(name: unusedName(prefix: "\(technology.title) Output"), enabled: false,
                                       assignment: technology == .ndi ? .ndi(assignment) : .omt(assignment))
        return append(output)
    }
    private var defaultProfileID: UUID {
        profiles.first(where: { $0.id == NativeOutputProfile.audienceID })?.id ?? profiles[0].id
    }
    private func append(_ output: OutputDestination) -> UUID {
        if canEdit, configuration.destinations.count < 16 {
            configuration.destinations.append(output); save()
            dismissRemovedRemoteOutputsNotice()
        }
        return output.id
    }
    private func unusedName(prefix: String) -> String {
        let used = Set(destinations.map(\.name))
        guard used.contains(prefix) else { return prefix }
        var index = 2
        while used.contains("\(prefix) \(index)") { index += 1 }
        return "\(prefix) \(index)"
    }
    private func unusedSourceName(for technology: NetworkOutputTechnology) -> String {
        // NDI and OMT discover separately; the same display name may exist on both.
        let used = Set(destinations.filter { $0.networkTechnology == technology }
            .compactMap(\.network).map(\.settings.normalizedName))
        let base = "ViewTheWord"
        guard used.contains(base.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))) else { return base }
        var index = 2
        while used.contains("\(base) \(index)".folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))) { index += 1 }
        return "\(base) \(index)"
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
              let profileID = output.profileID, let original = profile(profileID) else { return "Default output is unavailable." }
        var edited = original
        edit(&edited)
        guard edited != original else { return nil }
        guard edited.isValid, edited.id == original.id else { return "Use valid appearance settings." }
        var next = configuration
        guard let index = next.destinations.firstIndex(where: { $0.id == output.id }) else { return "Output no longer exists." }
        let shared = destinations.contains { $0.id != output.id && $0.profileID == original.id }
        func applyQuickEdit<Assignment>(_ assignment: inout Assignment, profileID: WritableKeyPath<Assignment, UUID>,
                                        quickEditProfileID: WritableKeyPath<Assignment, UUID?>) {
            if assignment[keyPath: quickEditProfileID] != original.id || shared {
                edited.id = UUID(); edited.name = String(output.name.prefix(70)) + " Custom"
                next.profiles.append(edited)
                assignment[keyPath: profileID] = edited.id
                assignment[keyPath: quickEditProfileID] = edited.id
            } else if let profileIndex = next.profiles.firstIndex(where: { $0.id == original.id }) {
                next.profiles[profileIndex] = edited
            }
        }
        switch output.assignment {
        case .native(var assignment):
            applyQuickEdit(&assignment, profileID: \.profileID, quickEditProfileID: \.quickEditProfileID)
            next.destinations[index].assignment = .native(assignment)
        case .ndi(var assignment):
            applyQuickEdit(&assignment, profileID: \.profileID, quickEditProfileID: \.quickEditProfileID)
            next.destinations[index].assignment = .ndi(assignment)
        case .omt(var assignment):
            applyQuickEdit(&assignment, profileID: \.profileID, quickEditProfileID: \.quickEditProfileID)
            next.destinations[index].assignment = .omt(assignment)
        }
        configuration = next; save(); return nil
    }
    @discardableResult func editNetworkDestination(_ id: UUID, _ edit: (inout NetworkOutputAssignment) -> Void) -> String? {
        guard canEdit else { return recoveryNotice }
        guard let output = destination(id), var assignment = output.network else { return "Output no longer exists." }
        let previous = assignment
        edit(&assignment)
        guard assignment != previous else { return nil }
        guard assignment.settings.isValid else { return "Use a valid source name up to 120 characters." }
        if destinations.contains(where: {
            $0.id != id && $0.networkTechnology == output.networkTechnology
                && $0.network?.settings.sourceID != assignment.settings.sourceID
                && $0.network?.settings.normalizedName == assignment.settings.normalizedName
        }) {
            return "Another \(output.networkTechnology?.title ?? "network") output already uses this source name."
        }
        var next = configuration
        guard let index = next.destinations.firstIndex(where: { $0.id == id }) else { return "Output no longer exists." }
        next.destinations[index].assignment = output.networkTechnology == .omt ? .omt(assignment) : .ndi(assignment)
        guard next.isValid else { return "Use a name up to 80 characters and a valid assignment." }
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
