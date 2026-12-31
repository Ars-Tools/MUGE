//
//  Blit.swift
//  MUGE
//
//  Created by Kota on 12/8/25.
//
@preconcurrency import Metal
import simd

@usableFromInline
package enum Blit {
    package struct Null: @unchecked Sendable {
        @usableFromInline let state: any MTLRenderPipelineState
        @usableFromInline let table: any MTL4ArgumentTable
    }
    package struct Uni: @unchecked Sendable {
        @usableFromInline let state: any MTLRenderPipelineState
        @usableFromInline let tables: [any MTL4ArgumentTable]
        @usableFromInline let viewportBuffer: any MTLBuffer
        @usableFromInline let residency: any MTLResidencySet
    }
    package struct Bi: @unchecked Sendable {
        @usableFromInline let state: any MTLRenderPipelineState
        @usableFromInline let tables: [any MTL4ArgumentTable]
        @usableFromInline let viewportBuffer: any MTLBuffer
        @usableFromInline let residency: any MTLResidencySet
    }
}

@usableFromInline
enum BlitError: Swift.Error {
    case bufferAllocationFailed
}

@usableFromInline
func makeBlitVertexDescriptor(
    library: any MTLLibrary,
    functionName: String,
    scale: SIMD2<Float32>
) -> MTL4SpecializedFunctionDescriptor {
    let base = MTL4LibraryFunctionDescriptor()
    base.library = library
    base.name = functionName
    let constants = MTLFunctionConstantValues()
    withUnsafeBytes(of: scale) { raw in
        if let addr = raw.baseAddress {
            constants.setConstantValue(addr, type: .float2, index: 0)
        }
    }
    let special = MTL4SpecializedFunctionDescriptor()
    special.functionDescriptor = base
    special.constantValues = constants
    return special
}

extension Blit.Null {
    package init(
        with compiler: any MTL4Compiler,
        to format: MTLPixelFormat,
        scale: SIMD2<Float32> = .one,
        fragment: (String) throws -> MTL4StitchedFunctionDescriptor
    ) throws {
        let library = try compiler.device.makeDefaultLibrary(bundle: .module)
        let descriptor = MTL4RenderPipelineDescriptor()
        descriptor.colorAttachments[0].pixelFormat = format
        descriptor.colorAttachments[0].blendingState = .disabled
        descriptor.vertexFunctionDescriptor = makeBlitVertexDescriptor(
            library: library,
            functionName: "billboard0",
            scale: scale
        )
        let fragBase = MTL4LibraryFunctionDescriptor()
        fragBase.library = library
        fragBase.name = "fragment0"
        descriptor.fragmentFunctionDescriptor = fragBase
        descriptor.fragmentStaticLinkingDescriptor?.privateFunctionDescriptors = try [fragment("view0")]
        state = try compiler.makeRenderPipelineState(descriptor: descriptor)
        table = try compiler.device.makeArgumentTable(descriptor: .init())
    }

    package init(
        with compiler: any MTL4Compiler,
        to format: MTLPixelFormat,
        scale: SIMD2<Float32> = .one,
        name: String
    ) throws {
        let library = try compiler.device.makeDefaultLibrary(bundle: .module)
        try self.init(with: compiler, to: format, scale: scale) { stitchedName in
            let stitch = MTL4StitchedFunctionDescriptor()
            let imp = MTL4LibraryFunctionDescriptor()
            imp.library = library
            imp.name = name
            stitch.functionGraph = MTLFunctionStitchingGraph(
                functionName: stitchedName,
                nodes: [],
                outputNode: MTLFunctionStitchingFunctionNode(
                    name: name,
                    arguments: [MTLFunctionStitchingInputNode(argumentIndex: 0)],
                    controlDependencies: []
                ),
                attributes: []
            )
            stitch.functionDescriptors = [imp]
            return stitch
        }
    }

    @inlinable
    package func render(to target: any MTLTexture, with mtlCommandBuffer: any MTL4CommandBuffer) {
        let descriptor = MTL4RenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = .init()
        guard let encoder = mtlCommandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.setRenderPipelineState(state)
        encoder.setArgumentTable(table, stages: .vertex)
        encoder.setArgumentTable(table, stages: .fragment)
        encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
    }
}

extension Blit.Uni {
    package init(
        with compiler: any MTL4Compiler,
        to format: MTLPixelFormat,
        slotCount: Int = 3,
        scale: SIMD2<Float32> = .one,
        fragment: (String) throws -> MTL4StitchedFunctionDescriptor
    ) throws {
        let device = compiler.device
        let slots = max(1, slotCount)
        let library = try device.makeDefaultLibrary(bundle: .module)
        let descriptor = MTL4RenderPipelineDescriptor()
        descriptor.colorAttachments[0].pixelFormat = format
        descriptor.colorAttachments[0].blendingState = .disabled
        descriptor.vertexFunctionDescriptor = makeBlitVertexDescriptor(
            library: library,
            functionName: "billboard",
            scale: scale
        )
        let fragBase = MTL4LibraryFunctionDescriptor()
        fragBase.library = library
        fragBase.name = "fragment1"
        descriptor.fragmentFunctionDescriptor = fragBase
        descriptor.fragmentStaticLinkingDescriptor?.privateFunctionDescriptors = try [fragment("view1")]
        state = try compiler.makeRenderPipelineState(descriptor: descriptor)

        let stride = 256
        guard let vpBuf = device.makeBuffer(length: stride * slots, options: .storageModeShared) else {
            throw BlitError.bufferAllocationFailed
        }
        let res = try device.makeResidencySet(descriptor: .init())
        res.addAllocation(vpBuf)
        res.commit()

        var builtTables: [any MTL4ArgumentTable] = []
        builtTables.reserveCapacity(slots)
        for slot in 0..<slots {
            let t = try device.makeArgumentTable(descriptor: .init(maxBufferCount: 1, maxTextureCount: 1))
            vpBuf.contents().storeBytes(
                of: SIMD2<Float32>(1, 1),
                toByteOffset: slot * stride,
                as: SIMD2<Float32>.self
            )
            t.setAddress(vpBuf.gpuAddress + UInt64(slot * stride), index: 0)
            builtTables.append(t)
        }
        viewportBuffer = vpBuf
        residency = res
        tables = builtTables
    }

    package init(
        with compiler: any MTL4Compiler,
        to format: MTLPixelFormat,
        slotCount: Int = 3,
        scale: SIMD2<Float32> = .one,
        name: String
    ) throws {
        let library = try compiler.device.makeDefaultLibrary(bundle: .module)
        try self.init(with: compiler, to: format, slotCount: slotCount, scale: scale) { stitchedName in
            let stitch = MTL4StitchedFunctionDescriptor()
            let imp = MTL4LibraryFunctionDescriptor()
            imp.library = library
            imp.name = name
            stitch.functionGraph = MTLFunctionStitchingGraph(
                functionName: stitchedName,
                nodes: [],
                outputNode: MTLFunctionStitchingFunctionNode(
                    name: name,
                    arguments: (0..<2).map(MTLFunctionStitchingInputNode.init(argumentIndex:)),
                    controlDependencies: []
                ),
                attributes: []
            )
            stitch.functionDescriptors = [imp]
            return stitch
        }
    }

    @inlinable
    package func render(
        to target: any MTLTexture,
        with mtlCommandBuffer: any MTL4CommandBuffer,
        primary: any MTLTexture,
        slot: Int = 0
    ) {
        let idx = ((slot % tables.count) + tables.count) % tables.count
        let table = tables[idx]
        viewportBuffer.contents().storeBytes(
            of: SIMD2<Float32>(Float32(target.width), Float32(target.height)),
            toByteOffset: idx * 256,
            as: SIMD2<Float32>.self
        )
        table.setTexture(primary.gpuResourceID, index: 0)
        mtlCommandBuffer.useResidencySet(residency)
        let descriptor = MTL4RenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = .init()
        guard let encoder = mtlCommandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.barrier(afterQueueStages: .all, beforeStages: [.vertex, .fragment])
        encoder.setRenderPipelineState(state)
        encoder.setArgumentTable(table, stages: .vertex)
        encoder.setArgumentTable(table, stages: .fragment)
        encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
    }
}

extension Blit.Bi {
    package init(
        with compiler: any MTL4Compiler,
        to format: MTLPixelFormat,
        slotCount: Int = 3,
        scale: SIMD2<Float32> = .one,
        fragment: (String) throws -> MTL4StitchedFunctionDescriptor
    ) throws {
        let device = compiler.device
        let slots = max(1, slotCount)
        let library = try device.makeDefaultLibrary(bundle: .module)
        let descriptor = MTL4RenderPipelineDescriptor()
        descriptor.colorAttachments[0].pixelFormat = format
        descriptor.colorAttachments[0].blendingState = .disabled
        descriptor.vertexFunctionDescriptor = makeBlitVertexDescriptor(
            library: library,
            functionName: "billboard",
            scale: scale
        )
        let fragBase = MTL4LibraryFunctionDescriptor()
        fragBase.library = library
        fragBase.name = "fragment2"
        descriptor.fragmentFunctionDescriptor = fragBase
        descriptor.fragmentStaticLinkingDescriptor?.privateFunctionDescriptors = try [fragment("view2")]
        state = try compiler.makeRenderPipelineState(descriptor: descriptor)

        let stride = 256
        guard let vpBuf = device.makeBuffer(length: stride * slots, options: .storageModeShared) else {
            throw BlitError.bufferAllocationFailed
        }
        let res = try device.makeResidencySet(descriptor: .init())
        res.addAllocation(vpBuf)
        res.commit()

        var builtTables: [any MTL4ArgumentTable] = []
        builtTables.reserveCapacity(slots)
        for slot in 0..<slots {
            let t = try device.makeArgumentTable(descriptor: .init(maxBufferCount: 1, maxTextureCount: 2))
            vpBuf.contents().storeBytes(
                of: SIMD2<Float32>(1, 1),
                toByteOffset: slot * stride,
                as: SIMD2<Float32>.self
            )
            t.setAddress(vpBuf.gpuAddress + UInt64(slot * stride), index: 0)
            builtTables.append(t)
        }
        viewportBuffer = vpBuf
        residency = res
        tables = builtTables
    }

    package init(
        with compiler: any MTL4Compiler,
        to format: MTLPixelFormat,
        slotCount: Int = 3,
        scale: SIMD2<Float32> = .one,
        name: String
    ) throws {
        let library = try compiler.device.makeDefaultLibrary(bundle: .module)
        try self.init(with: compiler, to: format, slotCount: slotCount, scale: scale) { stitchedName in
            let stitch = MTL4StitchedFunctionDescriptor()
            let imp = MTL4LibraryFunctionDescriptor()
            imp.library = library
            imp.name = name
            stitch.functionGraph = MTLFunctionStitchingGraph(
                functionName: stitchedName,
                nodes: [],
                outputNode: MTLFunctionStitchingFunctionNode(
                    name: name,
                    arguments: (0..<3).map(MTLFunctionStitchingInputNode.init(argumentIndex:)),
                    controlDependencies: []
                ),
                attributes: []
            )
            stitch.functionDescriptors = [imp]
            return stitch
        }
    }

    @inlinable
    package func render(
        to target: any MTLTexture,
        with mtlCommandBuffer: any MTL4CommandBuffer,
        primary: any MTLTexture,
        secondary: any MTLTexture,
        slot: Int = 0
    ) {
        let idx = ((slot % tables.count) + tables.count) % tables.count
        let table = tables[idx]
        viewportBuffer.contents().storeBytes(
            of: SIMD2<Float32>(Float32(target.width), Float32(target.height)),
            toByteOffset: idx * 256,
            as: SIMD2<Float32>.self
        )
        table.setTexture(primary.gpuResourceID, index: 0)
        table.setTexture(secondary.gpuResourceID, index: 1)
        mtlCommandBuffer.useResidencySet(residency)
        let descriptor = MTL4RenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = .init()
        guard let encoder = mtlCommandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.barrier(afterQueueStages: .all, beforeStages: [.vertex, .fragment])
        encoder.setRenderPipelineState(state)
        encoder.setArgumentTable(table, stages: .vertex)
        encoder.setArgumentTable(table, stages: .fragment)
        encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
    }
}
