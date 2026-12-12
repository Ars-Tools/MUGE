//
//  Protocol.swift
//  MUGE
//
//  Created by Kota on 7/28/26.
//

@preconcurrency import Artwork
import class Dispatch.DispatchQueue
import Signal
import simd
public protocol Shape: Sendable {
    func callAsFunction(for descriptor: MTL4RenderPipelineDescriptor, with compiler: MTL4Compiler) throws -> @Sendable (MTL4RenderCommandEncoder) -> Void
}
public struct IdentifiableShape: Sendable {
    @usableFromInline let shape: any Shape
    @usableFromInline let handler: @Sendable (GestureEvent, SIMD2<Float64>) -> Void

    public init(_ shape: any Shape, handler: @escaping @Sendable (GestureEvent, SIMD2<Float64>) -> Void) {
        self.shape = shape
        self.handler = handler
    }
}

extension Shape {
    public func onGesture(_ handler: @escaping @Sendable (GestureEvent, SIMD2<Float64>) -> Void) -> IdentifiableShape {
        .init(self, handler: handler)
    }
}

extension Sequence where Element == IdentifiableShape {
    public func artwork(clear: MTLClearColor = .init(),
                        color: SIMD4<Float32> = .init(1, 1, 1, 1),
                        queue: DispatchQueue = .main) -> some Artwork {
        let elements = map { $0 }
        let shapes = elements.map(\.shape)
        return Renderer.Identifiable(queue: queue,
                                     clear: clear,
                                     color: color,
                                     elements: shapes) { index, position, gesture in
            elements[index].handler(gesture, position)
        }
    }
}

