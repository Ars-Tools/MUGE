import CoreGraphics
import Dispatch
import Foundation
import Metal
import QuartzCore
import SwiftUI

/// Frame payload delivered by `CAMetalDisplayLink` for a single display refresh.
public struct MetalFrameUpdate {
    /// Drawable acquired by `CAMetalDisplayLink` for the upcoming scanout.
    public let drawable: any CAMetalDrawable
    /// Monotonic CoreAnimation timestamp when this frame is scheduled to appear on screen
    /// (`CAMetalDisplayLink.Update.targetPresentationTimestamp`). Use as the authoritative animation timeline.
    public let presentationTimestamp: CFTimeInterval
    /// Monotonic CoreAnimation deadline by which CPU/GPU submission for this frame must complete
    /// (`CAMetalDisplayLink.Update.targetTimestamp`).
    public let targetTimestamp: CFTimeInterval

    public init(
        drawable: any CAMetalDrawable,
        presentationTimestamp: CFTimeInterval,
        targetTimestamp: CFTimeInterval
    ) {
        self.drawable = drawable
        self.presentationTimestamp = presentationTimestamp
        self.targetTimestamp = targetTimestamp
    }

    public init(_ update: CAMetalDisplayLink.Update) {
        self.drawable = update.drawable
        self.presentationTimestamp = update.targetPresentationTimestamp
        self.targetTimestamp = update.targetTimestamp
    }
}

extension CAFrameRateRange {
    /// Constructs a `CAFrameRateRange` targeting `fps` frames per second.
    public static func targetFPS(_ fps: Int) -> CAFrameRateRange {
        let clamped = Float(max(1, min(240, fps)))
        let minimum = min(30.0, clamped)
        return CAFrameRateRange(minimum: minimum, maximum: clamped, preferred: clamped)
    }
}

/// Protocol for all `CAMetalLayer` + `CAMetalDisplayLink` renderers across AppKit and UIKit.
public protocol MetalDrawing: AnyObject {
    var device: any MTLDevice { get }
    @MainActor var preferredFrameRateRange: CAFrameRateRange { get }
    @MainActor func configure(layer: CAMetalLayer)
    @MainActor func draw(update: MetalFrameUpdate)
}

extension MetalDrawing {
    @MainActor public var preferredFrameRateRange: CAFrameRateRange { .default }

    @MainActor public func configure(layer: CAMetalLayer) {
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.maximumDrawableCount = 3
        layer.isOpaque = true
    }
}

/// Shared base class for Metal renderers driven by `CAMetalDisplayLink`.
///
/// Provides `device`, `commandQueue`, deadline-aware in-flight frame pacing,
/// monotonic `presentationTimestamp` -> `elapsedSeconds` timeline tracking,
/// and offscreen `BGRA8` texture/CGImage utilities for headless testing.
open class MetalRenderer: NSObject, MetalDrawing {
    public let device: any MTLDevice
    public let commandQueue: any MTLCommandQueue
    public let maxInFlightFrames: Int

    /// Optional preferred frame rate (`nil` uses the display's native ProMotion / refresh rate).
    @MainActor public var preferredFramesPerSecond: Int?

    private let inFlightSemaphore: DispatchSemaphore
    private var timelineOrigin: CFTimeInterval?

    public init?(
        device: (any MTLDevice)? = MTLCreateSystemDefaultDevice(),
        maxInFlightFrames: Int = 3
    ) {
        guard let dev = device, let queue = dev.makeCommandQueue() else {
            return nil
        }
        let slots = max(1, maxInFlightFrames)
        self.device = dev
        self.commandQueue = queue
        self.maxInFlightFrames = slots
        self.inFlightSemaphore = DispatchSemaphore(value: slots)
        super.init()
    }

    @MainActor open var preferredFrameRateRange: CAFrameRateRange {
        if let fps = preferredFramesPerSecond {
            return .targetFPS(fps)
        }
        return .default
    }

    @MainActor open func configure(layer: CAMetalLayer) {
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.maximumDrawableCount = max(2, min(3, maxInFlightFrames))
        layer.isOpaque = true
    }

    @MainActor open func draw(update: MetalFrameUpdate) {}

    /// Acquires an in-flight command buffer slot bounded by `targetTimestamp` so rendering never
    /// blocks past the `CAMetalDisplayLink` submission deadline.
    public func acquireInFlightSlot(targetTimestamp: CFTimeInterval) -> Bool {
        let now = CACurrentMediaTime()
        let remaining = targetTimestamp - now
        let timeout: DispatchTime = remaining > 0.000_2
            ? (.now() + min(0.004, remaining * 0.5))
            : .now()
        return inFlightSemaphore.wait(timeout: timeout) == .success
    }

    /// Releases an in-flight slot manually (e.g. on early guard exit) when not attached to a command buffer.
    public func releaseInFlightSlot() {
        inFlightSemaphore.signal()
    }

    /// Registers automatic release of an acquired in-flight slot upon GPU completion of `commandBuffer`.
    public func attachInFlightSlotRelease(to commandBuffer: any MTLCommandBuffer) {
        let sem = inFlightSemaphore
        commandBuffer.addCompletedHandler { _ in
            sem.signal()
        }
    }

    /// Converts a monotonic `presentationTimestamp` into elapsed seconds relative to the first
    /// presented frame (`0.0` on frame 0), resetting cleanly if a synthetic test timestamp rewinds.
    public func elapsedSeconds(at presentationTimestamp: CFTimeInterval) -> Float {
        if let origin = timelineOrigin, presentationTimestamp >= origin {
            return Float(presentationTimestamp - origin)
        }
        timelineOrigin = presentationTimestamp
        return 0
    }

    /// Resets the monotonic elapsed-time origin.
    public func resetTimeline() {
        timelineOrigin = nil
    }

    /// Allocates a shared `bgra8Unorm` texture suitable for headless offscreen rendering & CPU readback.
    public func makeOffscreenTexture(width: Int, height: Int) -> (any MTLTexture)? {
        let w = max(16, width)
        let h = max(16, height)
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: w,
            height: h,
            mipmapped: false
        )
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        return device.makeTexture(descriptor: desc)
    }

    /// Reads a shared `bgra8Unorm` texture into a `CGImage`.
    public static func makeCGImage(from texture: any MTLTexture) -> CGImage? {
        let width = texture.width
        let height = texture.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(
            &pixels,
            bytesPerRow: width * 4,
            from: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0
        )
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

// MARK: - Unified CAMetalDisplayLink Driver (macOS AppKit + iOS / Mac Catalyst UIKit)

@MainActor
private final class DisplayLinkDriver: NSObject, @preconcurrency CAMetalDisplayLinkDelegate {
    private var link: CAMetalDisplayLink?
    private weak var boundLayer: CAMetalLayer?
    weak var renderer: (any MetalDrawing)?
    var preferredFrameRateRangeOverride: CAFrameRateRange?

    var isRendering: Bool { link != nil }

    func sync(
        layer: CAMetalLayer?,
        renderer: (any MetalDrawing)?,
        isActive: Bool,
        scale: CGFloat,
        pixelSize: CGSize
    ) {
        self.renderer = renderer
        guard isActive, let layer, let renderer, pixelSize.width > 0, pixelSize.height > 0 else {
            stop()
            return
        }

        if layer.device !== renderer.device {
            renderer.configure(layer: layer)
        }
        if layer.contentsScale != scale {
            layer.contentsScale = scale
        }
        if layer.drawableSize != pixelSize {
            layer.drawableSize = pixelSize
        }

        let desiredRange = preferredFrameRateRangeOverride ?? renderer.preferredFrameRateRange
        if let existing = link, boundLayer === layer {
            if existing.preferredFrameRateRange != desiredRange {
                existing.preferredFrameRateRange = desiredRange
            }
            existing.isPaused = false
            return
        }

        stop()
        renderer.configure(layer: layer)
        layer.contentsScale = scale
        layer.drawableSize = pixelSize

        let displayLink = CAMetalDisplayLink(metalLayer: layer)
        displayLink.preferredFrameRateRange = desiredRange
        displayLink.isPaused = false
        displayLink.delegate = self
        displayLink.add(to: .main, forMode: .common)
        self.link = displayLink
        self.boundLayer = layer
    }

    func stop() {
        link?.invalidate()
        link = nil
        boundLayer = nil
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        renderer?.draw(update: MetalFrameUpdate(update))
    }
}

// MARK: - Cross-Platform SwiftUI Metal View (`NSViewRepresentable` / `UIViewRepresentable` Abstracted)

/// Cross-platform SwiftUI view hosting a `CAMetalLayer` driven by `CAMetalDisplayLink`
/// across native macOS (`AppKit`), Mac Catalyst (`UIKit`), and iOS (`UIKit`).
public struct MetalCanvas: View {
    let renderer: (any MetalDrawing)?
    let preferredFramesPerSecond: Int?

    public init(renderer: (any MetalDrawing)?, preferredFramesPerSecond: Int? = nil) {
        self.renderer = renderer
        self.preferredFramesPerSecond = preferredFramesPerSecond
    }

    public init(renderer: any MetalDrawing, preferredFramesPerSecond: Int? = nil) {
        self.renderer = renderer
        self.preferredFramesPerSecond = preferredFramesPerSecond
    }

    public var body: some View {
        NativeMetalCanvas(renderer: renderer, preferredFramesPerSecond: preferredFramesPerSecond)
    }
}

#if os(macOS)
import AppKit

@MainActor
public final class MetalView: NSView {
    private let driver = DisplayLinkDriver()
    private var surface: CAMetalLayer? { layer as? CAMetalLayer }

    public var isRendering: Bool { driver.isRendering }

    public var preferredFramesPerSecond: Int? {
        didSet {
            driver.preferredFrameRateRangeOverride = preferredFramesPerSecond.map(CAFrameRateRange.targetFPS)
            syncDisplay()
        }
    }

    public var renderer: (any MetalDrawing)? {
        didSet { syncDisplay() }
    }

    public override func makeBackingLayer() -> CALayer { CAMetalLayer() }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didChangeScreenNotification, object: nil)
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            for name in [NSWindow.didChangeScreenNotification, NSWindow.didChangeOcclusionStateNotification] {
                center.addObserver(self, selector: #selector(syncDisplay), name: name, object: window)
            }
        }
        syncDisplay()
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncDisplay()
    }

    public override func layout() {
        super.layout()
        syncDisplay()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncDisplay()
    }

    public override func viewDidHide() {
        super.viewDidHide()
        driver.stop()
    }

    public override func viewDidUnhide() {
        super.viewDidUnhide()
        syncDisplay()
    }

    @objc private func syncDisplay() {
        let active = window != nil
            && !isHiddenOrHasHiddenAncestor
            && (window?.occlusionState.contains(.visible) ?? false)
            && !bounds.isEmpty
        let scale = window?.backingScaleFactor ?? 1.0
        let pixels = active ? convertToBacking(bounds).integral.size : .zero
        driver.sync(
            layer: surface,
            renderer: renderer,
            isActive: active,
            scale: scale,
            pixelSize: pixels
        )
    }

    isolated deinit {
        driver.stop()
    }
}

private struct NativeMetalCanvas: NSViewRepresentable {
    let renderer: (any MetalDrawing)?
    let preferredFramesPerSecond: Int?

    func makeNSView(context: Context) -> MetalView {
        let view = MetalView()
        view.wantsLayer = true
        view.preferredFramesPerSecond = preferredFramesPerSecond
        view.renderer = renderer
        return view
    }

    func updateNSView(_ view: MetalView, context: Context) {
        if view.preferredFramesPerSecond != preferredFramesPerSecond {
            view.preferredFramesPerSecond = preferredFramesPerSecond
        }
        if view.renderer !== renderer {
            view.renderer = renderer
        }
    }

    static func dismantleNSView(_ view: MetalView, coordinator: ()) {
        view.renderer = nil
    }
}
#elseif canImport(UIKit)
import UIKit

@MainActor
public final class MetalView: UIView {
    public override class var layerClass: AnyClass { CAMetalLayer.self }

    private let driver = DisplayLinkDriver()
    private var surface: CAMetalLayer? { layer as? CAMetalLayer }

    public var isRendering: Bool { driver.isRendering }

    public var preferredFramesPerSecond: Int? {
        didSet {
            driver.preferredFrameRateRangeOverride = preferredFramesPerSecond.map(CAFrameRateRange.targetFPS)
            syncDisplay()
        }
    }

    public var renderer: (any MetalDrawing)? {
        didSet { syncDisplay() }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        syncDisplay()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        syncDisplay()
    }

    public override var isHidden: Bool {
        didSet { syncDisplay() }
    }

    private func syncDisplay() {
        let active = window != nil && !isHidden && !bounds.isEmpty
        let scale = window?.traitCollection.displayScale ?? 1.0
        let pixels = active
            ? CGSize(width: ceil(bounds.width * scale), height: ceil(bounds.height * scale))
            : .zero
        driver.sync(
            layer: surface,
            renderer: renderer,
            isActive: active,
            scale: scale,
            pixelSize: pixels
        )
    }

    isolated deinit {
        driver.stop()
    }
}

private struct NativeMetalCanvas: UIViewRepresentable {
    let renderer: (any MetalDrawing)?
    let preferredFramesPerSecond: Int?

    func makeUIView(context: Context) -> MetalView {
        let view = MetalView()
        view.preferredFramesPerSecond = preferredFramesPerSecond
        view.renderer = renderer
        return view
    }

    func updateUIView(_ view: MetalView, context: Context) {
        if view.preferredFramesPerSecond != preferredFramesPerSecond {
            view.preferredFramesPerSecond = preferredFramesPerSecond
        }
        if view.renderer !== renderer {
            view.renderer = renderer
        }
    }

    static func dismantleUIView(_ view: MetalView, coordinator: ()) {
        view.renderer = nil
    }
}
#endif
