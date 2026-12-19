import AppKit
import CoreText
import SwiftUI

enum HUDTypography {
    private static let name = "SmileySans-Oblique"

    static let available: Bool = {
        guard let url = Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts") else {
            return false
        }
        // An existing registration may already supply the same PostScript name.
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        return NSFont(name: name, size: 24)?.fontName == name
    }()

    static func display(_ size: CGFloat) -> Font {
        available ? .custom(name, fixedSize: size) : .system(size: size, weight: .bold)
    }
}
