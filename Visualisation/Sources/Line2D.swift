//
//  Line2D.swift
//  MUGE
//
//  Created by Kota on 12/12/25.
//
@preconcurrency import Artwork
import Synchronization

public protocol Line2DArtwork {
    @inlinable
    func callAsFunction() -> ()
}

@usableFromInline
enum Line2DError: Swift.Error {
    case bufferAllocationFailed
}

public struct Line2D: Sendable {
    public let pointCount: Int
    public let lineCount: Int

    @inlinable
    public init(pointCount: Int = 1024, lineCount: Int = 16) {
        self.pointCount = max(2, pointCount)
        self.lineCount = max(1, lineCount)
    }
}

extension Line2D: Artwork {
    public func callAsFunction(
        as format: Format,
        on queue: any MTL4CommandQueue,
        using compiler: any MTL4Compiler,
        with events: some Signal<(SIMD2<Float64>, GestureEvent)>
    ) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
        let N = pointCount
        let M = lineCount
        let device = queue.device
        let library = try device.makeDefaultLibrary(bundle: .module)
        let stateDescriptor = MTL4RenderPipelineDescriptor()
        stateDescriptor.colorAttachments[0].pixelFormat = format.output
        stateDescriptor.colorAttachments[0].blendingState = .disabled
        do {
            let basical = MTL4LibraryFunctionDescriptor()
            basical.name = "line2Dvs"
            basical.library = library
            let constants = MTLFunctionConstantValues()
            let nConst = UInt32(N)
            withUnsafeBytes(of: nConst) { raw in
                if let addr = raw.baseAddress {
                    constants.setConstantValue(addr, type: .uint, index: 0)
                }
            }
            let special = MTL4SpecializedFunctionDescriptor()
            special.functionDescriptor = basical
            special.constantValues = constants
            stateDescriptor.vertexFunctionDescriptor = special
        }
        do {
            let descriptor = MTL4LibraryFunctionDescriptor()
            descriptor.name = "line2Dfs"
            descriptor.library = library
            stateDescriptor.fragmentFunctionDescriptor = descriptor
        }

        let xBytes = MemoryLayout<Float32>.stride * M * N
        let yBytes = MemoryLayout<Float32>.stride * M * N
        let kBytes = MemoryLayout<UInt32>.stride
        let totalBytes = xBytes + yBytes + kBytes
        guard let memory = device.makeBuffer(length: totalBytes, options: .storageModeShared) else {
            throw Line2DError.bufferAllocationFailed
        }
        memset(memory.contents(), 0, totalBytes)

        let state = try compiler.makeRenderPipelineState(descriptor: stateDescriptor)
        let table = try device.makeArgumentTable(descriptor: .init(maxBufferCount: 3))
        table.setAddress(memory.gpuAddress, index: 0)
        table.setAddress(memory.gpuAddress + UInt64(xBytes), index: 1)
        table.setAddress(memory.gpuAddress + UInt64(xBytes + yBytes), index: 2)

        let residency = try device.makeResidencySet(descriptor: .init())
        residency.addAllocation(memory)
        residency.commit()
        queue.addResidencySet(residency)

        let pso = state
        nonisolated(unsafe) let argTable = table
        nonisolated(unsafe) let retainedMemory = memory
        nonisolated(unsafe) let retainedResidency = residency

        return { _, commandBuffer, target in
            _ = (retainedMemory, retainedResidency)
            let descriptor = MTL4RenderPassDescriptor()
            descriptor.colorAttachments[0].texture = target
            descriptor.colorAttachments[0].storeAction = .store
            descriptor.colorAttachments[0].loadAction = .clear
            descriptor.colorAttachments[0].clearColor = .init()
            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) {
                encoder.setRenderPipelineState(pso)
                encoder.setArgumentTable(argTable, stages: .vertex)
                encoder.drawPrimitives(primitiveType: .lineStrip, vertexStart: 0, vertexCount: N, instanceCount: M)
                encoder.endEncoding()
            }
        }
    }
}
