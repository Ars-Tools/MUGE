//
//  WoodPreview.swift
//  MUGE
//
//  Live `MTL.Texture` artwork preview for inspecting procedural wood materials
//  and PBR channels inside `Exhibit(artwork:)`.
//
@preconcurrency import Artwork
@preconcurrency import Metal
import Viewport
import simd

/// Live interactive preview of a procedural wood material conforming to `MTL.Texture` / `Artwork`.
public struct WoodPreview: Sendable, Hashable {
    /// Visualization channel rendered by `woodPreview2D`.
    @frozen
    public enum Channel: UInt32, Sendable, Hashable, CaseIterable {
        /// Physically based dual-lobe clearcoat + anisotropic fiber chatoyancy preview.
        case shaded = 0
        /// sRGB-encoded diffuse wood albedo.
        case albedo = 1
        /// Tangent-space unit normal remapped to `[0, 1]`.
        case normal = 2
        /// Base wood roughness.
        case roughness = 3
        /// Ambient occlusion.
        case ao = 4
        /// Clearcoat weight.
        case clearcoat = 5
        /// 3D fiber direction remapped to `[0, 1]` (blue channel encodes chatoyancy dive angle).
        case fiberDirection = 6
        /// Micro-height relief remapped to `[0, 1]`.
        case height = 7
    }

    public var parameters: WoodParameters
    public var physicalSize: SIMD2<Float>
    public var channel: Channel
    public var resolution: SIMD2<Int>
    public var animateLight: Bool

    public init(
        parameters: WoodParameters = WoodParameters(),
        physicalSize: SIMD2<Float> = SIMD2(0.4, 0.4),
        channel: Channel = .shaded,
        resolution: SIMD2<Int> = SIMD2(1024, 1024),
        animateLight: Bool = true
    ) {
        self.parameters = parameters
        self.physicalSize = physicalSize
        self.channel = channel
        self.resolution = resolution
        self.animateLight = animateLight
    }
}

extension WoodPreview: MTL.Texture {
    public func callAsFunction(
        on queue: any MTL4CommandQueue,
        using compiler: any MTL4Compiler,
        with events: some Signal<(SIMD2<Float64>, GestureEvent)>
    ) throws -> (MTLTextureDescriptor, @Sendable (Cursor, any MTL4CommandBuffer) -> any MTLTexture) {
        let device = queue.device
        let width = max(1, resolution.x)
        let height = max(1, resolution.y)
        let extent = SIMD3<Float>(max(1e-4, physicalSize.x), max(1e-4, physicalSize.y), 1.0)

        let library = try WoodGenerator.shaderLibrary(on: device)
        let fn = MTL4LibraryFunctionDescriptor()
        fn.library = library
        fn.name = "woodPreview2D"
        let psoDesc = MTL4ComputePipelineDescriptor()
        psoDesc.computeFunctionDescriptor = fn
        let computePSO = try compiler.makeComputePipelineState(descriptor: psoDesc)

        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        texDesc.usage = [.shaderRead, .shaderWrite]
        texDesc.storageMode = .private

        let slotCount = 3
        let slotStride = WoodGenerator.uniformSlotStride
        guard let previewTex = device.makeTexture(descriptor: texDesc),
              let uniformBuffer = device.makeBuffer(
                  length: slotStride * slotCount,
                  options: .storageModeShared
              ) else {
            throw WoodGeneratorError.allocationFailed
        }
        previewTex.label = "MUGE.WoodPreview"

        var tables: [any MTL4ArgumentTable] = []
        tables.reserveCapacity(slotCount)
        for slot in 0..<slotCount {
            let argDesc = MTL4ArgumentTableDescriptor()
            argDesc.maxBufferBindCount = 1
            argDesc.maxTextureBindCount = 1
            argDesc.initializeBindings = true
            let table = try device.makeArgumentTable(descriptor: argDesc)
            table.setAddress(uniformBuffer.gpuAddress + UInt64(slot * slotStride), index: 0)
            table.setTexture(previewTex.gpuResourceID, index: 0)
            tables.append(table)
        }

        let residencyDesc = MTLResidencySetDescriptor()
        residencyDesc.label = "MUGE.WoodPreview"
        residencyDesc.initialCapacity = 4
        let residency = try device.makeResidencySet(descriptor: residencyDesc)
        residency.addAllocations([previewTex, uniformBuffer])
        residency.commit()

        let tgW = min(16, max(1, computePSO.threadExecutionWidth))
        let tgH = max(1, min(16, computePSO.maxTotalThreadsPerThreadgroup / tgW))
        let threads = MTLSize(width: tgW, height: tgH, depth: 1)
        let groups = MTLSize(
            width: (width + tgW - 1) / tgW,
            height: (height + tgH - 1) / tgH,
            depth: 1
        )

        let params = parameters
        let channelRaw = channel.rawValue
        let shouldAnimate = animateLight

        nonisolated(unsafe) let retainedTex = previewTex
        nonisolated(unsafe) let retainedUniforms = uniformBuffer
        nonisolated(unsafe) let retainedTables = tables
        nonisolated(unsafe) let retainedResidency = residency

        return (texDesc, { cursor, commandBuffer in
            let slot = ((cursor.slot % slotCount) + slotCount) % slotCount
            let previewTime: Float = shouldAnimate ? Float(cursor.timestamp.truncatingRemainder(dividingBy: 3600.0)) : 0.0
            let uniforms = params.uniforms(
                physicalExtent: extent,
                previewChannel: channelRaw,
                previewTime: previewTime
            )
            retainedUniforms.contents().storeBytes(
                of: uniforms,
                toByteOffset: slot * slotStride,
                as: WoodUniforms.self
            )

            commandBuffer.useResidencySet(retainedResidency)
            if let encoder = commandBuffer.makeComputeCommandEncoder() {
                encoder.setComputePipelineState(computePSO)
                encoder.setArgumentTable(retainedTables[slot])
                encoder.dispatchThreadgroups(threadgroupsPerGrid: groups, threadsPerThreadgroup: threads)
                encoder.endEncoding()
            }
            return retainedTex
        })
    }
}
