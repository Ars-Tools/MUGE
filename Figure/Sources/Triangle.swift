//
//  Triangle.swift
//  MUGE
//
//  Created by Kota on 7/29/26.
//
@preconcurrency import Artwork
import Viewport
import simd

public struct Triangle: Shape, Equatable {
    public var a: SIMD2<Float32>
    public var b: SIMD2<Float32>
    public var c: SIMD2<Float32>

    public init(_ a: SIMD2<Float32>, _ b: SIMD2<Float32>, _ c: SIMD2<Float32>) {
        self.a = a
        self.b = b
        self.c = c
    }

    public init(_ a: SIMD2<Float64>, _ b: SIMD2<Float64>, _ c: SIMD2<Float64>) {
        self.init(
            .init(Float32(a.x), Float32(a.y)),
            .init(Float32(b.x), Float32(b.y)),
            .init(Float32(c.x), Float32(c.y))
        )
    }
}

extension Triangle {
    @usableFromInline
    enum Error: Swift.Error {
        case noBufferAllocated
    }
}

extension Triangle {
    public static let preview = Triangle(.init(-0.7, -0.6), .init(0.7, -0.6), .init(0.0, 0.7))
}

extension Triangle {
    public func callAsFunction(for descriptor: MTL4RenderPipelineDescriptor, with compiler: MTL4Compiler) throws -> @Sendable (MTL4RenderCommandEncoder) -> Void {
        let device = compiler.device
        let library = try device.defaultLibrary(package: .module)
        let copy = descriptor.copy() as! MTL4RenderPipelineDescriptor
        let vertex = MTL4LibraryFunctionDescriptor()
        vertex.library = library
        vertex.name = "triangle_vs"
        copy.vertexFunctionDescriptor = vertex

        let pipeline = try compiler.makeRenderPipelineState(descriptor: copy)
        guard let buffer = device.makeBuffer(length: MemoryLayout<SIMD2<Float32>>.stride * 3, options: .storageModeShared) else {
            throw Error.noBufferAllocated
        }
        [a, b, c].withUnsafeBytes { vertices in
            if let baseAddress = vertices.baseAddress {
                buffer.contents().copyMemory(from: baseAddress, byteCount: vertices.count)
            }
        }
        let lease = try QueueResidencyLease(
            device: device,
            queue: Metal4Context.commandQueue(for: device),
            allocations: [buffer]
        )
        let arguments = try device.makeArgumentTable(descriptor: .init(maxBufferCount: 1))
        arguments.setAddress(buffer.gpuAddress, index: 0)
        let pso = pipeline
        nonisolated(unsafe) let table = arguments

        return { [lease] encoder in
            _ = lease
            encoder.setRenderPipelineState(pso)
            encoder.setArgumentTable(table, stages: .vertex)
            encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 3)
        }
    }
}
