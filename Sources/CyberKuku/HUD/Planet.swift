import SwiftUI

/// Soft pigment washes, haze and the broken light thread are baked by render_planets.cpp.
/// Keep the layout and orbit centre tied to the globe, independent of its rings.
struct Planet: View {
    let id: Int
    let diameter: CGFloat
    let active: Bool

    private static let textures = (0..<4).map { index in
        [String(index), "\(index)r"].map { name in
            Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Planets")
                .flatMap { NSImage(contentsOf: $0) }?
                .cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
    }

    var body: some View {
        let pair = Self.textures[id % Self.textures.count]
        ZStack {
            ForEach(0..<2, id: \.self) { layer in
                if let image = pair[layer] {
                    let extent = diameter * (layer == 0 ? 1.25 : 1.875)
                    Image(decorative: image, scale: 1)
                        .resizable().interpolation(.high)
                        .frame(width: extent, height: extent)
                        .opacity(active == (layer == 1) ? 1 : 0)
                }
            }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }
}
