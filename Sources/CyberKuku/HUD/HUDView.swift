import SwiftUI

struct HUDView: View {
    let items: [FocusItem]
    var demo = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    private let ice = Color(red: 0.48, green: 0.98, blue: 1)

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(items) { item in
                let index = items.firstIndex(of: item) ?? 0
                let active = index == 0
                let tint = item == HUDRehearsal.ready && demo ? Color.yellow : ice
                HStack(spacing: 10) {
                    let waiting = demo && item == HUDRehearsal.agent
                    Image(systemName: active ? "scope" : waiting ? "waveform" : "arrow.uturn.backward")
                        .symbolEffect(.pulse, options: .repeating.speed(0.45), isActive: waiting && !reduced)
                        .font(.system(size: active ? 17 : 12, weight: .medium))
                        .foregroundStyle(tint)
                        .frame(width: 20)
                        .shadow(color: tint.opacity(0.5), radius: 5)
                    VStack(alignment: .leading, spacing: 3) {
                        if !item.subject.isEmpty || demo {
                            Text((demo && active ? "DEMO  /  " : "") + item.source)
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .tracking(1.25).foregroundStyle(tint)
                        }
                        Text(item.subject.isEmpty ? item.source : item.subject)
                            .font(.system(size: active ? 17 : 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white).truncationMode(.middle)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .frame(width: active ? 268 : 242,
                       height: item.subject.isEmpty ? (active ? 46 : 36) : (active ? 60 : 48))
                .background {
                    let glass = RoundedRectangle(cornerRadius: 13, style: .continuous)
                    glass.fill(.ultraThinMaterial)
                        .environment(\.colorScheme, .dark)
                        .overlay(glass.fill(LinearGradient(colors: [
                            Color(red: 0.035, green: 0.15, blue: 0.19).opacity(0.86),
                            Color.black.opacity(0.42)], startPoint: .leading, endPoint: .trailing)))
                        .overlay(alignment: .leading) {
                            Capsule().fill(tint).frame(width: 2, height: active ? 30 : 15)
                                .shadow(color: tint, radius: 4)
                        }
                        .overlay(alignment: .topLeading) {
                            LinearGradient(colors: [tint.opacity(0.75), .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(height: 1).padding(.horizontal, 14)
                        }
                }
                .opacity([1.0, 0.84, 0.68][min(index, 2)])
                .padding(.leading, CGFloat(index) * 9)
                .transition(reduced ? .opacity : .opacity.combined(with: .offset(y: 9)))
            }
        }
        .frame(width: 280, height: 180, alignment: .topLeading)
        .animation(reduced ? nil : .easeInOut(duration: 0.4), value: items)
        .allowsHitTesting(false)
    }
}
