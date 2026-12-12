//
//  Canvas.swift
//  MUGE
//
//  Created by Kota on 12/3/25.
//
@preconcurrency import typealias Combine.PassthroughSubject
@preconcurrency import SwiftUI
@preconcurrency import os.log
import simd
@usableFromInline
struct Canvas {
    @usableFromInline let artwork: Artwork
    @usableFromInline
    func makeCoordinator() -> Coordinator {
        try!.init(artwork: artwork)
    }
}
#if canImport(UIKit)
@usableFromInline
final class MTLView: UIView {
    override class var layerClass: AnyClass {
        CAMetalLayer.self
    }
}
@usableFromInline
final class MTLViewController: UIViewController {
    @usableFromInline var link: Optional<CAMetalDisplayLink> = .none
    @usableFromInline var screen: Optional<CAMetalLayer> = .none
    @usableFromInline var pass: PassthroughSubject<(SIMD2<Float64>, any Gesture), Never>?
    @inlinable
    override func loadView() {
        view = MTLView()
    }
    @inlinable
    override func viewDidLoad() {
        super.viewDidLoad()
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(recognise(gesture:))))
        view.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(recognise(gesture:))))
        view.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(recognise(gesture:))))
    }
    @inlinable
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        link?.add(to: .main, forMode: .common)
    }
    @inlinable
    override func viewWillDisappear(_ animated: Bool) {
        link?.remove(from: .main, forMode: .common)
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
            pass?.send((point, TapGesture(count: tap.numberOfTapsRequired)))
        case let press as UILongPressGestureRecognizer:
            guard press.state == .began else {
                return
            }
            pass?.send((point, LongPressGesture(minimumDuration: press.minimumPressDuration)))
        case let pan as UIPanGestureRecognizer:
            switch pan.state {
            case .began:
                pass?.send((point, TapGesture(count: 1)))
                pass?.send((point, ArtworkDragGesture(phase: .began)))
            case .changed:
                pass?.send((point, ArtworkDragGesture(phase: .changed)))
            case .ended:
                pass?.send((point, ArtworkDragGesture(phase: .ended)))
            case .cancelled, .failed:
                pass?.send((point, ArtworkDragGesture(phase: .cancelled)))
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
    func makeUIViewController(context: Context) -> MTLViewController {
        let controller = MTLViewController()
        controller.screen = .some(context.coordinator.screen)
        controller.link = .some(context.coordinator.displaylink)
        controller.pass = .some(context.coordinator.events)
        return controller
    }
    @inlinable
    func updateUIViewController(_ uiViewController: MTLViewController, context: Context) {
        
    }
    @inlinable
    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: MTLViewController, context: Context) -> CGSize? {
        guard case.some(let width) = proposal.width, 0 < width, case.some(let height) = proposal.height, 0 < height else {
            return.none
        }
        context.coordinator.screen.drawableSize = .init(width: width, height: height)
        return.some(context.coordinator.screen.drawableSize)
    }
}
#else
@usableFromInline
final class MTLViewController: NSViewController {
    @usableFromInline var link: CAMetalDisplayLink?
    @usableFromInline var pass: PassthroughSubject<(SIMD2<Float64>, any Gesture), Never>?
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
    override func viewDidAppear() {
        super.viewDidAppear()
        link?.add(to: .main, forMode: .common)
    }
    @inlinable
    override func viewWillDisappear() {
        link?.remove(from: .main, forMode: .common)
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
            pass?.send((point, TapGesture(count: tap.numberOfClicksRequired)))
        case let press as NSPressGestureRecognizer:
            pass?.send((point, LongPressGesture(minimumDuration: press.minimumPressDuration)))
        case is NSPanGestureRecognizer:
            switch gesture.state {
            case .began:
                pass?.send((point, ArtworkDragGesture(phase: .began)))
            case .changed:
                pass?.send((point, ArtworkDragGesture(phase: .changed)))
            case .ended:
                pass?.send((point, ArtworkDragGesture(phase: .ended)))
            case .cancelled, .failed:
                pass?.send((point, ArtworkDragGesture(phase: .cancelled)))
            default:
                break
            }
        case let rot as NSRotationGestureRecognizer:
            pass?.send((point, RotateGesture(minimumAngleDelta: .init(degrees: rot.rotationInDegrees))))
        case let mag as NSMagnificationGestureRecognizer:
            pass?.send((point, MagnifyGesture(minimumScaleDelta: mag.magnification)))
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
    func makeNSViewController(context: Context) -> MTLViewController {
        let controller = MTLViewController()
        controller.view.layer = context.coordinator.screen
        controller.link = .some(context.coordinator.displaylink)
        controller.pass = .some(context.coordinator.events)
        return controller
    }
    @inlinable
    func updateNSViewController(_ nsViewController: MTLViewController, context: Context) {
        
    }
    @inlinable
    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController: MTLViewController, context: Context) -> CGSize? {
        guard case.some(let width) = proposal.width, 0 < width, case.some(let height) = proposal.height, 0 < height else {
            return.none
        }
        context.coordinator.screen.drawableSize = .init(width: width, height: height)
        return.some(context.coordinator.screen.drawableSize)
    }
}
#endif
public func Exhibit(artwork: Artwork) -> some SwiftUI.View {
    Canvas(artwork: artwork)
}
