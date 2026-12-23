import Foundation

/// The app's colours as 0xRRGGBB.
public enum Palette {
    public static let blue1: UInt32 = 0xA9BCFF  // light periwinkle
    public static let blue2: UInt32 = 0x6C86F5
    public static let blue3: UInt32 = 0x4254D6
    public static let blue4: UInt32 = 0x2B2F8F  // deep indigo
    public static let nose: UInt32 = 0x1C1F66
    public static let ink: UInt32 = 0x17151F
    public static let inkSoft: UInt32 = 0xB9B2CC
    public static let panel: UInt32 = 0x1E1B29

    // The workspace is neutral, like T3 Code; one blue carries the actions. These are the dark values,
    // the light ones are in `Theme` (Mac) and `T3` (iPhone Hub).
    public static let workspaceCanvas: UInt32 = 0x0A0A0A
    public static let workspaceSidebar: UInt32 = 0x111111
    /// Cards and inputs on the canvas (meeting transcript rows, tool tiles).
    public static let workspaceSurface: UInt32 = 0x171717
    public static let workspaceRaised: UInt32 = 0x1C1C1C
    public static let workspaceEdge: UInt32 = 0x2A2A2A
    public static let workspaceText: UInt32 = 0xF5F5F5
    public static let workspaceMuted: UInt32 = 0xA3A3A3

    public static let gradient: [UInt32] = [blue1, blue2, blue3, blue4]
    public static let gradientStops: [Double] = [0, 0.34, 0.68, 1]

    public static func rgb(_ hex: UInt32) -> (r: Double, g: Double, b: Double) {
        (Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }
}
