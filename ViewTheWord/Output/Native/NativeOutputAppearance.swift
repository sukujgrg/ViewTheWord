import AppKit
import SwiftUI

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
    var color: Color { Color(nsColor: nsColor) }
    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }
    init(alpha: Double) { self.init(red: 0, green: 0, blue: 0, alpha: alpha) }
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
}

struct OutputScriptureComponents: Equatable {
    let primary: String?
    let secondary: String?
    let reference: String?
    let primaryName: String?
    let secondaryName: String?
}
