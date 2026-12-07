import AppKit
import Observation
import SwiftUI

/// Settings for opening the panel from the notch, stored in UserDefaults.
@Observable
final class NotchSettings {
    static let shared = NotchSettings()

    private enum Key {
        static let enabled = "notch.enabled"
        static let holdSeconds = "notch.holdSeconds"
        static let color = "notch.color"
        static let opensOnHold = "notch.opensOnHold"
    }

    /// Outline colors offered as swatches, as sRGB hex. The first is the default.
    static let swatches = ["FF9500", "FFCC00", "34C759", "32ADE6", "0A84FF", "BF5AF2", "FF2D55", "FFFFFF"]

    /// Any time the user types is kept within this range.
    static let holdRange: ClosedRange<Double> = 0.2...10
    static let defaultHold = 1.5

    var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Key.enabled); onChange() }
    }
    /// Resting the pointer in the notch opens the panel. A click always does.
    var opensOnHold: Bool {
        didSet { defaults.set(opensOnHold, forKey: Key.opensOnHold) }
    }
    /// How long the pointer has to stay in the notch before the panel opens.
    var holdSeconds: Double {
        didSet {
            let clamped = Self.clamp(holdSeconds)
            if clamped != holdSeconds { holdSeconds = clamped; return }
            defaults.set(holdSeconds, forKey: Key.holdSeconds)
        }
    }

    /// Color of the outline that runs around the notch, as sRGB hex ("FF9500").
    var colorHex: String {
        didSet {
            let valid = Self.normalizedHex(colorHex) ?? Self.swatches[0]
            if valid != colorHex { colorHex = valid; return }
            defaults.set(colorHex, forKey: Key.color)
        }
    }

    var color: Color { Self.color(hex: colorHex) }

    /// For the color picker: any color, stored as sRGB hex.
    var colorBinding: Binding<Color> {
        Binding(get: { self.color }, set: { self.colorHex = Self.hex(of: $0) })
    }

    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.object(forKey: Key.enabled) as? Bool ?? true
        opensOnHold = defaults.object(forKey: Key.opensOnHold) as? Bool ?? true
        let saved = defaults.object(forKey: Key.holdSeconds) as? Double ?? Self.defaultHold
        holdSeconds = Self.clamp(saved)
        colorHex = defaults.string(forKey: Key.color).flatMap(Self.normalizedHex) ?? Self.swatches[0]
    }

    /// Uppercase six-digit hex without "#", or nil if it isn't one.
    static func normalizedHex(_ text: String) -> String? {
        let hex = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "").uppercased()
        guard hex.count == 6, UInt32(hex, radix: 16) != nil else { return nil }
        return hex
    }

    static func color(hex: String) -> Color {
        let value = UInt32(hex, radix: 16) ?? 0xFF9500
        return Color(.sRGB,
                     red: Double((value >> 16) & 0xFF) / 255,
                     green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }

    static func hex(of color: Color) -> String {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return swatches[0] }
        func byte(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "%02X%02X%02X", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
    }

    /// Within range, rounded to a tenth of a second.
    static func clamp(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return defaultHold }
        return (min(max(seconds, holdRange.lowerBound), holdRange.upperBound) * 10).rounded() / 10
    }
}

/// What the notch island is doing.
@Observable
final class NotchModel {
    enum Phase { case idle, charging, open }

    var phase: Phase = .idle
    /// Size of the notch (or the flat-screen strip) in points.
    var notchSize = CGSize(width: 180, height: 32)
    var holdSeconds = NotchSettings.defaultHold
    var tint = NotchSettings.color(hex: NotchSettings.swatches[0])
    /// Bumped on every new hover, so the progress bar starts from zero each time —
    /// even when the previous one hasn't finished hiding yet.
    var chargeID = 0
    /// Size of the island while open, reported by the view — used to tell
    /// whether the pointer has left it.
    var openSize: CGSize = .zero
    @ObservationIgnored var close: () -> Void = {}
}

/// Opens the CmdPlus panel when the pointer rests in the notch.
///
/// Idle cost is one tiny invisible window per screen with a tracking area —
/// no timers, no event monitors. Monitors exist only while the panel is open.
final class NotchPanelController {
    static let shared = NotchPanelController()

    private let settings = NotchSettings.shared
    private let model = NotchModel()
    private var zones: [HotZoneWindow] = []
    private var island: IslandWindow?
    /// The screen's zone the island belongs to right now.
    private var activeZone: CGRect = .zero
    private var activeScreen: CGRect = .zero
    private var chargeTask: Task<Void, Never>?
    private var leaveTask: Task<Void, Never>?
    private var monitors: [Any] = []
    private var screenObserver: NSObjectProtocol?

    private init() {}

    func start() {
        settings.onChange = { [weak self] in self?.rebuild() }
        model.close = { [weak self] in self?.close() }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
        rebuild()
    }

    /// One hot zone per screen, or none when the feature is off.
    private func rebuild() {
        close(animated: false)
        zones.forEach { $0.orderOut(nil) }
        zones = []
        guard settings.isEnabled else { return }
        // Build the island (and its tiles) ahead of time, so the first open is smooth too.
        if island == nil { island = IslandWindow(model: model) }
        for screen in NSScreen.screens {
            let zone = NotchGeometry.hotZone(
                screen: screen.frame, leftArea: screen.auxiliaryTopLeftArea, rightArea: screen.auxiliaryTopRightArea
            )
            let screenFrame = screen.frame
            let window = HotZoneWindow(frame: zone) { [weak self] inside in
                self?.pointer(inside: inside, zone: zone, screen: screenFrame)
            } onClick: { [weak self] in
                self?.clicked(zone: zone, screen: screenFrame)
            }
            window.orderFrontRegardless()
            zones.append(window)
        }
    }

    // MARK: - Charging

    /// A click on the notch opens the panel right away, or closes it.
    private func clicked(zone: CGRect, screen: CGRect) {
        switch model.phase {
        case .open:
            close()
        case .idle, .charging:
            chargeTask?.cancel()
            prepare(zone: zone, screen: screen)
            open()
        }
    }

    private func prepare(zone: CGRect, screen: CGRect) {
        activeZone = zone
        activeScreen = screen
        model.notchSize = zone.size
        model.holdSeconds = settings.holdSeconds
        model.tint = settings.color
        showIsland()
    }

    private func pointer(inside: Bool, zone: CGRect, screen: CGRect) {
        if inside {
            guard settings.opensOnHold else { return }
            guard model.phase == .idle else {
                leaveTask?.cancel()
                return
            }
            beginCharging(zone: zone, screen: screen)
        } else if model.phase == .charging {
            cancelCharging()
        }
    }

    private func beginCharging(zone: CGRect, screen: CGRect) {
        prepare(zone: zone, screen: screen)
        island?.ignoresMouseEvents = true
        model.chargeID += 1
        model.phase = .charging
        chargeTask?.cancel()
        chargeTask = Task { [weak self, hold = settings.holdSeconds] in
            try? await Task.sleep(for: .seconds(hold))
            guard !Task.isCancelled else { return }
            self?.open()
        }
    }

    private func cancelCharging() {
        chargeTask?.cancel()
        chargeTask = nil
        model.phase = .idle
        hideIslandSoon()
    }

    // MARK: - Open and close

    private func open() {
        chargeTask = nil
        model.phase = .open
        island?.ignoresMouseEvents = false
        // Takes keys (Esc) without making CmdPlus the active app — the app you're in stays in front.
        island?.makeKey()
        installMonitors()
    }

    func close() { close(animated: true) }

    private func close(animated: Bool) {
        chargeTask?.cancel()
        leaveTask?.cancel()
        removeMonitors()
        guard model.phase != .idle else { return }
        model.phase = .idle
        island?.ignoresMouseEvents = true
        if animated {
            hideIslandSoon()
        } else {
            island?.orderOut(nil)
        }
    }

    private func showIsland() {
        if island == nil {
            island = IslandWindow(model: model)
        }
        guard let island else { return }
        let size = IslandWindow.size(on: activeScreen)
        island.setFrame(NotchGeometry.panelFrame(size: size, zone: activeZone, screen: activeScreen), display: false)
        island.orderFrontRegardless()
    }

    /// After the shrink animation, take the window away (and free its views).
    private func hideIslandSoon() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, self.model.phase == .idle else { return }
            self.island?.orderOut(nil)
        }
    }

    // MARK: - Leaving the open panel

    private func installMonitors() {
        removeMonitors()
        if let moved = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPointer() }
        }) { monitors.append(moved) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved], handler: { [weak self] event in
            MainActor.assumeIsolated { self?.checkPointer() }
            return event
        }) { monitors.append(local) }
        // A click anywhere else closes it, like a menu.
        if let click = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }) { monitors.append(click) }
        // The open island covers the notch, so a click on the notch lands here: close.
        if let notchClick = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown], handler: { [weak self] event in
            guard let self, self.activeZone.contains(NSEvent.mouseLocation) else { return event }
            MainActor.assumeIsolated { self.close() }
            return nil
        }) { monitors.append(notchClick) }
        if let keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
            guard event.keyCode == 53 else { return event } // Esc
            MainActor.assumeIsolated { self?.close() }
            return nil
        }) { monitors.append(keys) }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    /// The pointer left the island: close after a short grace period, so a
    /// shaky hand doesn't close it.
    private func checkPointer() {
        guard model.phase == .open else { return }
        let size = model.openSize
        let rect = CGRect(
            x: activeZone.midX - size.width / 2, y: activeScreen.maxY - size.height,
            width: size.width, height: size.height
        ).insetBy(dx: -24, dy: -24)
        if rect.contains(NSEvent.mouseLocation) {
            leaveTask?.cancel()
            leaveTask = nil
        } else if leaveTask == nil {
            leaveTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                self?.close()
            }
        }
    }
}

// MARK: - Windows

/// Invisible window over the notch that notices the pointer and clicks.
private final class HotZoneWindow: NSPanel {
    init(frame: CGRect, onHover: @escaping (Bool) -> Void, onClick: @escaping () -> Void) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        hasShadow = false
        // Fully clear pixels let the mouse fall through, so the zone keeps a
        // trace of alpha. It sits on the notch (or a 3 pt strip), so nothing is hidden.
        backgroundColor = NSColor(white: 0, alpha: 0.002)
        isReleasedWhenClosed = false
        contentView = HoverView(onHover: onHover, onClick: onClick)
    }

    override var canBecomeKey: Bool { false }
}

private final class HoverView: NSView {
    private let onHover: (Bool) -> Void
    private let onClick: () -> Void

    init(onHover: @escaping (Bool) -> Void, onClick: @escaping () -> Void) {
        self.onHover = onHover
        self.onClick = onClick
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self
        ))
    }

    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }
    override func mouseDown(with event: NSEvent) { onClick() }
    // CmdPlus is never the active app, so the first click must count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The black island that grows out of the notch. Its window is large and mostly
/// transparent; the island draws itself at the top and clicks around it pass through.
private final class IslandWindow: NSPanel {
    static func size(on screen: CGRect) -> CGSize {
        CGSize(width: 440, height: max(400, screen.height - 80))
    }

    init(model: NotchModel) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = false
        appearance = NSAppearance(named: .darkAqua)
        let hosting = NSHostingView(rootView: NotchIslandView(model: model)
            .environment(ModuleManager.shared))
        hosting.sizingOptions = []
        contentView = hosting
    }

    override var canBecomeKey: Bool { true }
}

// MARK: - View

struct NotchIslandView: View {
    let model: NotchModel

    /// Padding around the tiles inside the island.
    private static let inset: CGFloat = 14

    /// Charging: the notch's own outline. Open: as narrow as the notch inside the
    /// menu bar — so menu bar icons on both sides stay visible — then widening
    /// below it into the panel.
    private var shape: IslandShape {
        let notch = model.notchSize
        guard model.phase == .open else {
            return IslandShape(neckInset: 0, neckHeight: notch.height, bottomRadius: 9)
        }
        return IslandShape(
            neckInset: max((panelSize.width - notch.width) / 2, 0),
            neckHeight: notch.height,
            bottomRadius: 30
        )
    }

    /// The panel's natural size, measured while it's hidden, so the island can
    /// grow straight to it.
    @State private var panelSize = CGSize(width: 368, height: 320)

    var body: some View {
        VStack(spacing: 0) {
            island
                .onGeometryChange(for: CGSize.self, of: \.size) { model.openSize = $0 }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .environment(\.colorScheme, .dark)
        // No bounce: an overshoot made the island settle with a twitch.
        .animation(.smooth(duration: 0.38), value: model.phase)
    }

    private var islandSize: CGSize {
        let notch = model.notchSize
        switch model.phase {
        case .idle: return notch
        case .charging: return CGSize(width: notch.width + 2 * NotchTrace.outset, height: notch.height + NotchTrace.outset)
        case .open: return panelSize
        }
    }

    private var island: some View {
        let isOpen = model.phase == .open
        return ZStack(alignment: .top) {
            // Built once and kept, only shown when open: building the tiles at the
            // moment of opening made fast opens stutter.
            panel
                .fixedSize()
                .onGeometryChange(for: CGSize.self, of: \.size) { panelSize = $0 }
                .opacity(isOpen ? 1 : 0)
                .animation(isOpen ? .easeOut(duration: 0.22).delay(0.12) : .easeIn(duration: 0.1), value: isOpen)
                .allowsHitTesting(isOpen)

            if model.phase == .charging {
                ChargingOutline(duration: model.holdSeconds, tint: model.tint)
                    .id(model.chargeID)
                    .frame(width: islandSize.width, height: islandSize.height)
            }
        }
        // The black shape grows from the notch to the panel's size; corners and
        // color animate along. While charging only the outline shows.
        .frame(width: islandSize.width, height: islandSize.height, alignment: .top)
        .background(shape.fill(isOpen ? Color.black : Color.clear))
        .clipShape(model.phase == .charging ? AnyShape(Rectangle().inset(by: -10)) : AnyShape(shape))
        .opacity(model.phase == .idle ? 0 : 1)
    }

    private var panel: some View {
        MenuBarPanel(close: model.close)
            // Start below the menu bar, clear of the body's rounded shoulders.
            .padding(.top, model.notchSize.height + 10 - Design.Panel.padding)
            .padding(.horizontal, Self.inset - Design.Panel.padding)
            .padding(.bottom, Self.inset - Design.Panel.padding)
    }
}

/// Two lines (orange by default) run around the notch from its top corners, down both sides
/// and along the bottom, meeting in the middle when the hold time is up.
/// A new instance (new `id`) for every hover, so it always starts from zero.
private struct ChargingOutline: View {
    let duration: Double
    let tint: Color
    @State private var progress = 0.0

    var body: some View {
        // Both halves are one shape, stroked and lit once — two separate strokes
        // doubled up into a brighter dot where they met in the middle.
        NotchTraces(progress: progress)
            .stroke(style: Self.stroke)
        .foregroundStyle(tint.gradient)
        .shadow(color: tint.opacity(0.7), radius: 3)
        .onAppear {
            withAnimation(.linear(duration: duration)) { progress = 1 }
        }
    }

    private static let stroke = StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
}

/// Both halves of the outline, each drawn up to `progress`, as a single path.
private struct NotchTraces: Shape {
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = NotchTrace(mirrored: false).path(in: rect).trimmedPath(from: 0, to: progress)
        path.addPath(NotchTrace(mirrored: true).path(in: rect).trimmedPath(from: 0, to: progress))
        return path
    }
}

/// Half of the notch outline, drawn just outside its edge: from the top corner
/// down the side and along the bottom to the center.
private struct NotchTrace: Shape {
    let mirrored: Bool
    /// Gap between the hardware notch and the line, so the line is visible.
    static let outset: CGFloat = 2.5
    static let cornerRadius: CGFloat = 10

    func path(in rect: CGRect) -> Path {
        let o = Self.outset, r = Self.cornerRadius + o
        let left = rect.minX + o / 2, bottom = rect.maxY - o / 2
        var path = Path()
        path.move(to: CGPoint(x: left, y: rect.minY))
        path.addLine(to: CGPoint(x: left, y: bottom - r))
        path.addQuadCurve(to: CGPoint(x: left + r, y: bottom), control: CGPoint(x: left, y: bottom))
        path.addLine(to: CGPoint(x: rect.midX, y: bottom))
        guard mirrored else { return path }
        return path.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: rect.minX + rect.maxX, ty: 0))
    }
}

/// The island outline. At the top a "neck" as wide as the notch, `neckInset` in from
/// each side, as tall as the menu bar; below it the body, rounded at the bottom.
/// With `neckInset` 0 it's simply the notch shape.
struct IslandShape: Shape {
    var neckInset: CGFloat
    var neckHeight: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(neckInset, bottomRadius) }
        set { neckInset = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let inset = min(max(neckInset, 0), rect.width / 2)
        let neckBottom = min(neckHeight, rect.height)
        // The neck flares out with a soft curve; the body's top corners are rounded.
        let flare = min(10, inset)
        let shoulder = min(14, max(inset - flare, 0), max(rect.height - neckBottom, 0) / 2)
        let bottom = min(bottomRadius, rect.width / 2, max(rect.height - neckBottom - shoulder, 0))

        var path = Path()
        let left = rect.minX + inset, right = rect.maxX - inset
        path.move(to: CGPoint(x: left, y: rect.minY))
        path.addLine(to: CGPoint(x: left, y: neckBottom - flare))
        path.addQuadCurve(to: CGPoint(x: left - flare, y: neckBottom), control: CGPoint(x: left, y: neckBottom))
        path.addLine(to: CGPoint(x: rect.minX + shoulder, y: neckBottom))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: neckBottom + shoulder), control: CGPoint(x: rect.minX, y: neckBottom))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - bottom))
        path.addQuadCurve(to: CGPoint(x: rect.minX + bottom, y: rect.maxY), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - bottom, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY - bottom), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: neckBottom + shoulder))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - shoulder, y: neckBottom), control: CGPoint(x: rect.maxX, y: neckBottom))
        path.addLine(to: CGPoint(x: right + flare, y: neckBottom))
        path.addQuadCurve(to: CGPoint(x: right, y: neckBottom - flare), control: CGPoint(x: right, y: neckBottom))
        path.addLine(to: CGPoint(x: right, y: rect.minY))
        path.closeSubpath()
        return path
    }
}
