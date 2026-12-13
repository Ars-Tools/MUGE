import Metal
import QuartzCore
import SwiftUI

public protocol MetalDrawing: AnyObject {
    var device: MTLDevice { get }
    @MainActor func draw(drawable: CAMetalDrawable)
}

public struct MetalCanvas: View {
    let renderer: any MetalDrawing

    public init(renderer: any MetalDrawing) { self.renderer = renderer }
    public var body: some View {
        NativeCanvas(renderer: renderer)
    }
}

@MainActor
private func configure(_ layer: CAMetalLayer, renderer: any MetalDrawing) {
    layer.device = renderer.device
    layer.pixelFormat = .bgra8Unorm
    layer.framebufferOnly = true
    layer.maximumDrawableCount = 3
    layer.isOpaque = true
}

#if os(macOS)
import AppKit
import CoreVideo
import Synchronization

private final class FrameGate: Sendable {
    let scheduled = Atomic(false)
}

@MainActor
public final class MetalView: NSView {
    private var displayLink: CVDisplayLink?
    public var isRendering: Bool { displayLink != nil }
    private var displayID: CGDirectDisplayID?
    private var gate: FrameGate?
    private var surface: CAMetalLayer? { layer as? CAMetalLayer }
    public var renderer: (any MetalDrawing)? {
        didSet {
            if let renderer, let surface { configure(surface, renderer: renderer) }
            syncDisplay()
        }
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

    public override func layout() { super.layout(); syncDisplay() }
    public override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); syncDisplay() }
    public override func viewDidHide() { super.viewDidHide(); stopDisplay() }
    public override func viewDidUnhide() { super.viewDidUnhide(); syncDisplay() }

    @objc private func syncDisplay() {
        guard let window, let surface, let renderer, !isHiddenOrHasHiddenAncestor,
              window.occlusionState.contains(.visible), !bounds.isEmpty,
              let screenID = window.screen?.cgDirectDisplayID else {
            stopDisplay()
            return
        }
        if surface.device == nil { configure(surface, renderer: renderer) }
        surface.contentsScale = window.backingScaleFactor
        let pixels = convertToBacking(bounds).integral.size
        if surface.drawableSize != pixels { surface.drawableSize = pixels }
        guard screenID != displayID else { return }
        stopDisplay()
        var link: CVDisplayLink?
        guard CVDisplayLinkCreateWithCGDisplay(screenID, &link) == kCVReturnSuccess, let link else { return }
        let gate = FrameGate()
        guard CVDisplayLinkSetOutputHandler(link, { @Sendable [weak self] _, _, _, _, _ in
            guard !gate.scheduled.exchange(true, ordering: .relaxed) else { return kCVReturnSuccess }
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated {
                    gate.scheduled.store(false, ordering: .relaxed)
                    guard let self, self.gate === gate, let renderer = self.renderer,
                          let drawable = self.surface?.nextDrawable() else { return }
                    renderer.draw(drawable: drawable)
                }
            }
            return kCVReturnSuccess
        }) == kCVReturnSuccess, CVDisplayLinkStart(link) == kCVReturnSuccess else { return }
        displayLink = link
        displayID = screenID
        self.gate = gate
    }

    private func stopDisplay() {
        if let displayLink { CVDisplayLinkStop(displayLink) }
        displayLink = nil
        displayID = nil
        gate = nil
    }

    isolated deinit { stopDisplay() }
}

private struct NativeCanvas: NSViewRepresentable {
    let renderer: any MetalDrawing
    func makeNSView(context: Context) -> MetalView {
        let view = MetalView()
        view.wantsLayer = true
        view.renderer = renderer
        return view
    }
    func updateNSView(_ view: MetalView, context: Context) {
        if view.renderer !== renderer { view.renderer = renderer }
    }
    static func dismantleNSView(_ view: MetalView, coordinator: ()) { view.renderer = nil }
}
#else
import UIKit

public final class MetalView: UIView, @preconcurrency CAMetalDisplayLinkDelegate {
    public override class var layerClass: AnyClass { CAMetalLayer.self }
    private var link: CAMetalDisplayLink?
    public var renderer: (any MetalDrawing)? {
        didSet { syncDisplay() }
    }
    public override func didMoveToWindow() { super.didMoveToWindow(); syncDisplay() }
    public override func layoutSubviews() { super.layoutSubviews(); syncDisplay() }
    public override var isHidden: Bool { didSet { syncDisplay() } }

    private func syncDisplay() {
        guard let window, let renderer, let surface = layer as? CAMetalLayer,
              !isHidden, !bounds.isEmpty else {
            link?.invalidate()
            link = nil
            return
        }
        let scale = window.traitCollection.displayScale
        surface.contentsScale = scale
        let pixels = CGSize(width: ceil(bounds.width * scale), height: ceil(bounds.height * scale))
        if surface.drawableSize != pixels { surface.drawableSize = pixels }
        guard link == nil || surface.device !== renderer.device else { return }
        link?.invalidate()
        configure(surface, renderer: renderer)
        let displayLink = CAMetalDisplayLink(metalLayer: surface)
        displayLink.delegate = self
        displayLink.add(to: .main, forMode: .common)
        link = displayLink
    }

    public func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        renderer?.draw(drawable: update.drawable)
    }
}

private struct NativeCanvas: UIViewRepresentable {
    let renderer: any MetalDrawing
    func makeUIView(context: Context) -> MetalView {
        let view = MetalView()
        view.renderer = renderer
        return view
    }
    func updateUIView(_ view: MetalView, context: Context) {
        if view.renderer !== renderer { view.renderer = renderer }
    }
    static func dismantleUIView(_ view: MetalView, coordinator: ()) { view.renderer = nil }
}
#endif
