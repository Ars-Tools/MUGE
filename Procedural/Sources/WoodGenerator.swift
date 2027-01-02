//
//  WoodGenerator.swift
//  MUGE
//
//  Metal 4 procedural wood PBR texture baker supporting both 2D planar maps
//  and 3D solid volumetric textures for rasterization and ray tracing.
//
import Foundation
@preconcurrency import Metal
import Viewport
import simd

/// Errors thrown during procedural wood pipeline setup or GPU texture baking.
@frozen
public enum WoodGeneratorError: Error, Sendable, Equatable {
    case invalidDimensions
    case dimensionMismatch
    case libraryUnavailable
    case pipelineCreationFailed(String)
    case allocationFailed
    case invalidUniformBuffer
    case commandEncodingFailed
    case timeout
}

/// Complete ray-tracing-ready PBR texture bundle produced by `WoodGenerator`.
///
/// All four textures use `.rgba16Float`:
/// - `albedoHeight`: `rgb` = linear RGB albedo, `a` = micro-height
/// - `normalAO`: `xyz` = tangent-space unit normal (2D) or object-space height gradient `∇h` (3D), `w` = ambient occlusion
/// - `surface`: `r` = roughness, `g` = clearcoat, `b` = clearcoatRoughness, `a` = anisotropy
/// - `fiberSSS`: `xyz` = unit 3D fiber direction (tangent-space in 2D, object-space in 3D), `w` = subsurface weight
public struct WoodTextureSet: @unchecked Sendable {
    @frozen
    public enum Dimension: Sendable, Hashable {
        case planar2D
        case volumetric3D
    }

    public let albedoHeight: any MTLTexture
    public let normalAO: any MTLTexture
    public let surface: any MTLTexture
    public let fiberSSS: any MTLTexture
    public let constants: WoodOpticalConstants
    public let physicalExtent: SIMD3<Float>
    public let dimension: Dimension

    public init(
        albedoHeight: any MTLTexture,
        normalAO: any MTLTexture,
        surface: any MTLTexture,
        fiberSSS: any MTLTexture,
        constants: WoodOpticalConstants,
        physicalExtent: SIMD3<Float>,
        dimension: Dimension
    ) {
        self.albedoHeight = albedoHeight
        self.normalAO = normalAO
        self.surface = surface
        self.fiberSSS = fiberSSS
        self.constants = constants
        self.physicalExtent = physicalExtent
        self.dimension = dimension
    }

    /// Convenience list of all four Metal textures for residency registration.
    public var textures: [any MTLTexture] {
        [albedoHeight, normalAO, surface, fiberSSS]
    }
}

/// Reusable Metal 4 compute generator for 2D planar and 3D volumetric procedural wood textures.
///
/// Caches only the compiled `MTLComputePipelineState`s; never retains `MTL4Compiler`.
public final class WoodGenerator: @unchecked Sendable {
    /// 256-byte-aligned stride for a single `WoodUniforms` slot in a Metal buffer.
    public static let uniformSlotStride: Int = Metal4Context.align256(MemoryLayout<WoodUniforms>.stride)

    public let device: any MTLDevice
    public let queue: any MTL4CommandQueue
    private let bake2DPipeline: any MTLComputePipelineState
    private let bake3DPipeline: any MTLComputePipelineState

    /// Returns the precompiled `MUGE.Procedural` Metal shader library containing
    /// `noise::*`, `woodEvaluate2D`, `woodEvaluate3D`, `woodBake2D`, `woodBake3D`, and `woodPreview2D`
    /// for direct linking into external Metal 4 rasterization or ray-tracing pipelines.
    public static func shaderLibrary(on device: any MTLDevice) throws -> any MTLLibrary {
        do {
            return try device.makeDefaultLibrary(bundle: .module)
        } catch {
            throw WoodGeneratorError.libraryUnavailable
        }
    }

    /// Initializes compute pipelines using a transient `MTL4Compiler` supplied by the caller.
    public init(queue: any MTL4CommandQueue, compiler: any MTL4Compiler) throws {
        let dev = queue.device
        let library = try Self.shaderLibrary(on: dev)

        func buildCompute(_ name: String) throws -> any MTLComputePipelineState {
            let fn = MTL4LibraryFunctionDescriptor()
            fn.library = library
            fn.name = name
            let desc = MTL4ComputePipelineDescriptor()
            desc.computeFunctionDescriptor = fn
            do {
                return try compiler.makeComputePipelineState(descriptor: desc)
            } catch {
                throw WoodGeneratorError.pipelineCreationFailed(name)
            }
        }

        self.device = dev
        self.queue = queue
        self.bake2DPipeline = try buildCompute("woodBake2D")
        self.bake3DPipeline = try buildCompute("woodBake3D")
    }

    /// Convenience initializer using `Metal4Context` with a scoped transient `MTL4Compiler`.
    public convenience init(context: Metal4Context) throws {
        let library = try Self.shaderLibrary(on: context.device)
        let (p2, p3): (any MTLComputePipelineState, any MTLComputePipelineState) = try context.withCompiler(
            label: "MUGE.Procedural.WoodGenerator"
        ) { compiler in
            func buildCompute(_ name: String) throws -> any MTLComputePipelineState {
                let fn = MTL4LibraryFunctionDescriptor()
                fn.library = library
                fn.name = name
                let desc = MTL4ComputePipelineDescriptor()
                desc.computeFunctionDescriptor = fn
                do {
                    return try compiler.makeComputePipelineState(descriptor: desc)
                } catch {
                    throw WoodGeneratorError.pipelineCreationFailed(name)
                }
            }
            return (try buildCompute("woodBake2D"), try buildCompute("woodBake3D"))
        }
        self.init(device: context.device, queue: context.queue, bake2D: p2, bake3D: p3)
    }

    private init(
        device: any MTLDevice,
        queue: any MTL4CommandQueue,
        bake2D: any MTLComputePipelineState,
        bake3D: any MTLComputePipelineState
    ) {
        self.device = device
        self.queue = queue
        self.bake2DPipeline = bake2D
        self.bake3DPipeline = bake3D
    }

    // MARK: - Resource Allocation Helpers

    /// Creates an `MTL4ArgumentTable` sized for `encodeBake2D` / `encodeBake3D` (1 buffer, 4 textures).
    public func makeArgumentTable() throws -> any MTL4ArgumentTable {
        let desc = MTL4ArgumentTableDescriptor()
        desc.maxBufferBindCount = 1
        desc.maxTextureBindCount = 4
        desc.initializeBindings = true
        do {
            return try device.makeArgumentTable(descriptor: desc)
        } catch {
            throw WoodGeneratorError.allocationFailed
        }
    }

    /// Creates a 256-byte-aligned `.storageModeShared` buffer holding `slotCount` `WoodUniforms` entries.
    public func makeUniformBuffer(slotCount: Int = 1) throws -> any MTLBuffer {
        let count = max(1, slotCount)
        guard let buffer = device.makeBuffer(
            length: Self.uniformSlotStride * count,
            options: .storageModeShared
        ) else {
            throw WoodGeneratorError.allocationFailed
        }
        return buffer
    }

    /// Allocates an uninitialized 2D `.rgba16Float` `WoodTextureSet` with `[.shaderRead, .shaderWrite]` usage.
    /// Opt in to a full mip chain for minified or oblique views. encodeBake2D
    /// populates every level. Renormalize normals and fibers after sampling.
    public func makeTextureSet2D(
        width: Int,
        height: Int,
        physicalSize: SIMD2<Float>,
        constants: WoodOpticalConstants,
        mipmapped: Bool = false,
        storageMode: MTLStorageMode = .private
    ) throws -> WoodTextureSet {
        guard width > 0, height > 0, physicalSize.x > 0, physicalSize.y > 0 else {
            throw WoodGeneratorError.invalidDimensions
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: mipmapped
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = storageMode

        guard let t0 = device.makeTexture(descriptor: desc),
              let t1 = device.makeTexture(descriptor: desc),
              let t2 = device.makeTexture(descriptor: desc),
              let t3 = device.makeTexture(descriptor: desc) else {
            throw WoodGeneratorError.allocationFailed
        }
        t0.label = "MUGE.Wood2D.AlbedoHeight"
        t1.label = "MUGE.Wood2D.NormalAO"
        t2.label = "MUGE.Wood2D.Surface"
        t3.label = "MUGE.Wood2D.FiberSSS"

        return WoodTextureSet(
            albedoHeight: t0,
            normalAO: t1,
            surface: t2,
            fiberSSS: t3,
            constants: constants,
            physicalExtent: SIMD3<Float>(physicalSize.x, physicalSize.y, 1.0),
            dimension: .planar2D
        )
    }

    /// Allocates an uninitialized 3D `.rgba16Float` `WoodTextureSet` with `[.shaderRead, .shaderWrite]` usage.
    public func makeTextureSet3D(
        width: Int,
        height: Int,
        depth: Int,
        physicalSize: SIMD3<Float>,
        constants: WoodOpticalConstants,
        storageMode: MTLStorageMode = .private
    ) throws -> WoodTextureSet {
        guard width > 0, height > 0, depth > 0,
              physicalSize.x > 0, physicalSize.y > 0, physicalSize.z > 0 else {
            throw WoodGeneratorError.invalidDimensions
        }
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .rgba16Float
        desc.width = width
        desc.height = height
        desc.depth = depth
        desc.mipmapLevelCount = 1
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = storageMode

        guard let t0 = device.makeTexture(descriptor: desc),
              let t1 = device.makeTexture(descriptor: desc),
              let t2 = device.makeTexture(descriptor: desc),
              let t3 = device.makeTexture(descriptor: desc) else {
            throw WoodGeneratorError.allocationFailed
        }
        t0.label = "MUGE.Wood3D.AlbedoHeight"
        t1.label = "MUGE.Wood3D.NormalAO"
        t2.label = "MUGE.Wood3D.Surface"
        t3.label = "MUGE.Wood3D.FiberSSS"

        return WoodTextureSet(
            albedoHeight: t0,
            normalAO: t1,
            surface: t2,
            fiberSSS: t3,
            constants: constants,
            physicalExtent: physicalSize,
            dimension: .volumetric3D
        )
    }

    // MARK: - Non-Blocking Compute Encoding

    /// Encodes a 2D wood PBR bake into `target` on an existing `MTL4CommandBuffer`.
    ///
    /// Caller is responsible for ensuring `target.textures` and `uniformBuffer` are resident on `commandBuffer`.
    public func encodeBake2D(
        parameters: WoodParameters,
        into target: WoodTextureSet,
        on commandBuffer: any MTL4CommandBuffer,
        argumentTable: any MTL4ArgumentTable,
        uniformBuffer: any MTLBuffer,
        uniformOffset: Int = 0
    ) throws {
        guard target.dimension == .planar2D,
              target.albedoHeight.textureType == .type2D else {
            throw WoodGeneratorError.dimensionMismatch
        }
        guard uniformOffset >= 0,
              uniformOffset + MemoryLayout<WoodUniforms>.stride <= uniformBuffer.length else {
            throw WoodGeneratorError.invalidUniformBuffer
        }

        let uniforms = parameters.uniforms(physicalExtent: target.physicalExtent)
        uniformBuffer.contents().storeBytes(of: uniforms, toByteOffset: uniformOffset, as: WoodUniforms.self)

        argumentTable.setAddress(uniformBuffer.gpuAddress + UInt64(uniformOffset), index: 0)
        argumentTable.setTexture(target.albedoHeight.gpuResourceID, index: 0)
        argumentTable.setTexture(target.normalAO.gpuResourceID, index: 1)
        argumentTable.setTexture(target.surface.gpuResourceID, index: 2)
        argumentTable.setTexture(target.fiberSSS.gpuResourceID, index: 3)

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw WoodGeneratorError.commandEncodingFailed
        }
        let width = target.albedoHeight.width
        let height = target.albedoHeight.height
        let tgW = min(16, max(1, bake2DPipeline.threadExecutionWidth))
        let tgH = max(1, min(16, bake2DPipeline.maxTotalThreadsPerThreadgroup / tgW))
        let threads = MTLSize(width: tgW, height: tgH, depth: 1)
        let groups = MTLSize(
            width: (width + tgW - 1) / tgW,
            height: (height + tgH - 1) / tgH,
            depth: 1
        )

        encoder.setComputePipelineState(bake2DPipeline)
        encoder.setArgumentTable(argumentTable)
        encoder.dispatchThreadgroups(threadgroupsPerGrid: groups, threadsPerThreadgroup: threads)
        encoder.endEncoding()

        if target.albedoHeight.mipmapLevelCount > 1 {
            guard let blit = commandBuffer.makeComputeCommandEncoder() else {
                throw WoodGeneratorError.commandEncodingFailed
            }
            blit.barrier(afterQueueStages: .dispatch, beforeStages: .blit)
            for texture in target.textures {
                blit.generateMipmaps(texture: texture)
            }
            blit.endEncoding()
        }
    }

    /// Encodes a 3D volumetric wood PBR bake into `target` on an existing `MTL4CommandBuffer`.
    ///
    /// Caller is responsible for ensuring `target.textures` and `uniformBuffer` are resident on `commandBuffer`.
    public func encodeBake3D(
        parameters: WoodParameters,
        into target: WoodTextureSet,
        on commandBuffer: any MTL4CommandBuffer,
        argumentTable: any MTL4ArgumentTable,
        uniformBuffer: any MTLBuffer,
        uniformOffset: Int = 0
    ) throws {
        guard target.dimension == .volumetric3D,
              target.albedoHeight.textureType == .type3D else {
            throw WoodGeneratorError.dimensionMismatch
        }
        guard uniformOffset >= 0,
              uniformOffset + MemoryLayout<WoodUniforms>.stride <= uniformBuffer.length else {
            throw WoodGeneratorError.invalidUniformBuffer
        }

        let uniforms = parameters.uniforms(physicalExtent: target.physicalExtent)
        uniformBuffer.contents().storeBytes(of: uniforms, toByteOffset: uniformOffset, as: WoodUniforms.self)

        argumentTable.setAddress(uniformBuffer.gpuAddress + UInt64(uniformOffset), index: 0)
        argumentTable.setTexture(target.albedoHeight.gpuResourceID, index: 0)
        argumentTable.setTexture(target.normalAO.gpuResourceID, index: 1)
        argumentTable.setTexture(target.surface.gpuResourceID, index: 2)
        argumentTable.setTexture(target.fiberSSS.gpuResourceID, index: 3)

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw WoodGeneratorError.commandEncodingFailed
        }
        let width = target.albedoHeight.width
        let height = target.albedoHeight.height
        let depth = target.albedoHeight.depth
        let maxThreads = max(1, bake3DPipeline.maxTotalThreadsPerThreadgroup)
        let tgW = min(8, max(1, bake3DPipeline.threadExecutionWidth))
        let tgH = min(8, max(1, maxThreads / tgW))
        let tgD = max(1, min(4, maxThreads / (tgW * tgH)))
        let threads = MTLSize(width: tgW, height: tgH, depth: tgD)
        let groups = MTLSize(
            width: (width + tgW - 1) / tgW,
            height: (height + tgH - 1) / tgH,
            depth: (depth + tgD - 1) / tgD
        )

        encoder.setComputePipelineState(bake3DPipeline)
        encoder.setArgumentTable(argumentTable)
        encoder.dispatchThreadgroups(threadgroupsPerGrid: groups, threadsPerThreadgroup: threads)
        encoder.endEncoding()
    }

    // MARK: - Synchronous One-Shot Offscreen Bakes

    /// Synchronously allocates and bakes a 2D planar `WoodTextureSet` on the Metal 4 command queue.
    public func bake2D(
        parameters: WoodParameters,
        width: Int,
        height: Int,
        physicalSize: SIMD2<Float> = SIMD2(0.4, 0.4),
        mipmapped: Bool = false,
        storageMode: MTLStorageMode = .private,
        timeoutMS: UInt64 = 5_000
    ) throws -> WoodTextureSet {
        let textureSet = try makeTextureSet2D(
            width: width,
            height: height,
            physicalSize: physicalSize,
            constants: parameters.opticalConstants,
            mipmapped: mipmapped,
            storageMode: storageMode
        )
        try executeOneShot(textureSet: textureSet, timeoutMS: timeoutMS) { cmdBuf, table, uniformBuf in
            try self.encodeBake2D(
                parameters: parameters,
                into: textureSet,
                on: cmdBuf,
                argumentTable: table,
                uniformBuffer: uniformBuf
            )
        }
        return textureSet
    }

    /// Synchronously allocates and bakes a 3D volumetric `WoodTextureSet` on the Metal 4 command queue.
    public func bake3D(
        parameters: WoodParameters,
        width: Int,
        height: Int,
        depth: Int,
        physicalSize: SIMD3<Float> = SIMD3(0.4, 0.4, 0.4),
        storageMode: MTLStorageMode = .private,
        timeoutMS: UInt64 = 5_000
    ) throws -> WoodTextureSet {
        let textureSet = try makeTextureSet3D(
            width: width,
            height: height,
            depth: depth,
            physicalSize: physicalSize,
            constants: parameters.opticalConstants,
            storageMode: storageMode
        )
        try executeOneShot(textureSet: textureSet, timeoutMS: timeoutMS) { cmdBuf, table, uniformBuf in
            try self.encodeBake3D(
                parameters: parameters,
                into: textureSet,
                on: cmdBuf,
                argumentTable: table,
                uniformBuffer: uniformBuf
            )
        }
        return textureSet
    }

    private func executeOneShot(
        textureSet: WoodTextureSet,
        timeoutMS: UInt64,
        encode: (any MTL4CommandBuffer, any MTL4ArgumentTable, any MTLBuffer) throws -> Void
    ) throws {
        let allocDesc = MTL4CommandAllocatorDescriptor()
        allocDesc.label = "MUGE.Procedural.WoodGenerator.OneShot"
        let resDesc = MTLResidencySetDescriptor()
        resDesc.label = "MUGE.Procedural.WoodGenerator.OneShot"
        resDesc.initialCapacity = 8

        guard let allocator = try? device.makeCommandAllocator(descriptor: allocDesc),
              let commandBuffer = device.makeCommandBuffer(),
              let residency = try? device.makeResidencySet(descriptor: resDesc),
              let event = device.makeSharedEvent() else {
            throw WoodGeneratorError.allocationFailed
        }
        commandBuffer.label = "MUGE.Procedural.WoodGenerator.OneShot"

        let table = try makeArgumentTable()
        let uniformBuffer = try makeUniformBuffer(slotCount: 1)

        var allocations: [any MTLAllocation] = textureSet.textures
        allocations.append(uniformBuffer)
        residency.addAllocations(allocations)
        residency.commit()

        commandBuffer.beginCommandBuffer(allocator: allocator)
        commandBuffer.useResidencySet(residency)
        try encode(commandBuffer, table, uniformBuffer)
        commandBuffer.endCommandBuffer()

        if let sharedQueue = Metal4Context.commandQueue(for: device),
           (sharedQueue as AnyObject) === (queue as AnyObject) {
            Metal4Context.withCommandQueue(for: device) { q in
                q.commit([commandBuffer])
                q.signalEvent(event, value: 1)
            }
        } else {
            queue.commit([commandBuffer])
            queue.signalEvent(event, value: 1)
        }

        guard event.wait(untilSignaledValue: 1, timeoutMS: max(1, timeoutMS)) else {
            throw WoodGeneratorError.timeout
        }
    }
}
