import SwiftUI

/// Matches eucaly's native Confidence clock, independent of scripture styling.
struct OutputStandbyClock: View {
    let size: CGSize
    /// Explicit formatted time for offscreen/network renders; `nil` tracks live local time.
    var clockText: String? = nil

    nonisolated static func formattedTime(for date: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        String(format: "%02d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
    }

    var body: some View {
        if let clockText {
            clockView(clockText)
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                clockView(Self.formattedTime(for: context.date))
            }
        }
    }

    private func clockView(_ clock: String) -> some View {
        Text(clock)
            .font(.system(size: max(1, min(size.width * 0.23, size.height * 0.45)), weight: .heavy, design: .rounded))
            .monospacedDigit().foregroundStyle(Color(red: 1, green: 0.82, blue: 0.24))
            .lineLimit(1).minimumScaleFactor(0.1)
            .padding(min(32, max(0, size.height * 0.04)))
            .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 16))
            .accessibilityLabel("Clock").accessibilityValue(clock)
            .frame(width: size.width, height: size.height, alignment: .center)
    }
}
