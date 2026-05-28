//
//  Bézier.swift
//  MUGE
//
//  Created by Kota on 5/28/26.
//

@preconcurrency import Artwork
@preconcurrency import Metal
import Accelerate
import simd

public struct Bezier: Sendable, Equatable {
    public var start: SIMD2<Float64>
    public var control0: SIMD2<Float64>
    public var control1: SIMD2<Float64>
    public var end: SIMD2<Float64>

    @inlinable
    public init(start: SIMD2<Float64>, control0: SIMD2<Float64>, control1: SIMD2<Float64>, end: SIMD2<Float64>) {
        self.start = start
        self.control0 = control0
        self.control1 = control1
        self.end = end
    }
}

extension Bezier {
    public struct Style: Sendable, Equatable {
        public var strokeColor: SIMD4<Float32>
        public var strokeWidth: Float32

        @inlinable
        public init(strokeColor: SIMD4<Float32> = .one, strokeWidth: Float32 = 2) {
            self.strokeColor = strokeColor
            self.strokeWidth = strokeWidth
        }
    }
}

extension Bezier.Style {
    public static let editorDefault = Bezier.Style(strokeColor: .init(0.92, 0.94, 1, 1), strokeWidth: 3)
}

extension Bezier {
    public var length: Float64 {
        arcLength(from: 0, to: 1)
    }

    public func split(at t: Float64) -> (left: Bezier, right: Bezier) {
        let t = clippedParameter(t)
        let p01 = interpolate(start, control0, at: t)
        let p12 = interpolate(control0, control1, at: t)
        let p23 = interpolate(control1, end, at: t)
        let p012 = interpolate(p01, p12, at: t)
        let p123 = interpolate(p12, p23, at: t)
        let p0123 = interpolate(p012, p123, at: t)

        return (Bezier(start: start, control0: p01, control1: p012, end: p0123),
                Bezier(start: p0123, control0: p123, control1: p23, end: end))
    }

    public func splitByLength(into count: Int, tolerance: Float64 = 1.0e-6) -> [Bezier] {
        guard 0 < count else {
            return []
        }
        guard 1 < count else {
            return [self]
        }

        let totalLength = length
        guard totalLength > 0 else {
            return splitByParameter(into: count)
        }

        let absoluteTolerance = max(totalLength * tolerance, Float64.ulpOfOne)
        var boundaries: [Float64] = []
        boundaries.reserveCapacity(count - 1)
        var lowerBound = 0.0

        for index in 1..<count {
            let targetLength = totalLength * Float64(index) / Float64(count)
            var lower = lowerBound
            var upper = 1.0

            for _ in 0..<64 {
                let middle = 0.5 * (lower + upper)
                let middleLength = arcLength(from: 0, to: middle)
                if abs(middleLength - targetLength) <= absoluteTolerance {
                    lower = middle
                    upper = middle
                    break
                }
                if middleLength < targetLength {
                    lower = middle
                } else {
                    upper = middle
                }
            }

            let boundary = clippedParameter(0.5 * (lower + upper))
            boundaries.append(boundary)
            lowerBound = boundary
        }

        return split(at: boundaries)
    }

    @usableFromInline
    var fixedQuadratureLength: Float64 {
        fixedQuadratureLength(from: 0, to: 1)
    }

    @inlinable
    public func point(at t: Float64) -> SIMD2<Float64> {
        let u = 1 - t
        let uu = u * u
        let tt = t * t
        return uu * u * start + 3 * uu * t * control0 + 3 * u * tt * control1 + tt * t * end
    }

    @inlinable
    public func tangent(at t: Float64) -> SIMD2<Float64> {
        let u = 1 - t
        return 3 * u * u * (control0 - start) + 6 * u * t * (control1 - control0) + 3 * t * t * (end - control1)
    }

    private func split(at boundaries: [Float64]) -> [Bezier] {
        var result: [Bezier] = []
        result.reserveCapacity(boundaries.count + 1)

        var remaining = self
        var previous = 0.0
        for boundary in boundaries {
            let denominator = 1 - previous
            let localT = denominator > 0 ? (boundary - previous) / denominator : 1
            let split = remaining.split(at: localT)
            result.append(split.left)
            remaining = split.right
            previous = boundary
        }
        result.append(remaining)
        return result
    }

    private func splitByParameter(into count: Int) -> [Bezier] {
        let boundaries = (1..<count).map { Float64($0) / Float64(count) }
        return split(at: boundaries)
    }

    private func arcLength(from lower: Float64, to upper: Float64) -> Float64 {
        let lower = clippedParameter(lower)
        let upper = clippedParameter(upper)
        guard lower < upper else {
            return 0
        }

        let quadrature = Quadrature(integrator: .qag(pointsPerInterval: .sixtyOne, maxIntervals: 16),
                                    absoluteTolerance: 1.0e-7,
                                    relativeTolerance: 1.0e-6)
        let result = quadrature.integrate(over: lower...upper) { t in
            simd_length(tangent(at: t))
        }

        return switch result {
        case .success(let output):
            output.integralResult
        case .failure:
            fixedQuadratureLength(from: lower, to: upper)
        }
    }

    private func fixedQuadratureLength(from lower: Float64, to upper: Float64) -> Float64 {
        let nodes = SIMD4<Float64>(0.0694318442, 0.3300094782, 0.6699905218, 0.9305681558)
        let weights = SIMD4<Float64>(0.1739274226, 0.3260725774, 0.3260725774, 0.1739274226)
        let midpoint = 0.5 * (lower + upper)
        let halfWidth = 0.5 * (upper - lower)
        return halfWidth * (0..<4).reduce(0 as Float64) {
            $0 + weights[$1] * simd_length(tangent(at: midpoint + halfWidth * (2 * nodes[$1] - 1)))
        }
    }
}

private func clippedParameter(_ value: Float64) -> Float64 {
    min(max(value, 0), 1)
}

private func interpolate(_ lower: SIMD2<Float64>, _ upper: SIMD2<Float64>, at t: Float64) -> SIMD2<Float64> {
    fma(.init(repeating: t), upper - lower, lower)
}

extension Bezier {
    public struct Renderer: Artwork {
        public var bezier: Bezier
        public var style: Style

        @inlinable
        public init(bezier: Bezier, style: Style = .init()) {
            self.bezier = bezier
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
                mesh.name = "bezierCurveMesh"
                pipelineDescriptor.meshFunctionDescriptor = mesh

                let fragment = MTL4LibraryFunctionDescriptor()
                fragment.library = library
                fragment.name = "bezierCurveFragment"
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

            let bezier = self.bezier
            let style = self.style
            return { [bezier, style] _, commandBuffer, target in
                let uniforms = Uniforms(bezier: bezier, style: style, viewportSize: .init(Float32(target.width), Float32(target.height)))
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
        .init(bezier: self, style: style)
    }
}

extension Collection where Element == Bezier {
    @inlinable
    public func artwork(style: Bezier.Style = .init()) -> [Bezier.Renderer] {
        map { $0.artwork(style: style) }
    }
}

extension Bezier {
    @usableFromInline
    struct Uniforms {
        @usableFromInline var points01: SIMD4<Float32>
        @usableFromInline var points23: SIMD4<Float32>
        @usableFromInline var strokeColor: SIMD4<Float32>
        @usableFromInline var metrics: SIMD4<Float32>

        @inlinable
        init(bezier: Bezier, style: Style, viewportSize: SIMD2<Float32>) {
            points01 = .init(Float32(bezier.start.x), Float32(bezier.start.y), Float32(bezier.control0.x), Float32(bezier.control0.y))
            points23 = .init(Float32(bezier.control1.x), Float32(bezier.control1.y), Float32(bezier.end.x), Float32(bezier.end.y))
            strokeColor = style.strokeColor
            metrics = .init(viewportSize.x, viewportSize.y, style.strokeWidth, 0)
        }
    }
}

extension Bezier {
    public static let preview = Bezier(start: .init(0.12, 0.18),
                                       control0: .init(0.22, 0.92),
                                       control1: .init(0.78, 0.08),
                                       end: .init(0.88, 0.82))

    public static let previewStyle = Style(strokeColor: .init(0.95, 0.96, 1, 1), strokeWidth: 3)
}
