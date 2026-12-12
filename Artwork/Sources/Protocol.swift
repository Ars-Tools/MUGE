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
    public let signal: MTLSharedEvent
    public let output: MTLPixelFormat
}
@frozen
public struct Cursor: Sendable {
    public let timestamp: CFTimeInterval
    public let slot: Int
}
public protocol Artwork: Sendable {
    @inlinable
    func callAsFunction(as format: Format, on queue: MTL4CommandQueue, with events: some Signal<(SIMD2<Float64>, GestureEvent)>) throws -> @Sendable (Cursor, MTL4CommandBuffer, MTLTexture) -> Void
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
        func callAsFunction(on queue: MTL4CommandQueue, with events: some Signal<(SIMD2<Float64>, GestureEvent)>) throws -> (MTLTextureDescriptor, @Sendable (Cursor, MTL4CommandBuffer) -> MTLTexture)
    }
}
extension MTL.Texture {
    public func callAsFunction(as format: Format, on queue: any MTL4CommandQueue, with events: some Signal<(SIMD2<Float64>, GestureEvent)>) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
        switch try callAsFunction(on: queue, with: events) {
        case
            (let descriptor, let generator) where [format.output, descriptor.pixelFormat].allSatisfy([MTLPixelFormat.bgra8Unorm, MTLPixelFormat.bgra8Unorm_srgb].contains),
            (let descriptor, let generator) where [format.output, descriptor.pixelFormat].allSatisfy([MTLPixelFormat.rgba8Unorm, MTLPixelFormat.rgba8Unorm_srgb].contains):
            let w = Float64(descriptor.width)
            let h = Float64(descriptor.height)
            let blit = try Blit.Uni(with: queue.device.defaultCompiler(),
                                    to: format.output, scale: min(.one, .init(.init(h / w), .init(w / h))),
                                    name: "RGB2RGB")
            return {
                blit.render(to: $2, with: $1, primary: generator($0, $1))
            }
        default:
            throw MTL.Error.Format
        }
    }
}
extension MTL {
    public protocol Article: Artwork {
        func callAsFunction(on queue: MTL4CommandQueue, with events: some Signal<(SIMD2<Float64>, GestureEvent)>) throws -> (MTLClearColor, @Sendable (Cursor, MTL4RenderCommandEncoder) -> Void)
    }
}
extension MTL.Article {
    public func callAsFunction(as format: Format, on queue: MTL4CommandQueue, with events: some Signal<(SIMD2<Float64>, GestureEvent)>) throws -> @Sendable (Cursor, MTL4CommandBuffer, MTLTexture) -> Void {
        switch try callAsFunction(on: queue, with: events) {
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
    public func callAsFunction(on queue: MTL4CommandQueue, with events: some Signal<(SIMD2<Float64>, GestureEvent)>) throws -> (MTLClearColor, @Sendable (Cursor, MTL4RenderCommandEncoder) -> Void) {
        (self, { cursor, encoder in })
    }
}
