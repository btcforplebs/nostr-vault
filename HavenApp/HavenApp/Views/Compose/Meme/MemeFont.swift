import CoreText
import SwiftUI

/// The meme lettering: Anton, a free (SIL OFL, see Fonts/Anton-OFL.txt)
/// heavy condensed face in the Impact style. Impact itself is licensed, so
/// it is not bundled. Registered for this process the first time a meme
/// view asks for it, so no Info.plist font list is needed on either platform.
enum MemeFont {
    static let postScriptName = "Anton-Regular"

    private static let registered: Bool = {
        guard let url = Bundle.main.url(forResource: "Anton-Regular", withExtension: "ttf") else { return false }
        var error: Unmanaged<CFError>?
        if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) { return true }
        // Already registered (a second process-scope call) still counts.
        return CTFontCreateWithName(postScriptName as CFString, 12, nil).postScriptName == postScriptName
    }()

    /// Anton at `size` points, fixed (memes don't follow Dynamic Type: the
    /// size is part of the picture). Falls back to the system's black
    /// condensed face if the font file is missing from the build.
    static func font(size: CGFloat) -> Font {
        registered
            ? .custom(postScriptName, fixedSize: size)
            : .system(size: size, weight: .black).width(.condensed)
    }
}

private extension CTFont {
    var postScriptName: String { CTFontCopyPostScriptName(self) as String }
}
