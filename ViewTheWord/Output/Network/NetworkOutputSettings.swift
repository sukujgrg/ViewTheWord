import Foundation

/// The network protocol belongs to a saved destination, independently of its
/// workspace, appearance and live sender generation.
nonisolated enum NetworkOutputTechnology: String, Codable, CaseIterable, Sendable {
    case ndi, omt
    var title: String { self == .ndi ? "NDI" : "OMT" }
}

/// Common source identity, format and transparency. The saved destination's
/// enum case selects its protocol without changing this persisted payload.
nonisolated struct NetworkOutputSettings: Codable, Equatable, Sendable {
    enum KeyMode: String, Codable, CaseIterable, Sendable { case alpha, chroma }
    var sourceID = UUID()
    var sourceName: String
    var width = 1920
    var height = 1080
    var frameRateNumerator = 30
    var frameRateDenominator = 1
    var keyMode: KeyMode = .alpha
    var chromaColor: OutputColor = .chromaGreen

    private enum CodingKeys: String, CodingKey {
        case sourceID, sourceName, width, height, frameRateNumerator, frameRateDenominator, keyMode, chromaColor
    }

    init(sourceName: String = "ViewTheWord") { self.sourceName = sourceName }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sourceID = try values.decodeIfPresent(UUID.self, forKey: .sourceID) ?? UUID()
        sourceName = try values.decode(String.self, forKey: .sourceName)
        width = try values.decodeIfPresent(Int.self, forKey: .width) ?? 1920
        height = try values.decodeIfPresent(Int.self, forKey: .height) ?? 1080
        frameRateNumerator = try values.decodeIfPresent(Int.self, forKey: .frameRateNumerator) ?? 30
        frameRateDenominator = try values.decodeIfPresent(Int.self, forKey: .frameRateDenominator) ?? 1
        keyMode = try values.decodeIfPresent(KeyMode.self, forKey: .keyMode) ?? .alpha
        chromaColor = try values.decodeIfPresent(OutputColor.self, forKey: .chromaColor) ?? .chromaGreen
    }
    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name == name.trimmingCharacters(in: .whitespacesAndNewlines) && name.utf8.count <= 120
            && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || "\\/:*?\"<>|".unicodeScalars.contains($0) }
    }
    var normalizedName: String { sourceName.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX")) }
    var isValid: Bool {
        Self.validName(sourceName) && width == 1920 && height == 1080
            && frameRateNumerator == 30 && frameRateDenominator == 1 && chromaColor.isValid
    }
    /// A key/appearance edit is live; identity, name or format needs a new sender.
    func requiresRestart(comparedTo other: Self) -> Bool {
        sourceID != other.sourceID || sourceName != other.sourceName
            || width != other.width || height != other.height
            || frameRateNumerator != other.frameRateNumerator || frameRateDenominator != other.frameRateDenominator
    }
}
