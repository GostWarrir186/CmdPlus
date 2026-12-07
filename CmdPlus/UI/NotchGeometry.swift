import CoreGraphics

/// Where the notch is and where the panel opens. Pure math, so it's testable.
/// All rects are in global screen coordinates (origin bottom-left).
nonisolated enum NotchGeometry {
    /// Hot zone width on screens without a notch.
    static let flatZoneWidth: CGFloat = 200
    /// A thin strip at the very top: the pointer stops there when pushed up,
    /// and it barely covers the menu bar.
    static let flatZoneHeight: CGFloat = 3

    /// The notch itself, or a strip at the top center of a screen without one.
    /// - Parameters:
    ///   - leftArea, rightArea: `NSScreen.auxiliaryTopLeftArea` / `auxiliaryTopRightArea` —
    ///     the menu bar parts left and right of the notch (nil without a notch).
    static func hotZone(screen: CGRect, leftArea: CGRect?, rightArea: CGRect?) -> CGRect {
        if let leftArea, let rightArea, rightArea.minX > leftArea.maxX {
            let bottom = min(leftArea.minY, rightArea.minY)
            return CGRect(x: leftArea.maxX, y: bottom, width: rightArea.minX - leftArea.maxX, height: screen.maxY - bottom)
        }
        return CGRect(
            x: screen.midX - flatZoneWidth / 2, y: screen.maxY - flatZoneHeight,
            width: flatZoneWidth, height: flatZoneHeight
        )
    }

    /// The panel hangs from the top edge, centered on the zone, kept inside the screen.
    static func panelFrame(size: CGSize, zone: CGRect, screen: CGRect) -> CGRect {
        var x = zone.midX - size.width / 2
        x = min(max(x, screen.minX), screen.maxX - size.width)
        return CGRect(x: x, y: screen.maxY - size.height, width: size.width, height: size.height)
    }
}
