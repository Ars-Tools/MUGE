//
//  Coordinator.swift
//  MUGE
//
//  Created by Kota on 12/3/25.
//
@preconcurrency import SwiftUI
@preconcurrency import Metal
import Signal
import Synchronization
import Viewport

@usableFromInline
enum CoordinatorError: Swift.Error {
    case noDevice
    case noBuffer
}

@usableFromInline
final class Coordinator<Link: DisplayLink>: @unchecked Sendable {
    @usableFromInline let screen: CAMetalLayer
    @usableFromInline let queue: any MTL4CommandQueue
    @usableFromInline let displaylink: Link
    @usableFromInline let gate: InFlightGate
    @usableFromInline var signal: any MTLSharedEvent { gate.event }
    @usableFromInline let events: Relay<(SIMD2<Float64>, GestureEvent)>

    init(
        artwork: Artwork,
        linkType: Link.Type = Link.self,
        screen `default`: Optional<CAMetalLayer> = .none,
        compiler providedCompiler: (any MTL4Compiler)? = nil
    ) throws {
        let targetScreen: CAMetalLayer = switch `default` {
        case .some(let layer) where !layer.framebufferOnly:
            layer
        case .some, .none:
            .init()
        }
        targetScreen.framebufferOnly = false
        targetScreen.device = targetScreen.preferredDevice ?? MTLCreateSystemDefaultDevice()
        guard let device = targetScreen.device,
              let sharedQueue = Metal4Context.commandQueue(for: device) else {
            throw CoordinatorError.noDevice
        }
        let slotCount = max(1, targetScreen.maximumDrawableCount)
        guard let inFlightGate = InFlightGate(device: device, capacity: slotCount),
              let cmdBuffer = device.makeCommandBuffer() else {
            throw CoordinatorError.noBuffer
        }
        let cmdAllocators = try repeatElement(MTL4CommandAllocatorDescriptor(), count: slotCount)
            .map(device.makeCommandAllocator(descriptor:))

        let preferredFPS = CAFrameRateRange.default.preferred
        let interval: CFTimeInterval = (preferredFPS != nil && preferredFPS! > 0)
            ? (1.0 / CFTimeInterval(preferredFPS!))
            : (1.0 / 60.0)
        let relay = Relay<(SIMD2<Float64>, GestureEvent)>()
        let renderKernel: @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void
        if let providedCompiler {
            renderKernel = try artwork(
                as: .init(
                    interval: interval,
                    slot: slotCount,
                    signal: inFlightGate.event,
                    output: targetScreen.pixelFormat
                ),
                on: sharedQueue,
                using: providedCompiler,
                with: relay
            )
        } else {
            let compilerDesc = MTL4CompilerDescriptor()
            compilerDesc.label = "MUGE.Artwork.Coordinator"
            renderKernel = try Metal4Context.withCompiler(for: device, descriptor: compilerDesc) { compiler in
                try artwork(
                    as: .init(
                        interval: interval,
                        slot: slotCount,
                        signal: inFlightGate.event,
                        output: targetScreen.pixelFormat
                    ),
                    on: sharedQueue,
                    using: compiler,
                    with: relay
                )
            }
        }

        let encodeLock = Mutex<Void>(())
        nonisolated(unsafe) let commandBuffer = cmdBuffer
        nonisolated(unsafe) let allocators = cmdAllocators
        let link = try linkType.init(
            layer: targetScreen,
            preferredFrameRateRange: .default,
            schedule: .main
        ) { frame in
            let drawable = frame.drawable
            let committed = encodeLock.withLock { _ -> Bool in
                guard let ticket = inFlightGate.acquire(until: frame.deadline) else { return false }
                let handle = Int((ticket - 1) % UInt64(slotCount))
                let presentationSeconds = frame.presentation.isNumeric ? frame.presentation.seconds : 0
                let cursor = Cursor(timestamp: presentationSeconds, slot: handle)

                let allocator = allocators[handle]
                allocator.reset()
                commandBuffer.beginCommandBuffer(allocator: allocator)
                commandBuffer.useResidencySet(drawable.layer.residencySet)
                renderKernel(cursor, commandBuffer, drawable.texture)
                commandBuffer.endCommandBuffer()

                Metal4Context.withCommandQueue(for: device) { q in
                    q.waitForDrawable(drawable)
                    q.commit([commandBuffer])
                    inFlightGate.signal(q, ticket: ticket)
                    q.signalDrawable(drawable)
                }
                return true
            }
            if committed {
                drawable.present()
            }
        }
        link.isPaused = true

        self.screen = targetScreen
        self.queue = sharedQueue
        self.gate = inFlightGate
        self.events = relay
        self.displaylink = link
    }

    deinit {
        displaylink.invalidate()
    }
}
