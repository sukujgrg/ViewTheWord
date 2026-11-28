import SwiftUI

/// Value-driven scripture canvas shared by the helper's offscreen renderer.
/// Mirrors `ProjectorView` without an environment object publisher.
struct NetworkScriptureView: View {
    let content: NetworkScriptureContent
    let profile: NativeOutputProfile
    let standbyClock: Bool
    var standbyClockText: String? = nil
    private var components: OutputScriptureComponents {
        let secondary = content.secondary.flatMap { text in
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text == "\u{200c}" ? nil : text
        }
        return OutputScriptureComponents(
            primary: profile.showPrimary ? content.primary : nil,
            secondary: profile.showSecondary ? secondary : nil,
            reference: profile.showReference ? content.reference : nil,
            primaryName: profile.showTranslationNames && profile.showPrimary ? content.primaryName : nil,
            secondaryName: profile.showTranslationNames && profile.showSecondary && secondary != nil ? content.secondaryName : nil)
    }
    private var resolvedLayoutDirection: LayoutDirection {
        switch profile.readingDirection {
        case .auto: return inferredLayoutDirection(from: [components.primary, components.secondary].compactMap { $0 }.joined(separator: " "))
        case .leftToRight: return .leftToRight
        case .rightToLeft: return .rightToLeft
        }
    }
    private var resolvedTextAlignment: TextAlignment {
        switch profile.alignment {
        case .left: return resolvedLayoutDirection == .leftToRight ? .leading : .trailing
        case .center: return .center
        case .right: return resolvedLayoutDirection == .leftToRight ? .trailing : .leading
        }
    }
    private var resolvedFrameAlignment: Alignment {
        switch profile.alignment { case .left: .leading; case .center: .center; case .right: .trailing }
    }
    private var names: String {
        var names = [components.primaryName, components.secondaryName].compactMap { $0 }.filter { !$0.isEmpty }
        if profile.translationLayout == .horizontal, resolvedLayoutDirection == .rightToLeft { names.reverse() }
        return names.joined(separator: " • ")
    }
    var body: some View {
        GeometryReader { geometry in
            let contentHeight = geometry.size.height * (profile.placement == .lowerThird ? 0.3 : 1)
            let padding = min(max(0, profile.padding), min(geometry.size.width, contentHeight) * 0.22)
            ZStack {
                if standbyClock {
                    OutputStandbyClock(size: geometry.size, clockText: standbyClockText).environment(\.layoutDirection, .leftToRight)
                } else if !content.isEmpty {
                    VStack(spacing: 16) {
                        if components.reference != nil || !names.isEmpty { referenceLine.frame(height: min(max(profile.reference.size, profile.translationNames.size) * 1.3, contentHeight * 0.16)) }
                        verseContent
                    }
                    .padding(padding)
                    .frame(height: contentHeight)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: profile.placement == .lowerThird ? .bottom : .center)
                }
            }.frame(width: geometry.size.width, height: geometry.size.height)
        }
        .environment(\.layoutDirection, resolvedLayoutDirection)
        .multilineTextAlignment(resolvedTextAlignment)
    }
    private var referenceTitle: some View {
        Text(components.reference ?? "")
            .font(Font(profile.reference.font()))
            .foregroundStyle(Color(nsColor: profile.referenceColor.nsColor))
            .lineLimit(1).minimumScaleFactor(0.5).truncationMode(.tail).layoutPriority(1)
    }
    private var translationNames: some View {
        Text(names).font(Font(profile.translationNames.font()))
            .foregroundStyle(Color(nsColor: profile.translationNamesColor.nsColor))
            .lineLimit(1).minimumScaleFactor(0.5).truncationMode(.tail)
    }
    @ViewBuilder private var referenceLine: some View {
        if names.isEmpty { referenceTitle.frame(maxWidth: .infinity, alignment: resolvedFrameAlignment) }
        else if components.reference == nil { translationNames.frame(maxWidth: .infinity, alignment: resolvedFrameAlignment) }
        else if resolvedLayoutDirection == .leftToRight {
            HStack(spacing: 14) {
                referenceTitle.frame(maxWidth: .infinity, alignment: .leading)
                translationNames.frame(maxWidth: .infinity, alignment: .trailing)
            }
        } else {
            HStack(spacing: 14) {
                translationNames.frame(maxWidth: .infinity, alignment: .leading)
                referenceTitle.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
    @ViewBuilder private var verseContent: some View {
        if let primary = components.primary, let secondary = components.secondary {
            if profile.translationLayout == .vertical {
                VStack(spacing: 18) {
                    verseText(primary, color: profile.primaryColor)
                    divider.padding(.horizontal, 12)
                    verseText(secondary, color: profile.secondaryColor)
                }
            } else {
                HStack(alignment: .top, spacing: 20) {
                    verseText(primary, color: profile.primaryColor)
                    divider.frame(width: 2).padding(.vertical, 8)
                    verseText(secondary, color: profile.secondaryColor)
                }
            }
        } else if let primary = components.primary {
            verseText(primary, color: profile.primaryColor)
        } else if let secondary = components.secondary {
            verseText(secondary, color: profile.secondaryColor)
        } else {
            Spacer(minLength: 0)
        }
    }
    private var divider: some View {
        Divider().overlay(Color(nsColor: profile.primaryColor.nsColor).opacity(0.26))
    }
    private func verseText(_ text: String, color: OutputColor) -> some View {
        GeometryReader { geometry in
            let size = ProjectorTextLayout.fontSize(for: text, in: geometry.size, typography: profile.verse)
            ViewThatFits(in: .vertical) {
                ForEach([1.0, 0.95, 0.9, 0.8, 0.65, 0.5, 0.25], id: \.self) { scale in
                    Text(text).font(Font(profile.verse.font(size: max(1, size * scale))))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(Color(nsColor: color.nsColor))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: resolvedFrameAlignment)
            .environment(\.layoutDirection, profile.readingDirection == .auto ? inferredLayoutDirection(from: text) : resolvedLayoutDirection)
        }
    }
    private func inferredLayoutDirection(from text: String) -> LayoutDirection {
        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.punctuationCharacters.contains(scalar)
                || CharacterSet.decimalDigits.contains(scalar) || CharacterSet.symbols.contains(scalar) { continue }
            let value = scalar.value
            let rtl = (0x0590...0x08FF).contains(value) || (0xFB1D...0xFDFF).contains(value)
                || (0xFE70...0xFEFF).contains(value) || (0x10800...0x10FFF).contains(value)
            return rtl ? .rightToLeft : .leftToRight
        }
        return .leftToRight
    }
}
