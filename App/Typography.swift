import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
#if canImport(GooglyShared)
import GooglyShared
#endif

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        let c = Palette.rgb(hex)
        self.init(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: opacity)
    }
}

extension Font {
    /// Rounded display face from the design. Falls back to SF Rounded until Fredoka is bundled.
    static func fredoka(_ size: CGFloat) -> Font {
        UIFontCheck.has("Fredoka") ? .custom("Fredoka", size: size).weight(.bold) : .system(size: size, weight: .bold, design: .rounded)
    }

    static func plexSans(_ size: CGFloat) -> Font {
        UIFontCheck.has("IBM Plex Sans") ? .custom("IBM Plex Sans", size: size) : .system(size: size)
    }

    static func plexMono(_ size: CGFloat) -> Font {
        UIFontCheck.has("IBM Plex Mono") ? .custom("IBM Plex Mono", size: size) : .system(size: size, design: .monospaced)
    }
}

/// The workspace's fonts: the system font on the Mac, like T3 Code, and Plex on the iPhone.
extension Font {
    static func ui(_ size: CGFloat) -> Font {
        #if os(macOS)
        .system(size: size)
        #else
        .plexSans(size)
        #endif
    }

    static func code(_ size: CGFloat) -> Font {
        #if os(macOS)
        .system(size: size, design: .monospaced)
        #else
        .plexMono(size)
        #endif
    }

    /// Titles inside the workspace.
    static func heading(_ size: CGFloat) -> Font {
        #if os(macOS)
        .system(size: size * 0.86, weight: .semibold)
        #else
        .plexSans(size * 0.9).weight(.semibold)
        #endif
    }
}

enum UIFontCheck {
    private static let families: Set<String> = {
        #if canImport(UIKit)
        return Set(UIFont.familyNames)
        #elseif canImport(AppKit)
        return Set(NSFontManager.shared.availableFontFamilies)
        #else
        return []
        #endif
    }()

    static func has(_ family: String) -> Bool { families.contains(family) }
}

