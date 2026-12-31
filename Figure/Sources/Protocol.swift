//
//  Protocol.swift
//  MUGE
//
//  Created by Kota on 7/28/26.
//

@preconcurrency import Artwork
import class Dispatch.DispatchQueue
import Signal
import Viewport
import simd

@frozen
public struct PickID: RawRepresentable, Sendable, Hashable {
    public let rawValue: UInt32

    @inlinable
    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let none = PickID(rawValue: 0)

    @inlinable
    public var isNone: Bool { rawValue == 0 }
}

@frozen
public struct ShapeID: RawRepresentable, Sendable, Hashable {
    public let rawValue: UInt32

    @inlinable
    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }
}

@frozen
public struct HandleID: RawRepresentable, Sendable, Hashable {
    public let rawValue: UInt32

    @inlinable
    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }
}

@frozen
public enum PickTarget: Sendable, Hashable {
    case shape(ShapeID)
    case handle(shape: ShapeID, handle: HandleID)
}

@usableFromInline
final class QueueResidencyLease: @unchecked Sendable {
    @usableFromInline let residency: any MTLResidencySet
    @usableFromInline let allocations: [any MTLAllocation]
    private weak var queue: (any MTL4CommandQueue)?

    @usableFromInline
    init(
        device: any MTLDevice,
        queue: (any MTL4CommandQueue)?,
        allocations: [any MTLAllocation]
    ) throws {
        let set = try device.makeResidencySet(descriptor: .init())
        for item in allocations {
            set.addAllocation(item)
        }
        set.commit()
        queue?.addResidencySet(set)
        self.residency = set
        self.allocations = allocations
        self.queue = queue
    }

    deinit {
        queue?.removeResidencySet(residency)
    }
}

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
