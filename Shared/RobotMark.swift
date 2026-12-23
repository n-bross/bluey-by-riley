import SwiftUI

/// Keramik's face as a flat mark: his head, the display and two eyes. Fill it with the even-odd rule.
public struct RobotMark: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        let w = min(rect.width, rect.height * 1.5), h = w / 1.5
        let head = CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
        let glass = head.insetBy(dx: h * 0.15, dy: h * 0.15)
        var path = Path(roundedRect: head, cornerRadius: h / 2, style: .circular)
        path.addPath(Path(roundedRect: glass, cornerRadius: glass.height / 2, style: .circular))
        for side in [-1.0, 1.0] {
            path.addEllipse(in: CGRect(x: head.midX + side * w * 0.135 - h * 0.075, y: head.midY - h * 0.14, width: h * 0.15, height: h * 0.28))
        }
        return path
    }

    public static let style = FillStyle(eoFill: true)
}
