import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Synchronization

/// Intercepts scroll and side-button events system-wide.
///
/// The tap runs on its own thread, so a busy main thread (SwiftUI layout, saving
/// history, a slow app answering Accessibility calls) never delays scrolling or
/// makes macOS switch the tap off. It only exists while there's something to do
/// (see `MouseSettings.needsEventTap`), and the glide timer only runs mid-glide.
///
/// Call `start`, `stop` and `update` from the main thread.
final class MouseEventTap {
    /// Marks events CmdPlus posts itself, so the tap lets them through untouched.
    nonisolated static let syntheticMarker: Int64 = 0x434D_4450 // "CMDP"

    private let config = SharedConfig()
    private var worker: TapWorker?

    var isRunning: Bool { worker != nil }

    /// Settings changed — the tap thread picks them up with the next event.
    func update(_ newConfig: MouseConfig) {
        config.value.withLock { $0 = newConfig }
    }

    /// Returns `false` if the system refused (usually: no Accessibility permission).
    @discardableResult
    func start() -> Bool {
        guard worker == nil else { return true }
        let worker = TapWorker(config: config)
        guard worker.start() else { return false }
        self.worker = worker
        return true
    }

    func stop() {
        worker?.stop()
        worker = nil
    }

    // MARK: - Pure helpers (tested)

    /// `kCGScrollPhase…` (began 1, changed 2, ended 4) and `kCGMomentumScrollPhase…`
    /// (begin 1, continue 2, end 3) values for a step.
    nonisolated static func phaseValues(_ phase: ScrollAnimator.Phase) -> (scroll: Int64, momentum: Int64) {
        switch phase {
        case .began: (1, 0)
        case .changed: (2, 0)
        case .ended: (4, 0)
        case .momentumBegan: (0, 1)
        case .momentumChanged: (0, 2)
        case .momentumEnded: (0, 3)
        }
    }

    /// Classic wheel mice send line-based, non-continuous scrolling. Trackpads and
    /// Magic Mouse send continuous scrolling, so they keep the system behavior.
    nonisolated static func isFromScrollWheel(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0
    }

    /// Rewrites a notch to scroll the given number of lines on each axis.
    nonisolated static func write(_ event: CGEvent, vertical: Double, horizontal: Double) {
        write(event, lines: vertical, line: .scrollWheelEventDeltaAxis1,
              point: .scrollWheelEventPointDeltaAxis1, fixed: .scrollWheelEventFixedPtDeltaAxis1)
        write(event, lines: horizontal, line: .scrollWheelEventDeltaAxis2,
              point: .scrollWheelEventPointDeltaAxis2, fixed: .scrollWheelEventFixedPtDeltaAxis2)
    }

    /// Setting one field makes macOS recompute the others, so the fractional
    /// value goes last.
    nonisolated private static func write(_ event: CGEvent, lines: Double,
                                          line: CGEventField, point: CGEventField, fixed: CGEventField) {
        var whole = lines.rounded()
        // A notch should never vanish when slowed down.
        if whole == 0 && lines != 0 { whole = lines < 0 ? -1 : 1 }
        event.setIntegerValueField(line, value: Int64(whole))
        event.setIntegerValueField(point, value: Int64((lines * 10).rounded()))
        event.setDoubleValueField(fixed, value: lines)
    }
}

/// Settings shared between the main thread (writes) and the tap thread (reads).
nonisolated private final class SharedConfig: Sendable {
    let value = Mutex(MouseConfig())
}

/// Everything that runs on the tap thread. One worker per start, so a restart
/// never shares state with a thread that's still shutting down.
/// All mutable state below is touched only on that thread.
nonisolated private final class TapWorker: @unchecked Sendable {
    private let config: SharedConfig
    private var tap: CFMachPort?
    /// The tap thread's run loop, for stopping it from the main thread.
    private let runLoop = Mutex<CFRunLoop?>(nil)

    /// Buttons whose press we swallowed, so we swallow the release too.
    private var swallowedButtons: Set<Int64> = []
    /// Buttons currently held down as a middle click.
    private var middleClickButtons: Set<Int64> = []
    /// A single click waiting to see whether a second one follows.
    private var pendingClick: Timer?

    private var animator: ScrollAnimator?
    private var glideTimer: Timer?
    /// Modifier keys and trackpad setting of the last real wheel event, reused for the glide.
    private var glideFlags: CGEventFlags = []
    private var glideTrackpad = false

    private let eventSource: CGEventSource?

    init(config: SharedConfig) {
        self.config = config
        eventSource = CGEventSource(stateID: .combinedSessionState)
        eventSource?.userData = MouseEventTap.syntheticMarker
    }

    /// Creates the tap here (so a refusal is reported right away) and runs it on a new thread.
    func start() -> Bool {
        let types: [CGEventType] = [.scrollWheel, .otherMouseDown, .otherMouseUp, .otherMouseDragged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: mouseEventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        self.tap = tap

        let ready = DispatchSemaphore(value: 0)
        // The thread keeps the worker alive until its run loop stops.
        let thread = Thread { [self] in
            let loop = CFRunLoopGetCurrent()
            runLoop.withLock { $0 = loop }
            guard let tap = self.tap else { return }
            let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(loop, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            CFRunLoopRun()
            // Stopped: clean up on this thread, where the state lives.
            CFRunLoopRemoveSource(loop, source, .commonModes)
            stopGlide()
            pendingClick?.invalidate()
            pendingClick = nil
            self.tap = nil
        }
        thread.name = "CmdPlus Mouse"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    /// Called on the main thread.
    func stop() {
        guard let loop = runLoop.withLock({ $0 }) else { return }
        // Disable first so no event waits on a stopping thread.
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { [self] in
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: false)
                CFMachPortInvalidate(tap)
            }
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        CFRunLoopWakeUp(loop)
    }

    /// Returns `nil` to drop the event.
    func handle(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // The system switches slow or interrupted taps off — switch it back on.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return event
        }
        if event.getIntegerValueField(.eventSourceUserData) == MouseEventTap.syntheticMarker {
            return event
        }

        let settings = config.value.withLock { $0 }
        switch type {
        case .scrollWheel:
            return handleScroll(event, settings: settings)
        case .otherMouseDown:
            return handleButtonDown(event, settings: settings)
        case .otherMouseUp:
            return handleButtonUp(event)
        case .otherMouseDragged:
            let button = event.getIntegerValueField(.mouseEventButtonNumber)
            return swallowedButtons.contains(button) ? nil : event
        default:
            return event
        }
    }

    // MARK: - Scrolling

    private func handleScroll(_ event: CGEvent, settings: MouseConfig) -> CGEvent? {
        guard MouseEventTap.isFromScrollWheel(event) else { return event }

        let input = ScrollPlanner.Input(
            wholeVertical: Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis1)),
            acceleratedVertical: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1),
            wholeHorizontal: Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis2)),
            acceleratedHorizontal: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2),
            flags: event.flags
        )

        guard let profile = ScrollProfile.make(
            smoothness: settings.smoothness, speed: settings.speed, precision: settings.precision
        ) else {
            switch ScrollPlanner.plan(input, config: settings) {
            case .zoom(let zoomIn):
                KeyCombo(zoomIn ? kVK_ANSI_Equal : kVK_ANSI_Minus, .maskCommand).post()
                return nil
            case .scroll(let vertical, let horizontal, let removeFlags):
                MouseEventTap.write(event, vertical: vertical, horizontal: horizontal)
                event.flags.subtract(removeFlags)
                return event
            }
        }

        switch ScrollPlanner.tick(input, config: settings) {
        case .zoom(let zoomIn):
            KeyCombo(zoomIn ? kVK_ANSI_Equal : kVK_ANSI_Minus, .maskCommand).post()
            return nil
        case .glide(let dx, let dy, let multiplier, let removeFlags):
            // Replace the notch with a glide.
            var flags = event.flags
            flags.subtract(removeFlags)
            if animator?.profile != profile {
                animator = ScrollAnimator(profile: profile)
            }
            animator?.sendsMomentum = settings.trackpadSimulation
            animator?.addTick(dx: dx, dy: dy, multiplier: multiplier, at: ProcessInfo.processInfo.systemUptime)
            glideFlags = flags
            glideTrackpad = settings.trackpadSimulation
            startGlide()
            return nil
        }
    }

    private func startGlide() {
        guard glideTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            self?.glideFrame()
        }
        RunLoop.current.add(timer, forMode: .common)
        glideTimer = timer
        glideFrame()
    }

    private func stopGlide() {
        glideTimer?.invalidate()
        glideTimer = nil
    }

    private func glideFrame() {
        guard var animator else { return stopGlide() }
        let steps = animator.frame(at: ProcessInfo.processInfo.systemUptime)
        let idle = animator.isIdle
        self.animator = animator
        for step in steps { post(step) }
        if idle { stopGlide() }
    }

    private func post(_ step: ScrollAnimator.Step) {
        let isPhaseOnly = step.dx == 0 && step.dy == 0
        // Without trackpad phases there's nothing to begin or end.
        if isPhaseOnly && !glideTrackpad { return }
        guard let event = CGEvent(scrollWheelEvent2Source: eventSource, units: .pixel,
                                  wheelCount: 2, wheel1: step.dy, wheel2: step.dx, wheel3: 0)
        else { return }
        if glideTrackpad {
            let phases = MouseEventTap.phaseValues(step.phase)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phases.scroll)
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: phases.momentum)
        }
        event.flags = glideFlags
        // No location and not the HID level: posting there with a position
        // would pull the cursor back to where the glide started. A fresh event
        // already carries the current cursor position.
        event.post(tap: .cgSessionEventTap)
    }

    // MARK: - Buttons

    private func handleButtonDown(_ event: CGEvent, settings: MouseConfig) -> CGEvent? {
        let button = event.getIntegerValueField(.mouseEventButtonNumber)
        // The "+" field in Settings needs to see the real click.
        guard !settings.isCapturingButtons else { return event }

        let clickCount = event.getIntegerValueField(.mouseEventClickState)
        let plan = ButtonPlanner.plan(button: button, clickCount: clickCount, bindings: settings.bindings)
        let location = event.location

        switch plan {
        case .passThrough:
            return event
        case .perform(let binding):
            pendingClick?.invalidate()
            pendingClick = nil
            run(binding, at: location, holding: true)
        case .waitForDoubleClick(let binding):
            pendingClick?.invalidate()
            let timer = Timer(timeInterval: NSEvent.doubleClickInterval, repeats: false) { [weak self] _ in
                self?.pendingClick = nil
                self?.run(binding, at: location, holding: false)
            }
            RunLoop.current.add(timer, forMode: .common)
            pendingClick = timer
        }
        swallowedButtons.insert(button)
        return nil
    }

    private func handleButtonUp(_ event: CGEvent) -> CGEvent? {
        let button = event.getIntegerValueField(.mouseEventButtonNumber)
        if middleClickButtons.remove(button) != nil {
            postMiddle(.otherMouseUp, at: event.location)
        }
        return swallowedButtons.remove(button) == nil ? event : nil
    }

    /// - Parameter holding: the button is still down, so a middle click can be held
    ///   (and released later); otherwise it's a complete click.
    private func run(_ binding: ButtonBinding, at location: CGPoint, holding: Bool) {
        switch binding.action.behavior {
        case .passThrough, .swallow:
            break
        case .keys(let combo):
            combo.post()
        case .middleClick:
            postMiddle(.otherMouseDown, at: location)
            if holding {
                middleClickButtons.insert(binding.button)
            } else {
                postMiddle(.otherMouseUp, at: location)
            }
        case .openApp(let url):
            DispatchQueue.main.async {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
        case .customShortcut:
            binding.shortcut?.combo.post()
        }
    }

    private func postMiddle(_ type: CGEventType, at location: CGPoint) {
        CGEvent(mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: location, mouseButton: .center)?
            .post(tap: .cghidEventTap)
    }
}

/// C callback for the tap. Runs on the tap thread.
nonisolated private func mouseEventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let worker = Unmanaged<TapWorker>.fromOpaque(userInfo).takeUnretainedValue()
    return worker.handle(type, event).map { Unmanaged.passUnretained($0) }
}
