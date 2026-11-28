import Foundation

/// Immutable scripture payload sent across the helper IPC boundary.
nonisolated struct NetworkScriptureContent: Codable, Equatable, Sendable {
    var primary: String?
    var secondary: String?
    var reference: String?
    var primaryName: String?
    var secondaryName: String?

    static let empty = Self()
    var isEmpty: Bool {
        [primary, secondary, reference, primaryName, secondaryName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .allSatisfy(\.isEmpty)
    }
    var utf8Count: Int {
        [primary, secondary, reference, primaryName, secondaryName].compactMap { $0?.utf8.count }.reduce(0, +)
    }
    init(primary: String? = nil, secondary: String? = nil, reference: String? = nil,
         primaryName: String? = nil, secondaryName: String? = nil) {
        self.primary = primary; self.secondary = secondary; self.reference = reference
        self.primaryName = primaryName; self.secondaryName = secondaryName
    }
    init(components: OutputScriptureComponents) {
        self.init(primary: components.primary, secondary: components.secondary, reference: components.reference,
                  primaryName: components.primaryName, secondaryName: components.secondaryName)
    }
}

/// App-owned publication snapshot for every enabled network destination.
nonisolated struct NetworkProjectionSnapshot: Equatable, Sendable {
    var content: NetworkScriptureContent
    var blanked: Bool
    var revision: UInt64
    static let empty = Self(content: .empty, blanked: true, revision: 0)
}

/// Assignment carried by a saved NDI or OMT destination.
struct NetworkOutputAssignment: Codable, Equatable, Sendable {
    var settings: NetworkOutputSettings
    var profileID: UUID
    // Quick edits reuse this copy while it belongs exclusively to this output.
    var quickEditProfileID: UUID?
}
