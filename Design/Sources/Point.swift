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
        public var point: Point
        public var style: Style

        @inlinable
        public init(point: Point, style: Style = .init()) {
            self.point = point
            self.style = style
        }

        public func callAsFunction(as format: MTLPixelFormat, on queue: any MTL4CommandQueue, signal: some Publisher<(SIMD2<Float64>, any Gesture), Never>) throws -> @Sendable (CFTimeInterval, any MTL4CommandBuffer, any MTLTexture) -> Void {
            let device = queue.device
            let compiler = try device.makeCompiler(descriptor: .init())
            let library = try device.makeDefaultLibrary(bundle: .module)

            let pipelineDescriptor = MTL4MeshRenderPipelineDescriptor()
            pipelineDescriptor.colorAttachments[0].pixelFormat = format
            pipelineDescriptor.colorAttachments[0].blendingState = .disabled
            pipelineDescriptor.maxTotalThreadsPerMeshThreadgroup = 64
            pipelineDescriptor.requiredThreadsPerMeshThreadgroup = .init(width: 64, height: 1, depth: 1)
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

            let uniform = device.makeBuffer(length: MemoryLayout<Uniforms>.stride, options: .storageModeShared).unsafelyUnwrapped
            let tableDescriptor = MTL4ArgumentTableDescriptor()
            tableDescriptor.maxBufferBindCount = 1
            let table = try device.makeArgumentTable(descriptor: tableDescriptor)
            table.setAddress(uniform.gpuAddress, index: 0)

            let residency = try device.makeResidencySet(descriptor: .init())
            residency.addAllocation(uniform)
            residency.commit()
            queue.addResidencySet(residency)

            let point = self.point
            let style = self.style
            return { [point, style] _, commandBuffer, target in
                let uniforms = Uniforms(point: point, style: style, viewportSize: .init(Float32(target.width), Float32(target.height)))
                uniform.contents().storeBytes(of: uniforms, as: Uniforms.self)

                let descriptor = MTL4RenderPassDescriptor()
                descriptor.colorAttachments[0].texture = target
                descriptor.colorAttachments[0].loadAction = .load
                descriptor.colorAttachments[0].storeAction = .store

                guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
                    return
                }
                encoder.setRenderPipelineState(pipeline)
                encoder.setArgumentTable(table, stages: [.mesh, .fragment])
                encoder.drawMeshThreadgroups(threadgroupsPerGrid: .init(width: 1, height: 1, depth: 1),
                                             threadsPerObjectThreadgroup: .init(width: 1, height: 1, depth: 1),
                                             threadsPerMeshThreadgroup: .init(width: 64, height: 1, depth: 1))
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
        @usableFromInline var color: SIMD4<Float32>
        @usableFromInline var metrics: SIMD4<Float32>

        @inlinable
        init(point: Point, style: Style, viewportSize: SIMD2<Float32>) {
            position = .init(Float32(point.position.x), Float32(point.position.y), 0, 0)
            color = style.color
            metrics = .init(style.radius, viewportSize.x, viewportSize.y, 0)
        }
    }
}

extension Collection where Element == Point {
    @inlinable
    public func artwork(style: Point.Style = .init()) -> [Point.Renderer] {
        map { $0.artwork(style: style) }
    }
}

extension Point {
    public static let preview = Point(x: 0.5, y: 0.5)
}
