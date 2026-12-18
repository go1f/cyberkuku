import AppKit
import CoreText

enum CompanionLettering {
    static let comicFontRegistered: Bool = {
        guard let url = Bundle.main.url(forResource: "ZCOOLKuaiLe-Regular", withExtension: "ttf", subdirectory: "Fonts")
        else { return false }
        return CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            || NSFont(name: "ZCOOLKuaiLe-Regular", size: 20) != nil
    }()
}
