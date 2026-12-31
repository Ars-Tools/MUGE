//
//  Protocol.swift
//  MUGE
//
//  Created by Kota on 12/3/25.
//
@_exported import Signal
@_exported @preconcurrency import Metal
import typealias Synchronization.Atomic
import func simd.min

@usableFromInline
typealias SignalProtocol = Signal

@frozen
public enum GestureEvent: Sendable, Equatable {
    @frozen
    public enum Phase: Sendable, Equatable {
        case began
        case changed
        case ended
        case cancelled
    }
    case tap(count: Int = 1)
    case longPress(minimumDuration: Double = 0.5)
    case drag(Phase)
    case rotate(degrees: Double)
    case magnify(scale: Double)
}

@frozen
public struct Format: Sendable {
    public let interval: CFTimeInterval
    public let slot: Int
    public let signal: any MTLSharedEvent
    public let output: MTLPixelFormat

    @inlinable
    public init(interval: CFTimeInterval, slot: Int, signal: any MTLSharedEvent, output: MTLPixelFormat) {
        self.interval = interval
        self.slot = slot
        self.signal = signal
        self.output = output
    }
}
@frozen
public struct Cursor: Sendable {
    public let timestamp: CFTimeInterval
    public let slot: Int

    @inlinable
    public init(timestamp: CFTimeInterval, slot: Int) {
        self.timestamp = timestamp
        self.slot = slot
    }
}
public protocol Artwork: Sendable {
    @inlinable
    func callAsFunction(as format: Format, on queue: MTL4CommandQueue, using compiler: MTL4Compiler, with events: some Signal<(SIMD2<Float64>, GestureEvent)>) throws -> @Sendable (Cursor, MTL4CommandBuffer, MTLTexture) -> Void
}
extension Artwork {
    /// Convenience entry point that creates a single transient `MTL4Compiler`, reuses it across
    /// the entire `Artwork` initialization tree, and releases it before returning the render kernel.
    @inlinable
    public func callAsFunction(as format: Format, on queue: MTL4CommandQueue, with events: some Signal<(SIMD2<Float64>, GestureEvent)>) throws -> @Sendable (Cursor, MTL4CommandBuffer, MTLTexture) -> Void {
        let compiler = try queue.device.makeCompiler(descriptor: .init())
        return try callAsFunction(as: format, on: queue, using: compiler, with: events)
    }
}
public enum MTL {}
extension MTL {
    @usableFromInline
    enum Error: Swift.Error {
        case Format
    }
}
extension MTL {
    public protocol Texture: Artwork {
        @inlinable
        func callAsFunction(on queue: MTL4CommandQueue, using compiler: MTL4Compiler, with events: some Signal<(SIMD2<Float64>, GestureEvent)>) throws -> (MTLTextureDescriptor, @Sendable (Cursor, MTL4CommandBuffer) -> MTLTexture)
    }
}
extension MTL.Texture {
    public func callAsFunction(as format: Format, on queue: any MTL4CommandQueue, using compiler: any MTL4Compiler, with events: some Signal<(SIMD2<Float64>, GestureEvent)>) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
        let validOutputs: Set<MTLPixelFormat> = [
            .bgra8Unorm, .bgra8Unorm_srgb,
            .rgba8Unorm, .rgba8Unorm_srgb,
            .rgba16Float,
        ]
        guard validOutputs.contains(format.output) else {
            throw MTL.Error.Format
        }
        let (descriptor, generator) = try callAsFunction(on: queue, using: compiler, with: events)
        let shaderName: String
        switch descriptor.pixelFormat {
        case .bgra8Unorm, .bgra8Unorm_srgb, .rgba8Unorm, .rgba8Unorm_srgb, .rgba16Float, .r8Unorm, .r16Float:
            shaderName = "RGB2RGB"
        case .r32Float:
            shaderName = "R32F2RGB"
        default:
            throw MTL.Error.Format
        }
        let blit = try Blit.Uni(
            with: compiler,
            to: format.output,
            slotCount: format.slot,
            scale: .one,
            name: shaderName
        )
        return { cursor, commandBuffer, target in
            blit.render(
                to: target,
                with: commandBuffer,
                primary: generator(cursor, commandBuffer),
                slot: cursor.slot
            )
        }
    }
}
extension MTL {
    public protocol Article: Artwork {
        func callAsFunction(on queue: MTL4CommandQueue, using compiler: MTL4Compiler, with events: some Signal<(SIMD2<Float64>, GestureEvent)>) throws -> (MTLClearColor, @Sendable (Cursor, MTL4RenderCommandEncoder) -> Void)
    }
}
extension MTL.Article {
    public func callAsFunction(as format: Format, on queue: MTL4CommandQueue, using compiler: MTL4Compiler, with events: some Signal<(SIMD2<Float64>, GestureEvent)>) throws -> @Sendable (Cursor, MTL4CommandBuffer, MTLTexture) -> Void {
        switch try callAsFunction(on: queue, using: compiler, with: events) {
        case (let clear, let color):
            {
                let descriptor = MTL4RenderPassDescriptor()
                descriptor.colorAttachments[0].texture = $2
                descriptor.colorAttachments[0].clearColor = clear
                descriptor.colorAttachments[0].loadAction = .clear
                descriptor.colorAttachments[0].storeAction = .store
                switch $1.makeRenderCommandEncoder(descriptor: descriptor) {
                case.some(let encoder):
                    defer {
                        encoder.endEncoding()
                    }
                    color($0, encoder)
                case.none:
                    assertionFailure()
                }
            }
        }
    }
}
extension MTLClearColor: MTL.Article {
    public func callAsFunction(on queue: MTL4CommandQueue, using compiler: MTL4Compiler, with events: some Signal<(SIMD2<Float64>, GestureEvent)>) throws -> (MTLClearColor, @Sendable (Cursor, MTL4RenderCommandEncoder) -> Void) {
        (self, { cursor, encoder in })
    }
}
