//
//  Point.swift
//  MUGE
//
//  Created by Kota on 5/28/26.
//

@preconcurrency import Artwork
@preconcurrency import Metal
import simd

public struct Point: Sendable, Equatable {
    public var position: SIMD2<Float64>

    @inlinable
    public init(_ position: SIMD2<Float64>) {
        self.position = position
    }

    @inlinable
    public init(x: Float64, y: Float64) {
        position = .init(x, y)
    }
}

extension Point {
    @usableFromInline
    enum Error: Swift.Error {
        case noBufferAllocated
    }
}

extension Point {
    public struct Kernel: @unchecked Sendable {
        @usableFromInline let state: any MTLRenderPipelineState
        @usableFromInline let extra: any MTLBuffer
        @usableFromInline let table: any MTL4ArgumentTable
    }
}

extension Point.Kernel {
    @usableFromInline
    init(instance count: Int, as format: MTLPixelFormat, with compiler: any MTL4Compiler, in residency: any MTLResidencySet) throws {
        let device = compiler.device
        let safeCount = max(0, count)
        let library = try device.makeDefaultLibrary(bundle: .module)
        let descriptor = MTL4MeshRenderPipelineDescriptor()
        let meshFn = MTL4LibraryFunctionDescriptor()
        meshFn.library = library
        meshFn.name = "point_square_ms"
        descriptor.meshFunctionDescriptor = meshFn

        let fragFn = MTL4LibraryFunctionDescriptor()
        fragFn.library = library
        fragFn.name = "point_circle_fs"
        descriptor.fragmentFunctionDescriptor = fragFn

        descriptor.colorAttachments[0].pixelFormat = format
        descriptor.colorAttachments[0].blendingState = .disabled
        state = try compiler.makeRenderPipelineState(descriptor: descriptor)

        let headerStride = MemoryLayout<SIMD4<UInt32>>.stride
        let attrBytes = MemoryLayout<SIMD4<Float32>>.stride * max(1, safeCount)
        guard let allocated = device.makeBuffer(length: headerStride + attrBytes, options: .storageModeShared) else {
            throw Point.Error.noBufferAllocated
        }
        extra = allocated
        extra.contents().storeBytes(of: SIMD4<UInt32>(UInt32(safeCount), 1, 1, 1), toByteOffset: 0, as: SIMD4<UInt32>.self)
        let attrPtr = UnsafeMutableRawBufferPointer(
            start: extra.contents().advanced(by: headerStride),
            count: attrBytes
        )
        attrPtr.initializeMemory(as: SIMD4<Float32>.self, repeating: SIMD4<Float32>(1, 1, 1, 5e-3))

        table = try device.makeArgumentTable(descriptor: .init(maxBufferCount: 3))
        table.setAddress(extra.gpuAddress + UInt64(headerStride), index: 1)
        table.setAddress(extra.gpuAddress, index: 2)
        residency.addAllocation(extra)
    }
}

extension Point.Kernel {
    @usableFromInline
    package struct Radius {
        @usableFromInline let base: any MTLBuffer
    }

    @usableFromInline
    package var radius: Radius {
        _read {
            yield .init(base: extra)
        }
    }
}

extension Point.Kernel.Radius: RandomAccessCollection & MutableCollection {
    @inlinable
    package var count: Int {
        Int(base.contents().load(fromByteOffset: 0, as: UInt32.self))
    }

    @inlinable
    package var startIndex: Int { 0 }

    @inlinable
    package var endIndex: Int { count }

    @inlinable
    package subscript(position: Int) -> Float32 {
        get {
            let offset = MemoryLayout<SIMD4<UInt32>>.stride + MemoryLayout<SIMD4<Float32>>.stride * position
            return base.contents().load(fromByteOffset: offset, as: SIMD4<Float32>.self).w
        }
        nonmutating set {
            let offset = MemoryLayout<SIMD4<UInt32>>.stride + MemoryLayout<SIMD4<Float32>>.stride * position
            var current = base.contents().load(fromByteOffset: offset, as: SIMD4<Float32>.self)
            current.w = newValue
            base.contents().storeBytes(of: current, toByteOffset: offset, as: SIMD4<Float32>.self)
        }
    }
}

extension Point.Kernel {
    @usableFromInline
    package struct Colour {
        @usableFromInline let base: any MTLBuffer
    }

    @usableFromInline
    package var colour: Colour {
        _read {
            yield .init(base: extra)
        }
    }
}

extension Point.Kernel {
    @inlinable
    func render(buffer: any MTLBuffer, to descriptor: MTL4RenderPassDescriptor, with mtlCommandBuffer: any MTL4CommandBuffer) {
        let count = extra.contents().load(fromByteOffset: 0, as: UInt32.self)
        guard count > 0, let encoder = mtlCommandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            return
        }
        defer { encoder.endEncoding() }
        encoder.barrier(afterQueueStages: .all, beforeStages: .fragment)
        encoder.setRenderPipelineState(state)
        encoder.setArgumentTable(table, stages: .mesh)
        encoder.drawMeshThreadgroups(
            threadgroupsPerGrid: .init(width: Int(count), height: 1, depth: 1),
            threadsPerObjectThreadgroup: .init(width: 1, height: 1, depth: 1),
            threadsPerMeshThreadgroup: .init(width: 4, height: 1, depth: 1)
        )
    }
}

extension Point {
    @usableFromInline
    struct Preview<RawValue>: RawRepresentable & Sendable where RawValue: Collection & Sendable, RawValue.Element == SIMD2<Float64> {
        @usableFromInline let rawValue: RawValue

        @inlinable
        init(rawValue: RawValue) {
            self.rawValue = rawValue
        }
    }
}

extension Point.Preview: Artwork {
    @inlinable
    func callAsFunction(
        as format: Format,
        on queue: any MTL4CommandQueue,
        using compiler: any MTL4Compiler,
        with events: some Signal<(SIMD2<Double>, GestureEvent)>
    ) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
        guard !rawValue.isEmpty else {
            return { _, _, _ in }
        }
        let device = queue.device
        let residency = try device.makeResidencySet(descriptor: .init())
        let buffer = try rawValue.mtlBuffer(for: device)
        let kernel = try Point.Kernel(instance: rawValue.count, as: format.output, with: compiler, in: residency)
        kernel.table.setAddress(buffer.gpuAddress, index: 0)
        residency.addAllocation(buffer)
        residency.commit()
        queue.addResidencySet(residency)

        nonisolated(unsafe) let retainedBuffer = buffer
        nonisolated(unsafe) let retainedResidency = residency

        return { [kernel] _, commandBuffer, target in
            _ = retainedResidency
            let descriptor = MTL4RenderPassDescriptor()
            descriptor.colorAttachments[0].texture = target
            descriptor.colorAttachments[0].storeAction = .store
            descriptor.colorAttachments[0].loadAction = .load
            descriptor.colorAttachments[0].clearColor = .init()
            kernel.render(buffer: retainedBuffer, to: descriptor, with: commandBuffer)
        }
    }
}

extension Collection where Self: Sendable, Element == SIMD2<Float64> {
    @inlinable
    package func mtlBuffer(for device: any MTLDevice) throws -> any MTLBuffer {
        let byteLength = Swift.max(MemoryLayout<SIMD2<Float32>>.stride, MemoryLayout<SIMD2<Float32>>.stride * count)
        guard let allocated = device.makeBuffer(length: byteLength, options: .storageModeShared) else {
            throw Point.Error.noBufferAllocated
        }
        let converted = map(SIMD2<Float32>.init)
        converted.withUnsafeBytes { raw in
            if let base = raw.baseAddress, raw.count > 0 {
                allocated.contents().copyMemory(from: base, byteCount: raw.count)
            }
        }
        return allocated
    }

    public var artwork: some Artwork {
        Point.Preview(rawValue: self)
    }
}

extension Point {
    public struct Style: Sendable, Equatable {
        public var color: SIMD4<Float32>
        public var radius: Float32

        @inlinable
        public init(color: SIMD4<Float32> = .one, radius: Float32 = 5) {
            self.color = color
            self.radius = radius
        }
    }
}

extension Point.Style {
    public static let editorDefault = Point.Style(color: .init(1.0, 0.82, 0.28, 1.0), radius: 5)
}

extension Point {
    public struct Renderer: Artwork {
        public var points: [Point]
        public var style: Style

        @inlinable
        public init(point: Point, style: Style = .init()) {
            self.points = [point]
            self.style = style
        }

        @inlinable
        public init(points: [Point], style: Style = .init()) {
            self.points = points
            self.style = style
        }

        public func callAsFunction(
            as format: Format,
            on queue: any MTL4CommandQueue,
            using compiler: any MTL4Compiler,
            with events: some Signal<(SIMD2<Float64>, GestureEvent)>
        ) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
            guard !points.isEmpty else {
                return { _, _, _ in }
            }

            let device = queue.device
            let slotCount = max(1, format.slot)
            let library = try device.makeDefaultLibrary(bundle: .module)

            let pipelineDescriptor = MTL4MeshRenderPipelineDescriptor()
            pipelineDescriptor.colorAttachments[0].pixelFormat = format.output
            pipelineDescriptor.colorAttachments[0].blendingState = .disabled
            pipelineDescriptor.maxTotalThreadsPerMeshThreadgroup = 64
            pipelineDescriptor.meshThreadgroupSizeIsMultipleOfThreadExecutionWidth = true
            do {
                let mesh = MTL4LibraryFunctionDescriptor()
                mesh.library = library
                mesh.name = "pointMesh"
                pipelineDescriptor.meshFunctionDescriptor = mesh

                let fragment = MTL4LibraryFunctionDescriptor()
                fragment.library = library
                fragment.name = "pointFragment"
                pipelineDescriptor.fragmentFunctionDescriptor = fragment
            }
            let pipeline = try compiler.makeRenderPipelineState(descriptor: pipelineDescriptor)
            let meshThreadExecutionWidth = max(pipeline.meshThreadExecutionWidth, 1)

            let pointCount = points.count
            let sceneStride = 256
            guard let pointBuffer = device.makeBuffer(
                length: MemoryLayout<Uniforms>.stride * pointCount,
                options: .storageModeShared
            ),
            let sceneBuffer = device.makeBuffer(
                length: sceneStride * slotCount,
                options: .storageModeShared
            ) else {
                throw Error.noBufferAllocated
            }

            let uniforms = points.map(Uniforms.init(point:))
            uniforms.withUnsafeBytes { bytes in
                if let baseAddress = bytes.baseAddress {
                    pointBuffer.contents().copyMemory(from: baseAddress, byteCount: bytes.count)
                }
            }

            var builtTables: [any MTL4ArgumentTable] = []
            builtTables.reserveCapacity(slotCount)
            for slot in 0..<slotCount {
                let tableDescriptor = MTL4ArgumentTableDescriptor()
                tableDescriptor.maxBufferBindCount = 2
                let table = try device.makeArgumentTable(descriptor: tableDescriptor)
                table.setAddress(pointBuffer.gpuAddress, index: 0)
                table.setAddress(sceneBuffer.gpuAddress + UInt64(slot * sceneStride), index: 1)
                builtTables.append(table)
            }

            let residency = try device.makeResidencySet(descriptor: .init())
            residency.addAllocations([pointBuffer, sceneBuffer])
            residency.commit()
            queue.addResidencySet(residency)

            let style = self.style
            let pso = pipeline
            nonisolated(unsafe) let retainedPointBuffer = pointBuffer
            nonisolated(unsafe) let retainedSceneBuffer = sceneBuffer
            nonisolated(unsafe) let retainedResidency = residency
            nonisolated(unsafe) let tables = builtTables

            return { [style] cursor, commandBuffer, target in
                _ = (retainedPointBuffer, retainedResidency)
                let slot = ((cursor.slot % slotCount) + slotCount) % slotCount
                let scene = SceneUniforms(
                    style: style,
                    viewportSize: .init(Float32(target.width), Float32(target.height)),
                    pointCount: UInt32(pointCount)
                )
                retainedSceneBuffer.contents().storeBytes(
                    of: scene,
                    toByteOffset: slot * sceneStride,
                    as: SceneUniforms.self
                )

                let descriptor = MTL4RenderPassDescriptor()
                descriptor.colorAttachments[0].texture = target
                descriptor.colorAttachments[0].loadAction = .load
                descriptor.colorAttachments[0].storeAction = .store

                guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
                    return
                }
                encoder.barrier(afterQueueStages: .all, beforeStages: .fragment)
                encoder.setRenderPipelineState(pso)
                encoder.setArgumentTable(tables[slot], stages: [.mesh, .fragment])
                encoder.drawMeshThreadgroups(
                    threadgroupsPerGrid: .init(width: pointCount, height: 1, depth: 1),
                    threadsPerObjectThreadgroup: .init(width: 1, height: 1, depth: 1),
                    threadsPerMeshThreadgroup: .init(width: meshThreadExecutionWidth, height: 1, depth: 1)
                )
                encoder.endEncoding()
            }
        }
    }

    @inlinable
    public func artwork(style: Style = .init()) -> Renderer {
        .init(point: self, style: style)
    }
}

extension Point {
    @usableFromInline
    struct Uniforms {
        @usableFromInline var position: SIMD4<Float32>

        @inlinable
        init(point: Point) {
            position = .init(Float32(point.position.x), Float32(point.position.y), 0, 0)
        }
    }

    @usableFromInline
    struct SceneUniforms {
        @usableFromInline var color: SIMD4<Float32>
        @usableFromInline var metrics: SIMD4<Float32>
        @usableFromInline var counts: SIMD4<UInt32>

        @inlinable
        init(style: Style, viewportSize: SIMD2<Float32>, pointCount: UInt32) {
            color = style.color
            metrics = .init(style.radius, viewportSize.x, viewportSize.y, 0)
            counts = .init(pointCount, 0, 0, 0)
        }
    }
}

extension Collection where Element == Point {
    @inlinable
    public func artwork(style: Point.Style = .init()) -> Point.Renderer {
        .init(points: Array(self), style: style)
    }
}

extension Point {
    public static let preview = Point(x: 0.5, y: 0.5)
}
