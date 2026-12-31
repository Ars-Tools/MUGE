//
//  WaveEq2D.swift
//  MUGE
//
//  Created by Kota on 12/10/25.
//
@preconcurrency import Artwork
import Synchronization

public struct WaveEq2D: Sendable {
    @usableFromInline let size: SIMD2<Int>

    @inlinable
    public init(size: SIMD2<Int>) {
        self.size = size
    }
}

@usableFromInline
enum WaveEq2DError: Swift.Error {
    case invalidSize
    case allocationFailed
}

private struct WaveClock: Sendable {
    var lastTimestamp: CFTimeInterval? = nil
    var currentSlice: Int = 0
}

extension WaveEq2D: MTL.Texture {
    public func callAsFunction(
        on queue: any MTL4CommandQueue,
        using compiler: any MTL4Compiler,
        with events: some Signal<(SIMD2<Float64>, GestureEvent)>
    ) throws -> (MTLTextureDescriptor, @Sendable (Cursor, any MTL4CommandBuffer) -> any MTLTexture) {
        let gridW = max(3, size.x)
        let gridH = max(3, size.y)
        let device = queue.device
        let library = try device.makeDefaultLibrary(bundle: .module)
        let stateDescriptor = MTL4ComputePipelineDescriptor()
        do {
            let basical = MTL4LibraryFunctionDescriptor()
            basical.library = library
            basical.name = "waveeq2d"

            let constants = MTLFunctionConstantValues()
            let damping: Float32 = 0.997
            withUnsafeBytes(of: damping) { raw in
                if let addr = raw.baseAddress {
                    constants.setConstantValue(addr, type: .float, index: 0)
                }
            }
            let special = MTL4SpecializedFunctionDescriptor()
            special.functionDescriptor = basical
            special.constantValues = constants
            stateDescriptor.computeFunctionDescriptor = special
        }
        let state = try compiler.makeComputePipelineState(descriptor: stateDescriptor)

        let sliceCount = 24
        let fieldDescriptor = MTLTextureDescriptor()
        fieldDescriptor.width = gridW
        fieldDescriptor.height = gridH
        fieldDescriptor.textureType = .type2DArray
        fieldDescriptor.storageMode = .shared
        fieldDescriptor.pixelFormat = .r32Float
        fieldDescriptor.usage = [.shaderRead, .shaderWrite]
        fieldDescriptor.arrayLength = sliceCount
        guard let field = device.makeTexture(descriptor: fieldDescriptor),
              let indexBuffer = device.makeBuffer(
                  length: MemoryLayout<UInt32>.stride * sliceCount,
                  options: .storageModeShared
              ) else {
            throw WaveEq2DError.allocationFailed
        }

        let zeroBytes = [Float32](repeating: 0, count: gridW * gridH)
        zeroBytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let region = MTLRegionMake2D(0, 0, gridW, gridH)
            for s in 0..<sliceCount {
                field.replace(
                    region: region,
                    mipmapLevel: 0,
                    slice: s,
                    withBytes: base,
                    bytesPerRow: gridW * MemoryLayout<Float32>.stride,
                    bytesPerImage: gridW * gridH * MemoryLayout<Float32>.stride
                )
            }
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Float,
            width: gridW,
            height: gridH,
            mipmapped: false
        )
        guard let outputView = field.makeTextureView(
            pixelFormat: descriptor.pixelFormat,
            textureType: descriptor.textureType,
            levels: 0..<1,
            slices: 0..<1,
            swizzle: .init(red: .red, green: .red, blue: .red, alpha: .one)
        ) else {
            throw WaveEq2DError.allocationFailed
        }

        let waveClock = Mutex(WaveClock())

        nonisolated(unsafe) let fieldTex = field
        let store = events.sink { pt, gesture in
            switch gesture {
            case .tap:
                let w = min(max(Int(pt.x * Float64(gridW)), 0), gridW - 1)
                let h = min(max(Int((1.0 - pt.y) * Float64(gridH)), 0), gridH - 1)
                let targetSlice = waveClock.withLock { ($0.currentSlice + sliceCount - 1) % sliceCount }
                let r = MTLRegionMake2D(w, h, 1, 1)
                var v: Float32 = 0
                fieldTex.getBytes(
                    &v,
                    bytesPerRow: MemoryLayout<Float32>.stride,
                    bytesPerImage: MemoryLayout<Float32>.stride,
                    from: r,
                    mipmapLevel: 0,
                    slice: targetSlice
                )
                v += 64
                fieldTex.replace(
                    region: r,
                    mipmapLevel: 0,
                    slice: targetSlice,
                    withBytes: &v,
                    bytesPerRow: MemoryLayout<Float32>.stride,
                    bytesPerImage: MemoryLayout<Float32>.stride
                )
            default:
                break
            }
        }

        var tables: [any MTL4ArgumentTable] = []
        tables.reserveCapacity(sliceCount)
        for s in 0..<sliceCount {
            indexBuffer.contents().storeBytes(
                of: UInt32(s),
                toByteOffset: s * MemoryLayout<UInt32>.stride,
                as: UInt32.self
            )
            let t = try device.makeArgumentTable(descriptor: .init(maxBufferCount: 1, maxTextureCount: 1))
            t.setAddress(indexBuffer.gpuAddress + UInt64(s * MemoryLayout<UInt32>.stride), index: 0)
            t.setTexture(field.gpuResourceID, index: 0)
            tables.append(t)
        }

        let residency = try device.makeResidencySet(descriptor: .init())
        residency.addAllocations([field, outputView, indexBuffer])
        residency.commit()
        queue.addResidencySet(residency)

        // Clamp 2D threadgroup size strictly within hardware maxTotalThreadsPerThreadgroup
        let tgW = min(32, max(1, state.threadExecutionWidth))
        let tgH = max(1, min(32, state.maxTotalThreadsPerThreadgroup / tgW))
        let threadsPerThreadgroup = MTLSize(width: tgW, height: tgH, depth: 1)
        let threadgroupsPerGrid = MTLSize(
            width: (gridW + tgW - 1) / tgW,
            height: (gridH + tgH - 1) / tgH,
            depth: 1
        )

        let computePSO = state
        nonisolated(unsafe) let sliceTables = tables
        nonisolated(unsafe) let retainedView = outputView
        nonisolated(unsafe) let retainedIndex = indexBuffer
        nonisolated(unsafe) let retainedResidency = residency

        return (descriptor, { [store] cursor, commandBuffer in
            _ = (store, fieldTex, retainedIndex, retainedResidency)
            let stepsToAdvance: (start: Int, count: Int) = waveClock.withLock { wc in
                let substeps: Int
                if let prev = wc.lastTimestamp, cursor.timestamp > prev {
                    let dt = min(cursor.timestamp - prev, 1.0 / 15.0)
                    // Ensure slice 0 ends as a freshly updated slice by rounding to sliceCount multiple when appropriate, or stepping proportionally
                    substeps = max(1, Int((dt * Double(sliceCount) * 60.0).rounded()))
                } else {
                    substeps = sliceCount
                }
                wc.lastTimestamp = cursor.timestamp
                let start = wc.currentSlice
                wc.currentSlice = (wc.currentSlice + substeps) % sliceCount
                return (start, min(substeps, sliceCount * 2))
            }

            if let encoder = commandBuffer.makeComputeCommandEncoder() {
                encoder.setComputePipelineState(computePSO)
                for step in 0..<stepsToAdvance.count {
                    let idx = (stepsToAdvance.start + step) % sliceCount
                    encoder.setArgumentTable(sliceTables[idx])
                    encoder.barrier(afterQueueStages: .dispatch, beforeStages: .dispatch)
                    encoder.dispatchThreadgroups(
                        threadgroupsPerGrid: threadgroupsPerGrid,
                        threadsPerThreadgroup: threadsPerThreadgroup
                    )
                }
                encoder.endEncoding()
            }
            return retainedView
        })
    }
}
