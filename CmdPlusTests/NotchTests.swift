import CoreGraphics
import Foundation
import Testing
@testable import CmdPlus

@Suite("Notch")
struct NotchTests {
    private let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)

    @Test("The hot zone is the notch between the two menu bar halves")
    func notchZone() {
        let zone = NotchGeometry.hotZone(
            screen: screen,
            leftArea: CGRect(x: 0, y: 924, width: 645.5, height: 32),
            rightArea: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
        )
        #expect(zone == CGRect(x: 645.5, y: 924, width: 179, height: 32))
    }

    @Test("Without a notch it's a thin strip at the top center")
    func flatZone() {
        let external = CGRect(x: 1470, y: 0, width: 2560, height: 1440)
        let zone = NotchGeometry.hotZone(screen: external, leftArea: nil, rightArea: nil)
        #expect(zone.midX == external.midX)
        #expect(zone.maxY == external.maxY)
        #expect(zone.height == NotchGeometry.flatZoneHeight)
    }

    @Test("The panel hangs from the top, centered, and stays on screen")
    func panelFrame() {
        let zone = CGRect(x: 645.5, y: 924, width: 179, height: 32)
        let frame = NotchGeometry.panelFrame(size: CGSize(width: 440, height: 600), zone: zone, screen: screen)
        #expect(frame.midX == zone.midX)
        #expect(frame.maxY == screen.maxY)

        let nearEdge = CGRect(x: 1400, y: 950, width: 60, height: 6)
        let clamped = NotchGeometry.panelFrame(size: CGSize(width: 440, height: 600), zone: nearEdge, screen: screen)
        #expect(clamped.maxX == screen.maxX)
    }

    @Test("Hold time is remembered, kept in range and rounded to tenths")
    func settings() {
        let env = TestEnvironment()
        defer { env.cleanUp() }
        let settings = NotchSettings(defaults: env.defaults)
        #expect(settings.isEnabled)
        #expect(settings.holdSeconds == 1.5)
        settings.holdSeconds = 1
        #expect(NotchSettings(defaults: env.defaults).holdSeconds == 1)
        settings.holdSeconds = 2.37
        #expect(settings.holdSeconds == 2.4)
        settings.holdSeconds = 60
        #expect(settings.holdSeconds == 10)
        settings.holdSeconds = 0
        #expect(settings.holdSeconds == 0.2)
        env.defaults.set(-3.0, forKey: "notch.holdSeconds")
        #expect(NotchSettings(defaults: env.defaults).holdSeconds == 0.2)
    }

    @Test("Outline color: orange by default, any hex is kept, bad values fall back")
    func outlineColor() {
        let env = TestEnvironment()
        defer { env.cleanUp() }
        let settings = NotchSettings(defaults: env.defaults)
        #expect(settings.colorHex == "FF9500")
        settings.colorHex = "#0a84ff"
        #expect(settings.colorHex == "0A84FF")
        #expect(NotchSettings(defaults: env.defaults).colorHex == "0A84FF")
        settings.colorHex = "not a color"
        #expect(settings.colorHex == "FF9500")
        #expect(NotchSettings.hex(of: NotchSettings.color(hex: "34C759")) == "34C759")
    }
}
