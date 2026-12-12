//
//  Coordinator.swift
//  MUGE
//
//  Created by Kota on 12/3/25.
//
@preconcurrency import SwiftUI
@preconcurrency import Metal
@preconcurrency import typealias Combine.PassthroughSubject
@usableFromInline
final class Coordinator: Sendable {
    @usableFromInline let screen: CAMetalLayer
    @usableFromInline let allocators: Array<MTL4CommandAllocator>
    @usableFromInline let buffer: MTL4CommandBuffer
    @usableFromInline let queue: MTL4CommandQueue
    @usableFromInline let displaylink: CAMetalDisplayLink
    @usableFromInline let signal: MTLSharedEvent
    @usableFromInline let events: PassthroughSubject<(SIMD2<Float64>, any Gesture), Never>
    @usableFromInline let kernel: @Sendable (Cursor, MTL4CommandBuffer, MTLTexture) -> Void
    init(artwork: Artwork, screen `default`: Optional<CAMetalLayer> = .none) throws {
        enum Error: Swift.Error {
            case noDevice
            case noBuffer
        }
        screen = switch `default` {
        case.some(let layer) where !layer.framebufferOnly:
            layer
        case.some,.none:
            .init()
        }
        screen.device = screen.preferredDevice ?? MTLCreateSystemDefaultDevice()
        guard case.some(let device) = screen.device else {
            throw Error.noDevice
        }
        queue = try device.makeMTL4CommandQueue(descriptor: .init())
        queue.addResidencySet(screen.residencySet)
        let displaylink = CAMetalDisplayLink(metalLayer: screen)
        let interval = displaylink.preferredFrameRateRange.preferred.map {
            0 < $0 ? 1 / CFTimeInterval($0) : 0
        } ?? 0
        signal = switch device.makeSharedEvent() {
        case.some(let event):
            event
        case.none:
            throw Error.noBuffer
        }
        events = .init()
        kernel = try artwork(as: .init(interval: interval,
                                       slot: screen.maximumDrawableCount,
                                       signal: signal,
                                       output: screen.pixelFormat),
                             on: queue,
                             with: events)
        buffer = switch device.makeCommandBuffer() {
        case.some(let buffer):
            buffer
        case.none:
            throw Error.noBuffer
        }
        allocators = try repeatElement(MTL4CommandAllocatorDescriptor(), count: screen.maximumDrawableCount).map(device.makeCommandAllocator(descriptor:))
        self.displaylink = displaylink
        self.displaylink.delegate = self
    }
}
extension Coordinator: CAMetalDisplayLinkDelegate {
    @usableFromInline
    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        let frameNumber = UInt64(update.drawable.drawableID) + 1
        let slotCount = UInt64(allocators.count)
        let handle = update.drawable.drawableID % allocators.count
        let cursor = Cursor(timestamp: update.targetPresentationTimestamp, slot: handle)
        if frameNumber > slotCount {
            let remaining = max(0, update.targetTimestamp - CACurrentMediaTime())
            let timeout = UInt64(min(remaining * 1000, Double(UInt64.max)))
            guard signal.wait(untilSignaledValue: frameNumber - slotCount, timeoutMS: timeout) else {
                return
            }
        }
        let allocator = allocators[handle]
        allocator.reset()
        buffer.beginCommandBuffer(allocator: allocator)
        kernel(cursor, buffer, update.drawable.texture)
        buffer.endCommandBuffer()
        //
        queue.waitForDrawable(update.drawable)
        queue.commit([buffer])
        queue.signalEvent(signal, value: frameNumber)
        queue.signalDrawable(update.drawable)
        //
        update.drawable.present()
    }
}
