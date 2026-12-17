import SwiftUI

enum HUDLayout {
    static let size = CGSize(width: 344, height: 236)

    static func origin(in area: CGRect, left: Bool) -> CGPoint {
        let inset = min(24, max(0, (area.width - size.width) / 2))
        return CGPoint(x: left ? area.minX + inset : area.maxX - inset - size.width,
                       y: (area.midY - size.height / 2).rounded())
    }
}

struct HUDView: View {
    let items: [FocusItem]
    var demo = false
    var left = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme

    // Sampled from Companion.png: coat #D6D6D6 and chair #7C685E.
    private let coat = Color(white: 214 / 255)
    private let chair = Color(red: 124 / 255, green: 104 / 255, blue: 94 / 255)
    private let ink = Color(red: 0.13, green: 0.12, blue: 0.115)
    private var dark: Bool { scheme == .dark }
    private var paper: Color { dark ? ink : .white }
    private var accent: Color { dark ? Color(red: 0.93, green: 0.83, blue: 0.76) : chair }

    var body: some View {
        VStack(alignment: left ? .leading : .trailing, spacing: 10) {
            ForEach(items) { item in
                let index = items.firstIndex(of: item) ?? 0
                let active = index == 0
                let waiting = demo && item == HUDRehearsal.agent
                HStack(spacing: 13) {
                    Image(systemName: active ? "pawprint.fill" : waiting ? "waveform" : "arrow.uturn.backward")
                        .symbolEffect(.pulse, options: .repeating.speed(0.45), isActive: waiting && !reduced)
                        .font(.system(size: active ? 19 : 15, weight: .medium))
                        .foregroundStyle(accent)
                        .frame(width: 26)
                    VStack(alignment: .leading, spacing: 4) {
                        if !item.subject.isEmpty || demo {
                            Text(demo && active ? "\(item.source) · 演示" : item.source)
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(accent)
                        }
                        Text(item.subject.isEmpty ? item.source : item.subject)
                            .font(.system(size: active ? 20 : 16, weight: active ? .semibold : .medium, design: .rounded))
                            .foregroundStyle(dark ? .white : ink).truncationMode(.middle)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .shadow(color: paper, radius: 1)
                .shadow(color: paper.opacity(0.85), radius: 3)
                .padding(.horizontal, 18)
                .frame(width: HUDLayout.size.width - CGFloat(index) * 20,
                       height: item.subject.isEmpty ? (active ? 56 : 44) : (active ? 76 : 64))
                .background {
                    let shape = RoundedRectangle(cornerRadius: 21, style: .continuous)
                    if opaque {
                        shape.fill(paper)
                    } else {
                        shape.fill(LinearGradient(colors: [
                            paper.opacity(active ? 0.46 : 0.36),
                            paper.opacity(active ? 0.32 : 0.23),
                            (dark ? ink : coat).opacity(0.09)
                        ], startPoint: .leading, endPoint: .trailing))
                        .overlay(shape.strokeBorder(coat.opacity(0.28), lineWidth: 0.75))
                    }
                }
                .transition(reduced ? .opacity : .opacity.combined(with: .offset(y: 9)))
            }
        }
        .frame(width: HUDLayout.size.width, height: HUDLayout.size.height,
               alignment: left ? .leading : .trailing)
        .animation(reduced ? nil : .easeInOut(duration: 0.4), value: items)
        .allowsHitTesting(false)
    }
}
