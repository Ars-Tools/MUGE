//
//  NBody.swift
//  MUGE
//
//  Created by Kota on 12/12/25.
//
@preconcurrency import Artwork
import Synchronization

public struct NBody2D: @unchecked Sendable {
    public let x: any MTLBuffer
    public let y: any MTLBuffer
    @usableFromInline let z: any MTLBuffer
    @usableFromInline let w: any MTLBuffer
    @usableFromInline let m: Int
    @usableFromInline let n: Int
}

@usableFromInline
enum NBodyError: Swift.Error {
    case invalidDimensions
    case bufferAllocationFailed
}

private struct NBodySimClock: Sendable {
    var lastTimestamp: CFTimeInterval? = nil
    var stepIndex: Int = 0
}

extension NBody2D {
    public init(device: any MTLDevice, object: Array<Float32>, length: Int) throws {
        guard !object.isEmpty, length > 0 else {
            throw NBodyError.invalidDimensions
        }
        let mVal = object.count
        let nVal = length
        let posBytes = MemoryLayout<Float32>.stride * mVal * nVal
        let velAndMassBytes = MemoryLayout<Float32>.stride * mVal * (nVal * 2 + 1)
        let stepBytes = MemoryLayout<UInt32>.stride * nVal
        guard let bufX = device.makeBuffer(length: posBytes, options: .storageModeShared),
              let bufY = device.makeBuffer(length: posBytes, options: .storageModeShared),
              let bufZ = device.makeBuffer(length: velAndMassBytes, options: .storageModeShared),
              let bufW = device.makeBuffer(length: stepBytes, options: .storageModeShared) else {
            throw NBodyError.bufferAllocationFailed
        }
        memset(bufZ.contents(), 0, velAndMassBytes)
        object.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                bufZ.contents()
                    .advanced(by: MemoryLayout<Float32>.stride * 2 * mVal * nVal)
                    .copyMemory(from: base, byteCount: raw.count)
            }
        }
        let steps = (0..<UInt32(nVal)).map { $0 }
        steps.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                bufW.contents().copyMemory(from: base, byteCount: raw.count)
            }
        }
        m = mVal
        n = nVal
        x = bufX
        y = bufY
        z = bufZ
        w = bufW
    }
}

extension NBody2D: Artwork {
    public func callAsFunction(
        as format: Format,
        on queue: any MTL4CommandQueue,
        using compiler: any MTL4Compiler,
        with events: some Signal<(SIMD2<Float64>, GestureEvent)>
    ) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
        let device = queue.device
        let slotCount = max(1, format.slot)
        let library = try device.makeDefaultLibrary(bundle: .module)
        let constant = MTLFunctionConstantValues()
        let mCount = UInt32(m)
        let nCount = UInt32(n)
        let gfValue: Float32 = 1e-3
        let dtValue: Float32 = 1e-2
        withUnsafeBytes(of: mCount) { if let p = $0.baseAddress { constant.setConstantValue(p, type: .uint, index: 0) } }
        withUnsafeBytes(of: nCount) { if let p = $0.baseAddress { constant.setConstantValue(p, type: .uint, index: 1) } }
        // Matches NBody.metal: index 2 = Gf, index 3 = dt
        withUnsafeBytes(of: gfValue) { if let p = $0.baseAddress { constant.setConstantValue(p, type: .float, index: 2) } }
        withUnsafeBytes(of: dtValue) { if let p = $0.baseAddress { constant.setConstantValue(p, type: .float, index: 3) } }

        let kernelDescriptor = MTL4ComputePipelineDescriptor()
        do {
            let basical = MTL4LibraryFunctionDescriptor()
            basical.library = library
            basical.name = "nbody2Dc"
            let special = MTL4SpecializedFunctionDescriptor()
            special.functionDescriptor = basical
            special.constantValues = constant
            kernelDescriptor.computeFunctionDescriptor = special
        }
        let kernel = try compiler.makeComputePipelineState(descriptor: kernelDescriptor)

        let renderDescriptor = MTL4RenderPipelineDescriptor()
        renderDescriptor.colorAttachments[0].pixelFormat = format.output
        renderDescriptor.colorAttachments[0].blendingState = .disabled
        do {
            let basical = MTL4LibraryFunctionDescriptor()
            basical.library = library
            basical.name = "nbody2Dv"
            let special = MTL4SpecializedFunctionDescriptor()
            special.functionDescriptor = basical
            special.constantValues = constant
            renderDescriptor.vertexFunctionDescriptor = special
        }
        do {
            let basical = MTL4LibraryFunctionDescriptor()
            basical.library = library
            basical.name = "nbody2Df"
            renderDescriptor.fragmentFunctionDescriptor = basical
        }
        let render = try compiler.makeRenderPipelineState(descriptor: renderDescriptor)

        var tables: [any MTL4ArgumentTable] = []
        tables.reserveCapacity(slotCount)
        for _ in 0..<slotCount {
            let arg = try device.makeArgumentTable(descriptor: .init(maxBufferCount: 6))
            arg.setAddress(x.gpuAddress, index: 0)
            arg.setAddress(y.gpuAddress, index: 1)
            arg.setAddress(w.gpuAddress, index: 2)
            arg.setAddress(z.gpuAddress, index: 3)
            arg.setAddress(z.gpuAddress + UInt64(MemoryLayout<Float32>.stride * (m * n)), index: 4)
            arg.setAddress(z.gpuAddress + UInt64(MemoryLayout<Float32>.stride * (m * n * 2)), index: 5)
            tables.append(arg)
        }

        for k in 0..<m {
            let px = x.contents().advanced(by: MemoryLayout<Float32>.stride * n * k)
            let py = y.contents().advanced(by: MemoryLayout<Float32>.stride * n * k)
            px.storeBytes(of: Float32.random(in: -1 ... 1), as: Float32.self)
            py.storeBytes(of: Float32.random(in: -1 ... 1), as: Float32.self)
            for t in 1..<n {
                let prevX = px.load(fromByteOffset: MemoryLayout<Float32>.stride * (t - 1), as: Float32.self)
                let prevY = py.load(fromByteOffset: MemoryLayout<Float32>.stride * (t - 1), as: Float32.self)
                px.storeBytes(of: prevX + Float32.random(in: -1e-2 ... 1e-2), toByteOffset: MemoryLayout<Float32>.stride * t, as: Float32.self)
                py.storeBytes(of: prevY + Float32.random(in: -1e-2 ... 1e-2), toByteOffset: MemoryLayout<Float32>.stride * t, as: Float32.self)
            }
        }

        let residency = try device.makeResidencySet(descriptor: .init())
        residency.addAllocations([x, y, z, w])
        residency.commit()
        queue.addResidencySet(residency)

        let clock = Mutex(NBodySimClock())
        let nominalInterval = format.interval > 0 ? format.interval : (1.0 / 60.0)
        let bodyCount = m
        let trailLength = n
        nonisolated(unsafe) let retainedBuffers: [any MTLBuffer] = [x, y, z, w]
        nonisolated(unsafe) let retainedStepBuf = w
        nonisolated(unsafe) let retainedResidency = residency
        nonisolated(unsafe) let slotTables = tables
        let computePSO = kernel
        let renderPSO = render

        return { cursor, commandBuffer, target in
            _ = (retainedBuffers, retainedResidency)
            let slot = ((cursor.slot % slotCount) + slotCount) % slotCount
            let table = slotTables[slot]

            let stepsToRun: (start: Int, count: Int) = clock.withLock { s in
                let substeps: Int
                if let prev = s.lastTimestamp, cursor.timestamp > prev {
                    let elapsed = min(cursor.timestamp - prev, nominalInterval * 4.0)
                    substeps = max(1, Int((elapsed / nominalInterval).rounded()))
                } else {
                    substeps = 1
                }
                s.lastTimestamp = cursor.timestamp
                let start = s.stepIndex
                s.stepIndex = (s.stepIndex + substeps) % trailLength
                return (start, substeps)
            }

            let execWidth = max(1, computePSO.threadExecutionWidth)
            let groups = MTLSize(width: (bodyCount + execWidth - 1) / execWidth, height: 1, depth: 1)
            let threads = MTLSize(width: execWidth, height: 1, depth: 1)

            if let encoder = commandBuffer.makeComputeCommandEncoder() {
                encoder.setComputePipelineState(computePSO)
                for i in 0..<stepsToRun.count {
                    let step = (stepsToRun.start + i) % trailLength
                    table.setAddress(retainedStepBuf.gpuAddress + UInt64(MemoryLayout<UInt32>.stride * step), index: 2)
                    encoder.barrier(afterQueueStages: .all, beforeStages: .dispatch)
                    encoder.setArgumentTable(table)
                    encoder.dispatchThreadgroups(threadgroupsPerGrid: groups, threadsPerThreadgroup: threads)
                }
                encoder.endEncoding()
            }

            let latestStep = (stepsToRun.start + stepsToRun.count - 1) % trailLength
            table.setAddress(retainedStepBuf.gpuAddress + UInt64(MemoryLayout<UInt32>.stride * latestStep), index: 2)

            let descriptor = MTL4RenderPassDescriptor()
            descriptor.colorAttachments[0].texture = target
            descriptor.colorAttachments[0].storeAction = .store
            descriptor.colorAttachments[0].loadAction = .clear
            descriptor.colorAttachments[0].clearColor = .init()
            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) {
                encoder.barrier(afterQueueStages: .dispatch, beforeStages: .vertex)
                encoder.setRenderPipelineState(renderPSO)
                encoder.setArgumentTable(table, stages: .vertex)
                encoder.drawPrimitives(primitiveType: .lineStrip, vertexStart: 0, vertexCount: trailLength, instanceCount: bodyCount)
                encoder.endEncoding()
            }
        }
    }
}
