import CoreGraphics
import Foundation
import Metal
import QuartzCore
import SwiftUI

/// Stateless helpers for headless offscreen texture allocation and `CGImage` readback.
public enum MetalOffscreen {
    public static func makeTexture(
        device: any MTLDevice,
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat = .bgra8Unorm
    ) -> (any MTLTexture)? {
        let w = max(1, width)
        let h = max(1, height)
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: w,
            height: h,
            mipmapped: false
        )
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        return device.makeTexture(descriptor: desc)
    }

    public static func makeCGImage(from texture: any MTLTexture) -> CGImage? {
        let width = texture.width
        let height = texture.height
        guard width > 0, height > 0, texture.storageMode != .private else { return nil }
        let bitmapInfo: UInt32
        switch texture.pixelFormat {
        case .bgra8Unorm, .bgra8Unorm_srgb:
            bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        case .rgba8Unorm, .rgba8Unorm_srgb:
            bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        default:
            return nil
        }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(
            &pixels,
            bytesPerRow: width * 4,
            from: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0
        )
        let colorSpace = CGColorSpaceCreateDeviceRGB()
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

@MainActor
public func configureDefaultMetalLayer(_ layer: CAMetalLayer, device: any MTLDevice, maximumDrawableCount: Int = 3) {
    layer.device = device
    layer.pixelFormat = .bgra8Unorm
    layer.framebufferOnly = true
    layer.maximumDrawableCount = max(2, min(3, maximumDrawableCount))
    layer.isOpaque = true
}

// MARK: - Generic DisplayLink Surface Coordinator

@MainActor
private final class SurfaceCoordinator<Link: DisplayLink> {
    final class CallbackBox: @unchecked Sendable {
        var handler: (@Sendable (DisplayFrame) -> Void)?
    }

    private(set) var displayLink: Link?
    private weak var boundLayer: CAMetalLayer?
    private var activeSchedule: DisplayLinkSchedule = .main
    let box = CallbackBox()

    var isRendering: Bool {
        guard let displayLink else { return false }
        return !displayLink.isPaused
    }

    func sync(
        layer: CAMetalLayer?,
        device: (any MTLDevice)?,
        schedule: DisplayLinkSchedule,
        preferredFrameRateRange: CAFrameRateRange,
        configure: (@MainActor (CAMetalLayer) -> Void)?,
        handler: (@Sendable (DisplayFrame) -> Void)?,
        isActive: Bool,
        scale: CGFloat,
        pixelSize: CGSize
    ) {
        box.handler = handler
        guard isActive,
              let layer,
              let device,
              handler != nil,
              pixelSize.width > 0,
              pixelSize.height > 0 else {
            stop()
            return
        }

        let deviceChanged = layer.device !== device
        if deviceChanged {
            configureDefaultMetalLayer(layer, device: device)
        }
        if let configure {
            configure(layer)
            if layer.device == nil {
                layer.device = device
            }
        }
        if layer.contentsScale != scale {
            layer.contentsScale = scale
        }
        if layer.drawableSize != pixelSize {
            layer.drawableSize = pixelSize
        }

        if !deviceChanged, let existing = displayLink, boundLayer === layer, activeSchedule == schedule {
            if existing.preferredFrameRateRange != preferredFrameRateRange {
                existing.preferredFrameRateRange = preferredFrameRateRange
            }
            if existing.isPaused {
                existing.isPaused = false
            }
            return
        }

        stop()
        configureDefaultMetalLayer(layer, device: device)
        if let configure {
            configure(layer)
            if layer.device == nil {
                layer.device = device
            }
        }
        layer.contentsScale = scale
        layer.drawableSize = pixelSize

        let callbackBox = box
        guard let created = try? Link(
            layer: layer,
            preferredFrameRateRange: preferredFrameRateRange,
            schedule: schedule,
            handler: { frame in
                callbackBox.handler?(frame)
            }
        ) else {
            return
        }
        displayLink = created
        boundLayer = layer
        activeSchedule = schedule
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        boundLayer = nil
    }
}

// MARK: - Cross-Platform SwiftUI MetalCanvas (`Link: DisplayLink` Statically Specialized)

/// Minimal SwiftUI `CAMetalLayer` host generic over `Link: DisplayLink` (defaults to `MetalDisplayLink`).
public struct MetalCanvas<Link: DisplayLink>: View {
    public let device: (any MTLDevice)?
    public let schedule: DisplayLinkSchedule
    public let preferredFrameRateRange: CAFrameRateRange
    public let configure: (@MainActor (CAMetalLayer) -> Void)?
    public let handler: (@Sendable (DisplayFrame) -> Void)?
    public let onDisplayLinkChange: (@MainActor (Link?) -> Void)?

    /// Primary `@MainActor` initializer (`schedule == .main`).
    public init(
        device: (any MTLDevice)?,
        linkType: Link.Type,
        preferredFramesPerSecond: Int? = nil,
        configure: (@MainActor (CAMetalLayer) -> Void)? = nil,
        onDisplayLinkChange: (@MainActor (Link?) -> Void)? = nil,
        draw: @escaping @MainActor (DisplayFrame) -> Void
    ) {
        self.device = device
        self.schedule = .main
        self.preferredFrameRateRange = preferredFramesPerSecond.map(CAFrameRateRange.targetFPS) ?? .default
        self.configure = configure
        self.onDisplayLinkChange = onDisplayLinkChange
        self.handler = { frame in
            MainActor.assumeIsolated {
                draw(frame)
            }
        }
    }

    /// Explicit schedule initializer supporting `.dedicated` off-main-thread rendering.
    public init(
        device: (any MTLDevice)?,
        linkType: Link.Type,
        schedule: DisplayLinkSchedule,
        preferredFrameRateRange: CAFrameRateRange = .default,
        configure: (@MainActor (CAMetalLayer) -> Void)? = nil,
        onDisplayLinkChange: (@MainActor (Link?) -> Void)? = nil,
        handler: @escaping @Sendable (DisplayFrame) -> Void
    ) {
        self.device = device
        self.schedule = schedule
        self.preferredFrameRateRange = preferredFrameRateRange
        self.configure = configure
        self.onDisplayLinkChange = onDisplayLinkChange
        self.handler = handler
    }

    public var body: some View {
        NativeMetalCanvas<Link>(
            device: device,
            schedule: schedule,
            preferredFrameRateRange: preferredFrameRateRange,
            configure: configure,
            handler: handler,
            onDisplayLinkChange: onDisplayLinkChange
        )
    }
}

extension MetalCanvas where Link == MetalDisplayLink {
    public init(
        device: (any MTLDevice)?,
        preferredFramesPerSecond: Int? = nil,
        configure: (@MainActor (CAMetalLayer) -> Void)? = nil,
        onDisplayLinkChange: (@MainActor (MetalDisplayLink?) -> Void)? = nil,
        draw: @escaping @MainActor (DisplayFrame) -> Void
    ) {
        self.init(
            device: device,
            linkType: MetalDisplayLink.self,
            preferredFramesPerSecond: preferredFramesPerSecond,
            configure: configure,
            onDisplayLinkChange: onDisplayLinkChange,
            draw: draw
        )
    }

    public init(
        device: (any MTLDevice)?,
        schedule: DisplayLinkSchedule,
        preferredFrameRateRange: CAFrameRateRange = .default,
        configure: (@MainActor (CAMetalLayer) -> Void)? = nil,
        onDisplayLinkChange: (@MainActor (MetalDisplayLink?) -> Void)? = nil,
        handler: @escaping @Sendable (DisplayFrame) -> Void
    ) {
        self.init(
            device: device,
            linkType: MetalDisplayLink.self,
            schedule: schedule,
            preferredFrameRateRange: preferredFrameRateRange,
            configure: configure,
            onDisplayLinkChange: onDisplayLinkChange,
            handler: handler
        )
    }
}

#if os(macOS)
import AppKit

@MainActor
public final class MetalView<Link: DisplayLink>: NSView {
    private let coordinator = SurfaceCoordinator<Link>()
    private var windowObservers: [any NSObjectProtocol] = []
    private var surface: CAMetalLayer? { layer as? CAMetalLayer }

    /// Active `DisplayLink` (`SynchroniseSource`) for external clock queries (`time`, `base`, `rate`, `sign`).
    public var displayLink: Link? { coordinator.displayLink }
    public var isRendering: Bool { coordinator.isRendering }

    public var device: (any MTLDevice)? {
        didSet { syncDisplay() }
    }

    public var schedule: DisplayLinkSchedule = .main {
        didSet { syncDisplay() }
    }

    public var preferredFrameRateRange: CAFrameRateRange = .default {
        didSet { syncDisplay() }
    }

    public var preferredFramesPerSecond: Int? {
        didSet {
            preferredFrameRateRange = preferredFramesPerSecond.map(CAFrameRateRange.targetFPS) ?? .default
        }
    }

    public var configure: (@MainActor (CAMetalLayer) -> Void)? {
        didSet { syncDisplay() }
    }

    public var handler: (@Sendable (DisplayFrame) -> Void)? {
        didSet { syncDisplay() }
    }

    public var onDisplayLinkChange: (@MainActor (Link?) -> Void)?

    public init(frame frameRect: NSRect = .zero, linkType: Link.Type) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Convenience setter for `@MainActor` frame handlers (`schedule = .main`).
    public func setMainHandler(device: any MTLDevice, draw: @escaping @MainActor (DisplayFrame) -> Void) {
        self.device = device
        self.schedule = .main
        self.handler = { frame in
            MainActor.assumeIsolated {
                draw(frame)
            }
        }
    }

    public override func makeBackingLayer() -> CALayer { CAMetalLayer() }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        for token in windowObservers {
            center.removeObserver(token)
        }
        windowObservers.removeAll()
        if let window {
            for name in [NSWindow.didChangeScreenNotification, NSWindow.didChangeOcclusionStateNotification] {
                let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.syncDisplay()
                    }
                }
                windowObservers.append(token)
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
        stopDisplay()
    }

    public override func viewDidUnhide() {
        super.viewDidUnhide()
        syncDisplay()
    }

    private func stopDisplay() {
        let hadLink = coordinator.displayLink != nil
        coordinator.stop()
        if hadLink {
            onDisplayLinkChange?(nil)
        }
    }

    private func syncDisplay() {
        let previousLink = coordinator.displayLink
        let active = window != nil
            && !isHiddenOrHasHiddenAncestor
            && (window?.occlusionState.contains(.visible) ?? false)
            && !bounds.isEmpty
        let scale = window?.backingScaleFactor ?? 1.0
        let pixels = active ? convertToBacking(bounds).integral.size : .zero
        coordinator.sync(
            layer: surface,
            device: device,
            schedule: schedule,
            preferredFrameRateRange: preferredFrameRateRange,
            configure: configure,
            handler: handler,
            isActive: active,
            scale: scale,
            pixelSize: pixels
        )
        if let screenID = window?.screen?.cgDirectDisplayID,
           let cvLink = coordinator.displayLink as? CoreVideoDisplayLink {
            cvLink.updateDisplay(screenID)
        }
        if coordinator.displayLink !== previousLink {
            onDisplayLinkChange?(coordinator.displayLink)
        }
    }

    isolated deinit {
        let center = NotificationCenter.default
        for token in windowObservers {
            center.removeObserver(token)
        }
        coordinator.stop()
    }
}

extension MetalView where Link == MetalDisplayLink {
    public convenience init(frame frameRect: NSRect = .zero) {
        self.init(frame: frameRect, linkType: MetalDisplayLink.self)
    }
}

private struct NativeMetalCanvas<Link: DisplayLink>: NSViewRepresentable {
    let device: (any MTLDevice)?
    let schedule: DisplayLinkSchedule
    let preferredFrameRateRange: CAFrameRateRange
    let configure: (@MainActor (CAMetalLayer) -> Void)?
    let handler: (@Sendable (DisplayFrame) -> Void)?
    let onDisplayLinkChange: (@MainActor (Link?) -> Void)?

    func makeNSView(context: Context) -> MetalView<Link> {
        let view = MetalView<Link>(frame: .zero, linkType: Link.self)
        view.onDisplayLinkChange = onDisplayLinkChange
        view.configure = configure
        view.schedule = schedule
        view.preferredFrameRateRange = preferredFrameRateRange
        view.device = device
        view.handler = handler
        return view
    }

    func updateNSView(_ view: MetalView<Link>, context: Context) {
        view.onDisplayLinkChange = onDisplayLinkChange
        view.configure = configure
        if view.schedule != schedule {
            view.schedule = schedule
        }
        if view.preferredFrameRateRange != preferredFrameRateRange {
            view.preferredFrameRateRange = preferredFrameRateRange
        }
        if view.device !== device {
            view.device = device
        }
        view.handler = handler
    }

    static func dismantleNSView(_ view: MetalView<Link>, coordinator: ()) {
        view.handler = nil
        view.device = nil
    }
}
#elseif canImport(UIKit)
import UIKit

@MainActor
public class MetalLayerHostView: UIView {
    public override class var layerClass: AnyClass { CAMetalLayer.self }
}

@MainActor
public final class MetalView<Link: DisplayLink>: MetalLayerHostView {
    private let coordinator = SurfaceCoordinator<Link>()
    private var lifecycleObservers: [any NSObjectProtocol] = []
    private var isForeground: Bool = true
    private var surface: CAMetalLayer? { layer as? CAMetalLayer }

    /// Active `DisplayLink` (`SynchroniseSource`) for external clock queries (`time`, `base`, `rate`, `sign`).
    public var displayLink: Link? { coordinator.displayLink }
    public var isRendering: Bool { coordinator.isRendering }

    public var device: (any MTLDevice)? {
        didSet { syncDisplay() }
    }

    public var schedule: DisplayLinkSchedule = .main {
        didSet { syncDisplay() }
    }

    public var preferredFrameRateRange: CAFrameRateRange = .default {
        didSet { syncDisplay() }
    }

    public var preferredFramesPerSecond: Int? {
        didSet {
            preferredFrameRateRange = preferredFramesPerSecond.map(CAFrameRateRange.targetFPS) ?? .default
        }
    }

    public var configure: (@MainActor (CAMetalLayer) -> Void)? {
        didSet { syncDisplay() }
    }

    public var handler: (@Sendable (DisplayFrame) -> Void)? {
        didSet { syncDisplay() }
    }

    public var onDisplayLinkChange: (@MainActor (Link?) -> Void)?

    public init(frame frameRect: CGRect = .zero, linkType: Link.Type) {
        super.init(frame: frameRect)
        _ = registerForTraitChanges([UITraitDisplayScale.self]) { (self: Self, _) in
            self.syncDisplay()
        }
        let center = NotificationCenter.default
        let bgNames: [Notification.Name] = [
            UIScene.didEnterBackgroundNotification,
            UIApplication.didEnterBackgroundNotification,
        ]
        let fgNames: [Notification.Name] = [
            UIScene.willEnterForegroundNotification,
            UIApplication.willEnterForegroundNotification,
        ]
        for name in bgNames {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let notifiedScene = note.object as? UIScene
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let notifiedScene, let myScene = self.window?.windowScene, notifiedScene !== myScene {
                        return
                    }
                    self.isForeground = false
                    self.stopDisplay()
                }
            }
            lifecycleObservers.append(token)
        }
        for name in fgNames {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let notifiedScene = note.object as? UIScene
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let notifiedScene, let myScene = self.window?.windowScene, notifiedScene !== myScene {
                        return
                    }
                    self.isForeground = true
                    self.syncDisplay()
                }
            }
            lifecycleObservers.append(token)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func setMainHandler(device: any MTLDevice, draw: @escaping @MainActor (DisplayFrame) -> Void) {
        self.device = device
        self.schedule = .main
        self.handler = { frame in
            MainActor.assumeIsolated {
                draw(frame)
            }
        }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if let state = window?.windowScene?.activationState {
            isForeground = (state == .foregroundActive || state == .foregroundInactive)
        }
        syncDisplay()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        syncDisplay()
    }

    public override var isHidden: Bool {
        didSet { syncDisplay() }
    }

    private func stopDisplay() {
        let hadLink = coordinator.displayLink != nil
        coordinator.stop()
        if hadLink {
            onDisplayLinkChange?(nil)
        }
    }

    private func syncDisplay() {
        let previousLink = coordinator.displayLink
        let active = isForeground && window != nil && !isHidden && !bounds.isEmpty
        let scale = window?.traitCollection.displayScale ?? traitCollection.displayScale
        let effectiveScale = scale > 0 ? scale : 1.0
        let pixels = active
            ? CGSize(width: ceil(bounds.width * effectiveScale), height: ceil(bounds.height * effectiveScale))
            : .zero
        coordinator.sync(
            layer: surface,
            device: device,
            schedule: schedule,
            preferredFrameRateRange: preferredFrameRateRange,
            configure: configure,
            handler: handler,
            isActive: active,
            scale: effectiveScale,
            pixelSize: pixels
        )
        if coordinator.displayLink !== previousLink {
            onDisplayLinkChange?(coordinator.displayLink)
        }
    }

    isolated deinit {
        let center = NotificationCenter.default
        for token in lifecycleObservers {
            center.removeObserver(token)
        }
        coordinator.stop()
    }
}

extension MetalView where Link == MetalDisplayLink {
    public convenience init(frame frameRect: CGRect = .zero) {
        self.init(frame: frameRect, linkType: MetalDisplayLink.self)
    }
}

private struct NativeMetalCanvas<Link: DisplayLink>: UIViewRepresentable {
    let device: (any MTLDevice)?
    let schedule: DisplayLinkSchedule
    let preferredFrameRateRange: CAFrameRateRange
    let configure: (@MainActor (CAMetalLayer) -> Void)?
    let handler: (@Sendable (DisplayFrame) -> Void)?
    let onDisplayLinkChange: (@MainActor (Link?) -> Void)?

    func makeUIView(context: Context) -> MetalView<Link> {
        let view = MetalView<Link>(frame: .zero, linkType: Link.self)
        view.onDisplayLinkChange = onDisplayLinkChange
        view.configure = configure
        view.schedule = schedule
        view.preferredFrameRateRange = preferredFrameRateRange
        view.device = device
        view.handler = handler
        return view
    }

    func updateUIView(_ view: MetalView<Link>, context: Context) {
        view.onDisplayLinkChange = onDisplayLinkChange
        view.configure = configure
        if view.schedule != schedule {
            view.schedule = schedule
        }
        if view.preferredFrameRateRange != preferredFrameRateRange {
            view.preferredFrameRateRange = preferredFrameRateRange
        }
        if view.device !== device {
            view.device = device
        }
        view.handler = handler
    }

    static func dismantleUIView(_ view: MetalView<Link>, coordinator: ()) {
        view.handler = nil
        view.device = nil
    }
}
#endif
