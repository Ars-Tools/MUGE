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
    public struct Kernel {
        @usableFromInline let state: MTLRenderPipelineState
        @usableFromInline let extra: MTLBuffer
        @usableFromInline let table: MTL4ArgumentTable
    }
}
extension Point.Kernel {
    @usableFromInline
    init(instance count: Int, as format: MTLPixelFormat, with compiler: MTL4Compiler, in residency: MTLResidencySet) throws {
        let device = compiler.device
        let library = try device.makeDefaultLibrary(bundle: .module)
        let descriptor = MTL4MeshRenderPipelineDescriptor()
        descriptor.meshFunctionDescriptor = MTL4LibraryFunctionDescriptor()
        if case.some(let descriptor) = descriptor.meshFunctionDescriptor as?MTL4LibraryFunctionDescriptor {
            descriptor.library = library
            descriptor.name = "point_square_ms"
        }
        descriptor.fragmentFunctionDescriptor = MTL4LibraryFunctionDescriptor()
        if case.some(let descriptor) = descriptor.fragmentFunctionDescriptor as?MTL4LibraryFunctionDescriptor {
            descriptor.library = library
            descriptor.name = "point_circle_fs"
        }
        descriptor.colorAttachments[0].pixelFormat = format
        descriptor.colorAttachments[0].blendingState = .disabled
        state = try compiler.makeRenderPipelineState(descriptor: descriptor)
        extra = switch device.makeBuffer(length: MemoryLayout<SIMD4<Float32>>.stride * count + MemoryLayout<SIMD4<UInt32>>.stride, options: .storageModeShared) {
        case.some(let allocated):
            allocated
        case.none:
            throw Point.Error.noBufferAllocated
        }
        extra.withUnsafeMutableRawBufferPointer {
            $0.initializeMemory(as: SIMD4<Float32>.self, repeating: .init(.init(repeating: 1), 5e-3))
            $0.storeBytes(of: SIMD4<UInt32>(.init(count), 1, 1, 1), as: SIMD4<UInt32>.self)
        }
        table = try device.makeArgumentTable(descriptor: .init(maxBufferCount: 3))
        table.setAddress(extra.gpuAddress + .init(1 * MemoryLayout<SIMD4<UInt32>>.stride), index: 1)
        table.setAddress(extra.gpuAddress + .init(0 * MemoryLayout<SIMD4<UInt32>>.stride), index: 2)
        residency.addAllocation(extra)
    }
}
extension Point.Kernel {
    @usableFromInline
    package struct Radius {
        @usableFromInline let base: MTLBuffer
    }
    @usableFromInline
    package var radius: Radius {
        _read {
            yield.init(base: extra)
        }
    }
}
extension Point.Kernel.Radius: RandomAccessCollection & MutableCollection {
    @inlinable
    package var count: Int { base.contents().load(as: MTLSize.self).width }
    @inlinable
    package var startIndex: Int { 0 }
    @inlinable
    package var endIndex: Int { count }
    @inlinable
    package subscript(position: Int) -> Float32 {
        get {
            base.withUnsafeMutableRawBufferPointer {
                $0.load(fromByteOffset: MemoryLayout<SIMD4<Float32>>.stride * position, as: SIMD4<Float32>.self).w
            }
        }
        nonmutating set {
            
        }
    }
}
extension Point.Kernel {
    @usableFromInline
    package struct Colour {
        @usableFromInline let base: MTLBuffer
    }
    @usableFromInline
    package var colour: Colour {
        _read {
            yield.init(base: extra)
        }
    }
}
extension Point.Kernel {
    @inlinable
    func render(buffer: MTLBuffer, to descriptor: MTL4RenderPassDescriptor, with mtlCommandBuffer: MTL4CommandBuffer) {
        switch mtlCommandBuffer.makeRenderCommandEncoder(descriptor: descriptor) {
        case.some(let encoder):
            defer {
                encoder.endEncoding()
            }
            encoder.setRenderPipelineState(state)
            encoder.setArgumentTable(table, stages: .mesh)
            let x = extra.contents().load(as: UInt32.self)
            encoder.drawMeshThreadgroups(threadgroupsPerGrid: .init(width: .init(x), height: 1, depth: 1),
                                         threadsPerObjectThreadgroup: .init(width: 1, height: 1, depth: 1),
                                         threadsPerMeshThreadgroup: .init(width: 4, height: 1, depth: 1))
//            encoder.drawMeshThreads(threadsPerGrid: .init(width: .init(4 * x), height: 1, depth: 1),
//                                    threadsPerObjectThreadgroup: .init(width: 1, height: 1, depth: 1),
//                                    threadsPerMeshThreadgroup: .init(width: 4, height: 1, depth: 1))
        case.none:
            break
        }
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
    func callAsFunction(as format: Format, on queue: MTL4CommandQueue, with events: some Publisher<(SIMD2<Double>, any Gesture), Never>) throws -> @Sendable (Cursor, MTL4CommandBuffer, MTLTexture) -> Void {
        let device = queue.device
        let residency = try device.makeResidencySet(descriptor: .init())
        let buffer = try rawValue.mtlBuffer(for: device)
        print(buffer.withUnsafeMutableRawBufferPointer {
            $0.withMemoryRebound(to: SIMD2<Float32>.self, Array.init)
        })
        let kernel = try Point.Kernel(instance: rawValue.count, as: format.output, with: device.defaultCompiler(), in: residency)
        kernel.table.setAddress(buffer.gpuAddress, index: 0)
        residency.addAllocation(buffer)
        queue.addResidencySet(residency)
        return {
            let descriptor = MTL4RenderPassDescriptor()
            descriptor.colorAttachments[0].texture = $2
            descriptor.colorAttachments[0].storeAction = .store
            descriptor.colorAttachments[0].loadAction = .load
            descriptor.colorAttachments[0].clearColor = .init()
            kernel.render(buffer: buffer, to: descriptor, with: $1)
        }
    }
}

extension Collection where Self: Sendable, Element == SIMD2<Float64> {
    @inlinable
    package func mtlBuffer(for device: MTLDevice) throws -> MTLBuffer {
        switch device.makeBuffer(length: MemoryLayout<SIMD2<Float32>>.stride * count, options: .storageModeShared) {
        case.some(let allocated) where count == allocated.withUnsafeMutableRawBufferPointer(\.self).initializeMemory(as: SIMD2<Float32>.self, fromContentsOf: map(SIMD2<Float32>.init)).count:
            allocated
        case.some,.none:
            throw Point.Error.noBufferAllocated
        }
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

        public func callAsFunction(as format: Format, on queue: any MTL4CommandQueue, with events: some Publisher<(SIMD2<Float64>, any Gesture), Never>) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
            guard !points.isEmpty else {
                return { _, _, _ in }
            }

            let device = queue.device
            let compiler = try device.makeCompiler(descriptor: .init())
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
            let objectThreadExecutionWidth = max(pipeline.objectThreadExecutionWidth, 1)
            let meshThreadExecutionWidth = max(pipeline.meshThreadExecutionWidth, 1)

            let pointCount = points.count
            let dispatchedPointCount = ((pointCount + objectThreadExecutionWidth - 1) / objectThreadExecutionWidth) * objectThreadExecutionWidth
            let pointBuffer = device.makeBuffer(length: MemoryLayout<Uniforms>.stride * pointCount, options: .storageModeShared).unsafelyUnwrapped
            let sceneBuffer = device.makeBuffer(length: MemoryLayout<SceneUniforms>.stride, options: .storageModeShared).unsafelyUnwrapped
            let tableDescriptor = MTL4ArgumentTableDescriptor()
            tableDescriptor.maxBufferBindCount = 2
            let table = try device.makeArgumentTable(descriptor: tableDescriptor)
            table.setAddress(pointBuffer.gpuAddress, index: 0)
            table.setAddress(sceneBuffer.gpuAddress, index: 1)

            let uniforms = points.map(Uniforms.init(point:))
            uniforms.withUnsafeBytes { bytes in
                guard let baseAddress = bytes.baseAddress else {
                    return
                }
                pointBuffer.contents().copyMemory(from: baseAddress, byteCount: bytes.count)
            }

            let residency = try device.makeResidencySet(descriptor: .init())
            residency.addAllocations([pointBuffer, sceneBuffer])
            residency.commit()
            queue.addResidencySet(residency)

            let style = self.style
            return { [style] _, commandBuffer, target in
                let scene = SceneUniforms(style: style,
                                          viewportSize: .init(Float32(target.width), Float32(target.height)),
                                          pointCount: UInt32(pointCount))
                sceneBuffer.contents().storeBytes(of: scene, as: SceneUniforms.self)

                let descriptor = MTL4RenderPassDescriptor()
                descriptor.colorAttachments[0].texture = target
                descriptor.colorAttachments[0].loadAction = .load
                descriptor.colorAttachments[0].storeAction = .store

                guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
                    return
                }
                encoder.setRenderPipelineState(pipeline)
                encoder.setArgumentTable(table, stages: [.mesh, .fragment])
                encoder.drawMeshThreadgroups(threadgroupsPerGrid: .init(width: dispatchedPointCount, height: 1, depth: 1),
                                             threadsPerObjectThreadgroup: .init(width: objectThreadExecutionWidth, height: 1, depth: 1),
                                             threadsPerMeshThreadgroup: .init(width: meshThreadExecutionWidth, height: 1, depth: 1))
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
