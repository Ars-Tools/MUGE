//
//  Canvas.swift
//  MUGE
//
//  Created by Kota on 12/3/25.
//
import Signal
@preconcurrency import SwiftUI
@preconcurrency import os.log
import Viewport
import simd
@usableFromInline
struct Canvas<Link: DisplayLink> {
    @usableFromInline let artwork: Artwork
    @usableFromInline
    func makeCoordinator() -> Coordinator<Link> {
        try! .init(artwork: artwork, linkType: Link.self)
    }
}
#if canImport(UIKit)
@usableFromInline
final class MTLViewController<Link: DisplayLink>: UIViewController {
    @usableFromInline var link: Optional<Link> = .none
    @usableFromInline var screen: Optional<CAMetalLayer> = .none
    @usableFromInline var pass: Relay<(SIMD2<Float64>, GestureEvent)>?
    @inlinable
    override func viewDidLoad() {
        super.viewDidLoad()
        if let screen {
            view.layer.addSublayer(screen)
        }
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(recognise(gesture:))))
        view.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(recognise(gesture:))))
        view.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(recognise(gesture:))))
    }
    @inlinable
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let screen {
            let scale = max(view.window?.traitCollection.displayScale ?? view.traitCollection.displayScale, 1.0)
            screen.frame = view.bounds
            screen.contentsScale = scale
            screen.drawableSize = CGSize(
                width: ceil(view.bounds.width * scale),
                height: ceil(view.bounds.height * scale)
            )
        }
    }
    @inlinable
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        link?.isPaused = false
    }
    @inlinable
    override func viewWillDisappear(_ animated: Bool) {
        link?.isPaused = true
        super.viewWillDisappear(animated)
    }
    @inlinable
    @objc
    func recognise(gesture: UIGestureRecognizer) {
        guard let view = gesture.view else {
            return
        }
        let point = normalised(gesture.location(in: view), in: view.bounds.size)
        switch gesture {
        case let tap as UITapGestureRecognizer:
            guard tap.state == .ended else {
                return
            }
            pass?.send((point, .tap(count: tap.numberOfTapsRequired)))
        case let press as UILongPressGestureRecognizer:
            guard press.state == .began else {
                return
            }
            pass?.send((point, .longPress(minimumDuration: press.minimumPressDuration)))
        case let pan as UIPanGestureRecognizer:
            switch pan.state {
            case .began:
                pass?.send((point, .tap(count: 1)))
                pass?.send((point, .drag(.began)))
            case .changed:
                pass?.send((point, .drag(.changed)))
            case .ended:
                pass?.send((point, .drag(.ended)))
            case .cancelled, .failed:
                pass?.send((point, .drag(.cancelled)))
            default:
                break
            }
        default:
            break
        }
    }
    @inlinable
    func normalised(_ point: CGPoint, in size: CGSize) -> SIMD2<Float64> {
        guard 0 < size.width, 0 < size.height else {
            return .zero
        }
        return .init(Float64(point.x / size.width), Float64(1 - point.y / size.height))
    }
}
extension Canvas: UIViewControllerRepresentable {
    @usableFromInline
    func makeUIViewController(context: Context) -> MTLViewController<Link> {
        let controller = MTLViewController<Link>()
        controller.screen = .some(context.coordinator.screen)
        controller.link = .some(context.coordinator.displaylink)
        controller.pass = .some(context.coordinator.events)
        return controller
    }
    @inlinable
    func updateUIViewController(_ uiViewController: MTLViewController<Link>, context: Context) {
    }
    @inlinable
    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: MTLViewController<Link>, context: Context) -> CGSize? {
        guard case .some(let width) = proposal.width, 0 < width, case .some(let height) = proposal.height, 0 < height else {
            return .none
        }
        return CGSize(width: width, height: height)
    }
}
#else
@usableFromInline
final class MTLViewController<Link: DisplayLink>: NSViewController {
    @usableFromInline var link: Link?
    @usableFromInline var pass: Relay<(SIMD2<Float64>, GestureEvent)>?
    @inlinable
    override func viewDidLoad() {
        super.viewDidLoad()
        view.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(recognise(gesture:))))
        view.addGestureRecognizer(NSPressGestureRecognizer(target: self, action: #selector(recognise(gesture:))))
        view.addGestureRecognizer(NSPanGestureRecognizer(target: self, action: #selector(recognise(gesture:))))
        view.addGestureRecognizer(NSRotationGestureRecognizer(target: self, action: #selector(recognise(gesture:))))
        view.addGestureRecognizer(NSMagnificationGestureRecognizer(target: self, action: #selector(recognise(gesture:))))
    }
    @inlinable
    override func viewDidLayout() {
        super.viewDidLayout()
        if let screen = view.layer as? CAMetalLayer {
            let scale = max(view.window?.backingScaleFactor ?? 1.0, 1.0)
            let pixels = view.convertToBacking(view.bounds).integral.size
            screen.contentsScale = scale
            if pixels.width > 0 && pixels.height > 0 {
                screen.drawableSize = pixels
            }
        }
    }
    @inlinable
    override func viewDidAppear() {
        super.viewDidAppear()
        link?.isPaused = false
    }
    @inlinable
    override func viewWillDisappear() {
        link?.isPaused = true
        super.viewWillDisappear()
    }
    @inlinable
    @objc
    func recognise(gesture: NSGestureRecognizer) {
        guard let view = gesture.view else {
            return
        }
        let point = normalised(gesture.location(in: view), in: view)
        switch gesture {
        case let tap as NSClickGestureRecognizer:
            pass?.send((point, .tap(count: tap.numberOfClicksRequired)))
        case let press as NSPressGestureRecognizer:
            pass?.send((point, .longPress(minimumDuration: press.minimumPressDuration)))
        case is NSPanGestureRecognizer:
            switch gesture.state {
            case .began:
                pass?.send((point, .drag(.began)))
            case .changed:
                pass?.send((point, .drag(.changed)))
            case .ended:
                pass?.send((point, .drag(.ended)))
            case .cancelled, .failed:
                pass?.send((point, .drag(.cancelled)))
            default:
                break
            }
        case let rot as NSRotationGestureRecognizer:
            pass?.send((point, .rotate(degrees: rot.rotationInDegrees)))
        case let mag as NSMagnificationGestureRecognizer:
            pass?.send((point, .magnify(scale: mag.magnification)))
        default:
            break
        }
    }
    @inlinable
    func normalised(_ point: CGPoint, in view: NSView) -> SIMD2<Float64> {
        guard 0 < view.bounds.width, 0 < view.bounds.height else {
            return .zero
        }
        let y = view.isFlipped ? view.bounds.height - point.y : point.y
        return .init(Float64(point.x / view.bounds.width), Float64(y / view.bounds.height))
    }
}
extension Canvas: NSViewControllerRepresentable {
    @inlinable
    func makeNSViewController(context: Context) -> MTLViewController<Link> {
        let controller = MTLViewController<Link>()
        controller.view.wantsLayer = true
        controller.view.layer = context.coordinator.screen
        controller.link = .some(context.coordinator.displaylink)
        controller.pass = .some(context.coordinator.events)
        return controller
    }
    @inlinable
    func updateNSViewController(_ nsViewController: MTLViewController<Link>, context: Context) {
    }
    @inlinable
    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController: MTLViewController<Link>, context: Context) -> CGSize? {
        guard case .some(let width) = proposal.width, 0 < width, case .some(let height) = proposal.height, 0 < height else {
            return .none
        }
        return CGSize(width: width, height: height)
    }
}
#endif
public func Exhibit(artwork: Artwork) -> some SwiftUI.View {
    Canvas<MetalDisplayLink>(artwork: artwork)
}
public func Exhibit<Link: DisplayLink>(artwork: Artwork, link: Link.Type) -> some SwiftUI.View {
    Canvas<Link>(artwork: artwork)
}
