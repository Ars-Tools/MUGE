@_exported public import CLK
import Foundation
import Metal
import QuartzCore
import Synchronization
#if os(macOS)
import AppKit
import CoreVideo
#endif

extension CAFrameRateRange {
    /// Constructs a `CAFrameRateRange` targeting `fps` frames per second.
    @inlinable
    public static func targetFPS(_ fps: Int) -> CAFrameRateRange {
        let clamped = Float(max(1, min(240, fps)))
        let minimum = min(30.0, clamped)
        return CAFrameRateRange(minimum: minimum, maximum: clamped, preferred: clamped)
    }
}

/// Frame payload delivered by a `DisplayLink` when a `CAMetalDrawable` is ready for encoding.
@frozen
public struct DisplayFrame: @unchecked Sendable {
    /// Drawable to render into and present.
    public let drawable: any CAMetalDrawable
    /// Scheduled scanout timestamp on the `DisplayLink`'s `time` axis.
    public let presentation: CMTime
    /// Submission deadline timestamp on the `base` (`CMClock.hostTimeClock`) axis.
    public let deadline: CMTime

    @inlinable
    public init(drawable: any CAMetalDrawable, presentation: CMTime, deadline: CMTime) {
        self.drawable = drawable
        self.presentation = presentation
        self.deadline = deadline
    }
}

/// Execution context on which a `DisplayLink` invokes its frame callback.
@frozen
public enum DisplayLinkSchedule: Sendable, Equatable {
    /// Invokes the handler on `RunLoop.main` (`@MainActor`-isolated).
    case main
    /// Invokes the handler on a dedicated high-priority background thread.
    case dedicated
}

@frozen
public enum DisplayLinkError: Error, Sendable, Equatable {
    case creationFailed(Int32)
}

/// Unified display-refresh scheduler and external `MUCE.Chrono.SynchroniseSource` clock
/// abstracting `CAMetalDisplayLink` and `CVDisplayLink`.
public protocol DisplayLink: AnyObject, SynchroniseSource {
    init(
        layer: CAMetalLayer,
        preferredFrameRateRange: CAFrameRateRange,
        schedule: DisplayLinkSchedule,
        handler: @escaping @Sendable (DisplayFrame) -> Void
    ) throws

    var isPaused: Bool { get set }
    var preferredFrameRateRange: CAFrameRateRange { get set }
    func invalidate()
}

// MARK: - Hardware-Signaled In-Flight GPU Slot Pacer (`MTLSharedEvent`)

/// Lock-free, allocation-free GPU ring-buffer pacer backed by `MTLSharedEvent` and bounded by `DisplayFrame.deadline`.
public final class InFlightGate: Sendable {
    public let event: any MTLSharedEvent
    public let capacity: UInt64
    private let nextTicket = Mutex<UInt64>(1)

    public init?(device: any MTLDevice, capacity: Int = 3) {
        guard let shared = device.makeSharedEvent() else { return nil }
        self.event = shared
        self.capacity = UInt64(max(1, capacity))
    }

    /// Acquires the next monotonic GPU ticket, waiting at most until `deadline` if `capacity` frames are already in flight.
    /// Returns `nil` without stalling past `deadline` if the GPU remains saturated.
    public func acquire(until deadline: CMTime) -> UInt64? {
        nextTicket.withLock { ticket in
            if ticket > capacity {
                let now = CMClock.hostTimeClock.time
                let remainingSeconds = max(0.0, (deadline - now).seconds)
                let timeoutMS = UInt64(min(remainingSeconds * 1_000.0, Double(UInt64.max)))
                guard event.wait(untilSignaledValue: ticket - capacity, timeoutMS: timeoutMS) else {
                    return nil
                }
            }
            let acquired = ticket
            ticket &+= 1
            return acquired
        }
    }

    /// Encodes GPU completion signaling for `ticket` onto `commandBuffer`.
    @inlinable
    public func signal(_ commandBuffer: any MTLCommandBuffer, ticket: UInt64) {
        commandBuffer.encodeSignalEvent(event, value: ticket)
    }

    /// Releases `ticket` immediately on CPU if encoding is aborted before committing a command buffer.
    public func cancel(_ ticket: UInt64) {
        if event.signaledValue < ticket {
            event.signaledValue = ticket
        }
    }
}

// MARK: - CAMetalDisplayLink Implementation (macOS, Mac Catalyst, iOS, tvOS)

public final class MetalDisplayLink: DisplayLink {
    private final class DelegateProxy: NSObject, CAMetalDisplayLinkDelegate, @unchecked Sendable {
        let handler: @Sendable (DisplayFrame) -> Void
        var runLoop: CFRunLoop?
        let stopped = Atomic<Bool>(false)

        init(handler: @escaping @Sendable (DisplayFrame) -> Void) {
            self.handler = handler
            super.init()
        }

        func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
            guard !stopped.load(ordering: .acquiring) else { return }
            let presentation = CMTime(seconds: update.targetPresentationTimestamp, preferredTimescale: 1_000_000_000)
            let deadline = CMTime(seconds: update.targetTimestamp, preferredTimescale: 1_000_000_000)
            handler(DisplayFrame(drawable: update.drawable, presentation: presentation, deadline: deadline))
        }
    }

    private struct ClockState {
        var epoch: CMTime
        var pausedAt: CMTime?
        var invalidated: Bool = false
    }

    nonisolated(unsafe) private let link: CAMetalDisplayLink
    private let proxy: DelegateProxy
    private let state: Mutex<ClockState>

    public init(
        layer: CAMetalLayer,
        preferredFrameRateRange: CAFrameRateRange = .default,
        schedule: DisplayLinkSchedule = .main,
        handler: @escaping @Sendable (DisplayFrame) -> Void
    ) throws {
        let now = CMClock.hostTimeClock.time
        let proxy = DelegateProxy(handler: handler)
        let displayLink = CAMetalDisplayLink(metalLayer: layer)
        displayLink.preferredFrameRateRange = preferredFrameRateRange
        displayLink.isPaused = false
        displayLink.delegate = proxy

        self.link = displayLink
        self.proxy = proxy
        self.state = Mutex(ClockState(epoch: now, pausedAt: nil))

        switch schedule {
        case .main:
            if Thread.isMainThread {
                displayLink.add(to: .main, forMode: .common)
            } else {
                nonisolated(unsafe) let dl = displayLink
                RunLoop.main.perform(inModes: [.common]) {
                    dl.add(to: .main, forMode: .common)
                }
            }
        case .dedicated:
            let ready = DispatchSemaphore(value: 0)
            nonisolated(unsafe) let dl = displayLink
            let thread = Thread {
                let rl = RunLoop.current
                proxy.runLoop = rl.getCFRunLoop()
                let keepAlive = Port()
                rl.add(keepAlive, forMode: .common)
                dl.add(to: rl, forMode: .common)
                ready.signal()
                while !proxy.stopped.load(ordering: .acquiring) {
                    autoreleasepool {
                        _ = rl.run(mode: .default, before: .distantFuture)
                    }
                }
                dl.remove(from: rl, forMode: .common)
                rl.remove(keepAlive, forMode: .common)
            }
            thread.name = "ars.muge.metal-display-link"
            thread.qualityOfService = .userInteractive
            thread.start()
            ready.wait()
        }
    }

    public var sign: CMTime {
        state.withLock { $0.epoch }
    }

    public var base: CMTime {
        CMClock.hostTimeClock.time
    }

    public var time: CMTime {
        state.withLock { s in
            s.pausedAt ?? CMClock.hostTimeClock.time
        }
    }

    public var rate: Float64 {
        state.withLock { s in
            (s.invalidated || s.pausedAt != nil) ? 0.0 : 1.0
        }
    }

    public var isPaused: Bool {
        get { state.withLock { $0.pausedAt != nil || $0.invalidated } }
        set {
            let changed: Bool = state.withLock { s in
                guard !s.invalidated else { return false }
                let currentlyPaused = s.pausedAt != nil
                guard currentlyPaused != newValue else { return false }
                let now = CMClock.hostTimeClock.time
                s.epoch = now
                s.pausedAt = newValue ? now : nil
                return true
            }
            if changed {
                link.isPaused = newValue
            }
        }
    }

    public var preferredFrameRateRange: CAFrameRateRange {
        get { link.preferredFrameRateRange }
        set { link.preferredFrameRateRange = newValue }
    }

    public func invalidate() {
        let shouldInvalidate = state.withLock { s -> Bool in
            guard !s.invalidated else { return false }
            let now = CMClock.hostTimeClock.time
            s.invalidated = true
            if s.pausedAt == nil {
                s.pausedAt = now
                s.epoch = now
            }
            return true
        }
        guard shouldInvalidate else { return }
        proxy.stopped.store(true, ordering: .releasing)
        link.invalidate()
        if let rl = proxy.runLoop {
            CFRunLoopStop(rl)
        }
    }

    deinit {
        invalidate()
    }
}

// MARK: - CoreVideoDisplayLink Implementation (macOS Only)

#if os(macOS)
public final class CoreVideoDisplayLink: DisplayLink {
    private struct PendingMainTick {
        var presentation: CMTime
        var deadline: CMTime
        var outputHost: CMTime
    }

    private struct State {
        var epoch: CMTime
        var pausedTime: CMTime?
        var range: CAFrameRateRange
        var lastDispatchHostSeconds: Double = -.infinity
        var pendingMain: PendingMainTick?
        var mainScheduled: Bool = false
        var displayID: CGDirectDisplayID
        var invalidated: Bool = false
    }

    nonisolated(unsafe) private let link: CVDisplayLink
    nonisolated(unsafe) private weak var layer: CAMetalLayer?
    private let state: Mutex<State>

    public init(
        layer: CAMetalLayer,
        preferredFrameRateRange: CAFrameRateRange = .default,
        schedule: DisplayLinkSchedule = .main,
        handler: @escaping @Sendable (DisplayFrame) -> Void
    ) throws {
        let initialDisplayID = CGMainDisplayID()
        var created: CVDisplayLink?
        var status = CVDisplayLinkCreateWithCGDisplay(initialDisplayID, &created)
        if status != kCVReturnSuccess || created == nil {
            status = CVDisplayLinkCreateWithActiveCGDisplays(&created)
        }
        guard status == kCVReturnSuccess, let cvLink = created else {
            throw DisplayLinkError.creationFailed(status)
        }

        let now = CMClock.hostTimeClock.time
        self.link = cvLink
        self.layer = layer
        self.state = Mutex(State(
            epoch: now,
            pausedTime: nil,
            range: preferredFrameRateRange,
            displayID: CVDisplayLinkGetCurrentCGDisplay(cvLink)
        ))

        let callbackStatus = CVDisplayLinkSetOutputHandler(cvLink) { [weak self] _, inNow, inOutputTime, _, _ in
            self?.handleTick(inNow: inNow.pointee, inOutput: inOutputTime.pointee, schedule: schedule, handler: handler)
            return kCVReturnSuccess
        }
        guard callbackStatus == kCVReturnSuccess else {
            throw DisplayLinkError.creationFailed(callbackStatus)
        }

        let startStatus = CVDisplayLinkStart(cvLink)
        guard startStatus == kCVReturnSuccess else {
            throw DisplayLinkError.creationFailed(startStatus)
        }
    }

    /// Updates the `CGDirectDisplayID` driving this `CVDisplayLink` when its hosting window moves across screens.
    public func updateDisplay(_ displayID: CGDirectDisplayID) {
        let shouldSwitch = state.withLock { s -> Bool in
            guard !s.invalidated, s.displayID != displayID else { return false }
            s.displayID = displayID
            s.epoch = CMClock.hostTimeClock.time
            return true
        }
        if shouldSwitch {
            CVDisplayLinkSetCurrentCGDisplay(link, displayID)
        }
    }

    private func snapshotCurrent() -> (sign: CMTime, base: CMTime, time: CMTime, rate: Float64) {
        let (epoch, paused, invalidated) = state.withLock { ($0.epoch, $0.pausedTime, $0.invalidated) }
        let hostNow = CMClock.hostTimeClock.time
        if invalidated || paused != nil {
            return (epoch, hostNow, paused ?? hostNow, 0.0)
        }
        var ts = CVTimeStamp()
        ts.version = 0
        if CVDisplayLinkGetCurrentTime(link, &ts) == kCVReturnSuccess, ts.videoTimeScale > 0 {
            let baseTime = CMClockMakeHostTimeFromSystemUnits(ts.hostTime)
            let videoTime = CMTime(value: ts.videoTime, timescale: ts.videoTimeScale)
            let scalar = (ts.flags & CVTimeStampFlags.rateScalarValid.rawValue) != 0 && ts.rateScalar > 0
                ? ts.rateScalar
                : 1.0
            return (epoch, baseTime, videoTime, scalar)
        }
        return (epoch, hostNow, hostNow, 1.0)
    }

    public var sign: CMTime { snapshotCurrent().sign }
    public var base: CMTime { snapshotCurrent().base }
    public var time: CMTime { snapshotCurrent().time }
    public var rate: Float64 { snapshotCurrent().rate }

    public var isPaused: Bool {
        get { state.withLock { $0.pausedTime != nil || $0.invalidated } }
        set {
            enum Action { case none, pause, resume }
            let currentVideoTime = snapshotCurrent().time
            let action = state.withLock { s -> Action in
                guard !s.invalidated else { return .none }
                let currentlyPaused = s.pausedTime != nil
                guard currentlyPaused != newValue else { return .none }
                s.epoch = CMClock.hostTimeClock.time
                if newValue {
                    s.pausedTime = currentVideoTime
                    s.pendingMain = nil
                    return .pause
                } else {
                    s.pausedTime = nil
                    return .resume
                }
            }
            switch action {
            case .none:
                break
            case .pause:
                CVDisplayLinkStop(link)
            case .resume:
                CVDisplayLinkStart(link)
            }
        }
    }

    public var preferredFrameRateRange: CAFrameRateRange {
        get { state.withLock { $0.range } }
        set { state.withLock { $0.range = newValue } }
    }

    public func invalidate() {
        let currentVideoTime = snapshotCurrent().time
        let shouldStop = state.withLock { s -> Bool in
            guard !s.invalidated else { return false }
            s.invalidated = true
            if s.pausedTime == nil {
                s.pausedTime = currentVideoTime
                s.epoch = CMClock.hostTimeClock.time
            }
            s.pendingMain = nil
            return true
        }
        if shouldStop {
            CVDisplayLinkStop(link)
        }
    }

    private func handleTick(
        inNow: CVTimeStamp,
        inOutput: CVTimeStamp,
        schedule: DisplayLinkSchedule,
        handler: @escaping @Sendable (DisplayFrame) -> Void
    ) {
        let outputHost = CMClockMakeHostTimeFromSystemUnits(inOutput.hostTime)
        let nowHost = CMClock.hostTimeClock.time
        // Pre-drawable deadline gate: drop immediately if target scanout has already passed.
        guard CMTimeCompare(nowHost, outputHost) < 0 else { return }

        let presentation = inOutput.videoTimeScale > 0
            ? CMTime(value: inOutput.videoTime, timescale: inOutput.videoTimeScale)
            : outputHost

        let lat = CVDisplayLinkGetOutputVideoLatency(link)
        let deadline: CMTime
        if (lat.flags & CVTimeFlags.isIndefinite.rawValue) == 0 && lat.timeScale > 0 && lat.timeValue > 0 {
            deadline = outputHost - CMTime(value: lat.timeValue, timescale: lat.timeScale)
        } else {
            deadline = outputHost
        }

        let hostSeconds = nowHost.seconds
        let shouldScheduleMain: Bool? = state.withLock { s in
            guard !s.invalidated, s.pausedTime == nil else { return nil }
            let targetFPS = s.range.preferred ?? s.range.maximum
            if targetFPS > 0 {
                let minInterval = 0.85 / Double(targetFPS)
                if hostSeconds - s.lastDispatchHostSeconds < minInterval {
                    return nil
                }
            }
            s.lastDispatchHostSeconds = hostSeconds
            switch schedule {
            case .dedicated:
                return false
            case .main:
                s.pendingMain = PendingMainTick(presentation: presentation, deadline: deadline, outputHost: outputHost)
                if s.mainScheduled {
                    return nil
                }
                s.mainScheduled = true
                return true
            }
        }

        guard let dispatchToMain = shouldScheduleMain else { return }

        if !dispatchToMain {
            guard CMTimeCompare(CMClock.hostTimeClock.time, outputHost) < 0,
                  let drawable = layer?.nextDrawable() else { return }
            handler(DisplayFrame(drawable: drawable, presentation: presentation, deadline: deadline))
            return
        }

        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            guard let self else { return }
            let tick = self.state.withLock { s -> PendingMainTick? in
                s.mainScheduled = false
                let pending = s.pendingMain
                s.pendingMain = nil
                guard !s.invalidated, s.pausedTime == nil else { return nil }
                return pending
            }
            guard let tick,
                  CMTimeCompare(CMClock.hostTimeClock.time, tick.outputHost) < 0,
                  let drawable = self.layer?.nextDrawable() else {
                return
            }
            handler(DisplayFrame(drawable: drawable, presentation: tick.presentation, deadline: tick.deadline))
        }
    }

    deinit {
        invalidate()
    }
}
#endif
