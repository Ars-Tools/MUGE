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

public enum Bézier: Sendable {
    public protocol CurveProtocol: Sendable {
        var p₀: SIMD2<Float64> { get set }
        var p₁: SIMD2<Float64> { get set }
        var p₂: SIMD2<Float64> { get set }
        var p₃: SIMD2<Float64> { get set }
    }
    public struct Curve: Bézier.CurveProtocol, BitwiseCopyable {
        public var p₀: SIMD2<Float64>
        public var p₁: SIMD2<Float64>
        public var p₂: SIMD2<Float64>
        public var p₃: SIMD2<Float64>
    }
}
extension Bézier.Curve {
    public static let preview: Self = .init(p₀: .init(-0.9, -0.9),
                                            p₁: .init(-0.9,  0.9),
                                            p₂: .init( 0.9,  0.9),
                                            p₃: .init( 0.9, -0.9))
    public static let previex: Self = .init(p₀: .init(-0.9, -0.9),
                                            p₁: .init( 0.9, -0.9),
                                            p₂: .init( 0.9,  0.9),
                                            p₃: .init(-0.9,  0.9))
}
extension Bézier.CurveProtocol {
    @inlinable
    package var 𝐩: simd_float4x2 {
        .init(columns: (.init(p₀), .init(p₁), .init(p₂), .init(p₃)))
    }
}
extension Bézier.CurveProtocol {
    @_disfavoredOverload
    @inlinable
    public func point(at t: some Sequence<Float64>) -> Array<SIMD2<Float64>> {
        let m = matrix_double4x2(p₀, 3 * p₁, 3 * p₂, p₃)
        return t.map { t in
            let s = 1 - t
            let t² = t * t
            let s² = s * s
            return m * SIMD4<Float64>(s² * s, s² * t, s * t², t * t²)
        }
    }
    @inlinable
    public func point(at t: some AccelerateBuffer<Float64>) -> Array<SIMD2<Float64>> {
        .init(unsafeUninitializedCapacity: 3 * t.count) {
            $1 = $0.withMemoryRebound(to: Float64.self) {
                let count = t.count
                
                vDSP.add(-1, t, result: &$0[2*count..<3*count])
                
                vDSP.square($0[2*count..<3*count], result: &$0[3*count..<4*count])
                vDSP.square(t, result: &$0[5*count..<6*count])
                
                vDSP.multiply($0[2*count..<3*count], $0[5*count..<6*count], result: &$0[4*count..<5*count])
                vDSP.multiply($0[2*count..<3*count], $0[3*count..<4*count], result: &$0[2*count..<3*count])
                vDSP.multiply(t, $0[3*count..<4*count], result: &$0[3*count..<4*count])
                vDSP.multiply(t, $0[5*count..<6*count], result: &$0[5*count..<6*count])
                
                dgemm_("N", "T",
                       withUnsafePointer(to: 2, \.self), withUnsafePointer(to: count, \.self), withUnsafePointer(to: 4, \.self),
                       withUnsafePointer(to: 1.0, \.self),
                       withUnsafeBytes(of: simd_double4x2(-p₀, 3 * p₁, -3 * p₂, p₃), \.self).withMemoryRebound(to: Float64.self, \.baseAddress), withUnsafePointer(to: MemoryLayout<SIMD2<Float64>>.stride / MemoryLayout<Float64>.stride, \.self),
                       $0.baseAddress.flatMap { $0.advanced(by: 2 * count) }, withUnsafePointer(to: count, \.self),
                       withUnsafePointer(to: 0.0, \.self),
                       $0.baseAddress.flatMap { $0.advanced(by: 0 * count) }, withUnsafePointer(to: 2, \.self))
                return count
            }
        }
    }
    @inlinable
    public func point(at t: Float64) -> SIMD2<Float64> {
        let s = 1 - t
        let t² = t * t
        let s² = s * s
        return matrix_double4x2(p₀, 3 * p₁, 3 * p₂, p₃) * SIMD4<Float64>(s² * s, s² * t, s * t², t * t²)
    }
    @inlinable
    func tangent(at τ: Float64) -> SIMD2<Float64> {
        let Δ = simd_double3x2(p₁, p₂, p₃) - simd_double3x2(p₀, p₁, p₂)
        let u = 1 - τ
        return 3 * Δ * SIMD3<Float64>(u * u, 2 * u * τ, τ * τ)
    }
    @inlinable
    func tangent_length(at τ: Float64) -> Float64 {
        simd_length(tangent(at: τ))
    }
    @inlinable
    func tangent(length: UnsafeBufferPointer<Float64>, result: UnsafeMutableBufferPointer<Float64>) {
        let count = length.count
        precondition(count <= result.count)
        withUnsafeTemporaryAllocation(of: Float64.self, capacity: 5 * count) {
            vDSP.add(-1, length[0..<count], result: &$0[3*count..<4*count])
            vDSP.square($0[3*count..<4*count], result: &$0[2*count..<3*count])
            vDSP.multiply(length[0..<count], $0[3*count..<4*count], result: &$0[3*count..<4*count])
            vDSP.square(length[0..<count], result: &$0[4*count..<5*count])
            dgemm_("N", "T",
                   withUnsafePointer(to: count, \.self),
                   withUnsafePointer(to: 2, \.self),
                   withUnsafePointer(to: 3, \.self),
                   withUnsafePointer(to: 3.0, \.self),
                   $0.baseAddress.flatMap { $0.advanced(by: 2 * count) }, withUnsafePointer(to: count, \.self),
                   withUnsafeBytes(of: simd_double3x2(p₁, 2 * p₁, p₃) - simd_double3x2(p₀, 2 * p₂, p₂), \.self).withMemoryRebound(to: Float64.self, \.baseAddress), withUnsafePointer(to: MemoryLayout<SIMD2<Float64>>.stride / MemoryLayout<Float64>.stride, \.self),
                   withUnsafePointer(to: 0.0, \.self),
                   $0.baseAddress.flatMap { $0.advanced(by: 0 * count) }, withUnsafePointer(to: count, \.self))
            vDSP.hypot($0[0*count..<1*count],
                       $0[1*count..<2*count],
                       result: &result[0..<count])
        }
//        withUnsafeTemporaryAllocation(of: Float64.self, capacity: 5 * count) {
//            guard case.some(let q) = query.baseAddress, case.some(let r) = result.baseAddress, case.some(let y) = $0.baseAddress else { return }
//            let x = y.advanced(by: 2 * count)
//            vDSP_vsaddD(q, 1, withUnsafePointer(to: -1.0, \.self), x, 1, .init(count))
//            vDSP_vmulD(x, 1, q, 1, x.advanced(by: count), 1, .init(count))
//            vDSP_vsqD(x, 1, x, 1, .init(count))
//            vDSP_vsqD(q, 1, x.advanced(by: 2 * count), 1, .init(count))
//            [p₁ - p₀, -2 * (p₂ - p₁), p₃ - p₂].withUnsafeBytes {
//                dgemm_("N", "T",
//                       withUnsafePointer(to: count, \.self),
//                       withUnsafePointer(to: 2, \.self),
//                       withUnsafePointer(to: 3, \.self),
//                       withUnsafePointer(to: 3.0, \.self),
//                       .some(x), withUnsafePointer(to: count, \.self),
//                       $0.withMemoryRebound(to: Float64.self, \.baseAddress), withUnsafePointer(to: 2, \.self),
//                       withUnsafePointer(to: 0.0, \.self),
//                       .some(y), withUnsafePointer(to: count, \.self))
//            }
//            vDSP_vdistD(y.advanced(by: 0 * count), 1,
//                        y.advanced(by: 1 * count), 1,
//                        r, 1,
//                        .init(count))
//        }
    }
    @inlinable
    func length(in range: ClosedRange<Float64>, integrator: Quadrature.Integrator = .qng) -> Float64 {
        switch Quadrature(integrator: integrator).integrate(over: range, integrand: tangent(length:result:)) {
        case.success(let output):
            output.integralResult
        case.failure:
            range.upperBound - range.lowerBound
        }
    }
    @inlinable
    public var length: Float64 {
        length(in: 0...1)
    }
}
extension Bézier {
    @usableFromInline
    static func RenderPipelineState(format: MTLPixelFormat, with compiler: some MTL4Compiler) throws -> some MTLRenderPipelineState {
        let library = try compiler.device.makeDefaultLibrary(bundle: .module)
        let descriptor = MTL4MeshRenderPipelineDescriptor()
//        descriptor.maxTotalThreadsPerMeshThreadgroup = 64
        descriptor.meshThreadgroupSizeIsMultipleOfThreadExecutionWidth = true
        descriptor.meshFunctionDescriptor = MTL4LibraryFunctionDescriptor()
        if case.some(let descriptor) = descriptor.meshFunctionDescriptor as?MTL4LibraryFunctionDescriptor {
            descriptor.library = library
            descriptor.name = "bezier_thin_vs"
        }
        descriptor.fragmentFunctionDescriptor = MTL4LibraryFunctionDescriptor()
        if case.some(let descriptor) = descriptor.fragmentFunctionDescriptor as?MTL4LibraryFunctionDescriptor {
            descriptor.library = library
            descriptor.name = "beier_thin_fs"
        }
        return try compiler.makeRenderPipelineState(descriptor: descriptor)
    }
}
extension Bézier {
    @usableFromInline
    enum Error: Swift.Error {
        case noBufferAllocated
        case noArgumentTableAllocated
    }
}
extension Bézier {
    @usableFromInline
    struct Kernel: Sendable {
        @usableFromInline let state: MTLRenderPipelineState
        @usableFromInline let extra: MTLBuffer
        @usableFromInline let table: MTL4ArgumentTable
    }
}
extension Bézier.Kernel {
    @usableFromInline
    init(instance count: Int, format: MTLPixelFormat, with compiler: MTL4Compiler, in residency: MTLResidencySet) throws {
        let library = try compiler.device.makeDefaultLibrary(bundle: .module)
        let descriptor = MTL4MeshRenderPipelineDescriptor()
        descriptor.colorAttachments[0].pixelFormat = format
        descriptor.maxTotalThreadsPerMeshThreadgroup = 64
        descriptor.meshThreadgroupSizeIsMultipleOfThreadExecutionWidth = true
        descriptor.meshFunctionDescriptor = MTL4LibraryFunctionDescriptor()
        if case.some(let descriptor) = descriptor.meshFunctionDescriptor as?MTL4LibraryFunctionDescriptor {
            descriptor.library = library
            descriptor.name = "bezier_thin_ms"
        }
        descriptor.fragmentFunctionDescriptor = MTL4LibraryFunctionDescriptor()
        if case.some(let descriptor) = descriptor.fragmentFunctionDescriptor as?MTL4LibraryFunctionDescriptor {
            descriptor.library = library
            descriptor.name = "bezier_thin_fs"
        }
        state = try compiler.makeRenderPipelineState(descriptor: descriptor)
        table = try compiler.device.makeArgumentTable(descriptor: .init(maxBufferCount: 2))
        extra = switch compiler.device.makeBuffer(length: MemoryLayout<SIMD4<Float16>>.stride * count, options: .storageModeShared) {
        case.some(let allocated):
            allocated
        case.none:
            throw Bézier.Error.noBufferAllocated
        }
        extra.withUnsafeMutableRawBufferPointer {
            $0.initializeMemory(as: SIMD4<Float16>.self, repeating: .init(repeating: 1))
        } as Void
        table.setAddress(extra.gpuAddress, index: 1)
        residency.addAllocation(extra)
    }
}
extension Bézier.Kernel {
    @inlinable
    func render(buffer: MTLBuffer, to descriptor: MTL4RenderPassDescriptor, with mtlCommandBuffer: MTL4CommandBuffer) {
        switch mtlCommandBuffer.makeRenderCommandEncoder(descriptor: descriptor) {
        case.some(let encoder):
            defer {
                encoder.endEncoding()
            }
            encoder.setRenderPipelineState(state)
            encoder.setArgumentTable(table, stages: .mesh)
            encoder.drawMeshThreadgroups(threadgroupsPerGrid: .init(width: count, height: 1, depth: 1),
                                         threadsPerObjectThreadgroup: .init(width: 1, height: 1, depth: 1),
                                         threadsPerMeshThreadgroup: .init(width: state.maxTotalThreadsPerMeshThreadgroup, height: 1, depth: 1))
        case.none:
            break
        }
    }
}
extension Bézier.Kernel: RandomAccessCollection {
    @inlinable
    var count: Int { extra.length / MemoryLayout<SIMD4<Float16>>.stride }
    @inlinable
    var startIndex: Int { 0 }
    @inlinable
    var endIndex: Int { count }
    @inlinable
    subscript(position: Int) -> SIMD4<Float16> {
        get {
            extra.contents().load(fromByteOffset: MemoryLayout<SIMD4<Float16>>.stride * position, as: SIMD4<Float16>.self)
        }
        nonmutating set {
            extra.contents().storeBytes(of: newValue, toByteOffset: MemoryLayout<SIMD4<Float16>>.stride * position, as: SIMD4<Float16>.self)
        }
    }
}

extension Bézier {
    @usableFromInline
    struct Preview<RawValue>: RawRepresentable where RawValue: Collection & Sendable, RawValue.Element: Bézier.CurveProtocol {
        @usableFromInline
        let rawValue: RawValue
        @inlinable
        init(rawValue: RawValue) {
            self.rawValue = rawValue
        }
    }
}

extension Bézier.Preview: Artwork {
    @inlinable
    func callAsFunction(as format: Format, on queue: any MTL4CommandQueue, with events: some Publisher<(SIMD2<Double>, any Gesture), Never>) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
        let device = queue.device
        let residency = try device.makeResidencySet(descriptor: .init())
        let buffer = try rawValue.mtlBuffer(for: device)
        let kernel = try Bézier.Kernel(instance: rawValue.count,
                                       format: format.output,
                                       with: device.defaultCompiler(),
                                       in: residency)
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

extension Collection where Self: Sendable, Element: Bézier.CurveProtocol {
    @inlinable
    func mtlBuffer(for device: MTLDevice) throws -> MTLBuffer {
        switch device.makeBuffer(length: MemoryLayout<float4x2>.stride * count, options: .storageModeShared) {
        case.some(let allocated) where count == allocated.withUnsafeMutableRawBufferPointer(\.self).initializeMemory(as: float4x2.self, fromContentsOf: map(\.𝐩)).count:
            allocated
        case.some, .none:
            throw Bézier.Error.noBufferAllocated
        }
    }
    public var artwork: some Artwork {
        Bézier.Preview(rawValue: self)
    }
}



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
        let t = simd_clamp(t, 0, 1)
        let ratio = SIMD2<Float64>(repeating: t)
        let p01 = simd_mix(start, control0, ratio)
        let p12 = simd_mix(control0, control1, ratio)
        let p23 = simd_mix(control1, end, ratio)
        let p012 = simd_mix(p01, p12, ratio)
        let p123 = simd_mix(p12, p23, ratio)
        let p0123 = simd_mix(p012, p123, ratio)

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

            let boundary = simd_clamp(0.5 * (lower + upper), 0, 1)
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
        let lower = simd_clamp(lower, 0, 1)
        let upper = simd_clamp(upper, 0, 1)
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
        let nodes = [0.0694318442, 0.3300094782, 0.6699905218, 0.9305681558]
        let weights = [0.1739274226, 0.3260725774, 0.3260725774, 0.1739274226]
        let midpoint = 0.5 * (lower + upper)
        let halfWidth = 0.5 * (upper - lower)
        return halfWidth * zip(weights, nodes).reduce(.zero as Float64) {
            $0 + $1.0 * simd_length(tangent(at: midpoint + halfWidth * (2 * $1.1 - 1)))
        }
    }
}

extension Bezier {
    public struct Renderer: Artwork {
        public var beziers: [Bezier]
        public var style: Style

        @inlinable
        public init(bezier: Bezier, style: Style = .init()) {
            self.beziers = [bezier]
            self.style = style
        }

        @inlinable
        public init(beziers: [Bezier], style: Style = .init()) {
            self.beziers = beziers
            self.style = style
        }

        public func callAsFunction(as format: Format, on queue: any MTL4CommandQueue, with events: some Publisher<(SIMD2<Float64>, any Gesture), Never>) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
            guard !beziers.isEmpty else {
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
                mesh.name = "bezierCurveMesh"
                pipelineDescriptor.meshFunctionDescriptor = mesh

                let fragment = MTL4LibraryFunctionDescriptor()
                fragment.library = library
                fragment.name = "bezierCurveFragment"
                pipelineDescriptor.fragmentFunctionDescriptor = fragment
            }
            let pipeline = try compiler.makeRenderPipelineState(descriptor: pipelineDescriptor)
            let objectThreadExecutionWidth = max(pipeline.objectThreadExecutionWidth, 1)
            let meshThreadExecutionWidth = max(pipeline.meshThreadExecutionWidth, 1)

            let bezierCount = beziers.count
            let dispatchedBezierCount = ((bezierCount + objectThreadExecutionWidth - 1) / objectThreadExecutionWidth) * objectThreadExecutionWidth
            let bezierBuffer = device.makeBuffer(length: MemoryLayout<Uniforms>.stride * bezierCount, options: .storageModeShared).unsafelyUnwrapped
            let sceneBuffer = device.makeBuffer(length: MemoryLayout<SceneUniforms>.stride, options: .storageModeShared).unsafelyUnwrapped
            let tableDescriptor = MTL4ArgumentTableDescriptor()
            tableDescriptor.maxBufferBindCount = 2
            let table = try device.makeArgumentTable(descriptor: tableDescriptor)
            table.setAddress(bezierBuffer.gpuAddress, index: 0)
            table.setAddress(sceneBuffer.gpuAddress, index: 1)

            let uniforms = beziers.map(Uniforms.init(bezier:))
            uniforms.withUnsafeBytes { bytes in
                guard let baseAddress = bytes.baseAddress else {
                    return
                }
                bezierBuffer.contents().copyMemory(from: baseAddress, byteCount: bytes.count)
            }

            let residency = try device.makeResidencySet(descriptor: .init())
            residency.addAllocations([bezierBuffer, sceneBuffer])
            residency.commit()
            queue.addResidencySet(residency)

            let style = self.style
            return { [style] _, commandBuffer, target in
                let scene = SceneUniforms(style: style,
                                          viewportSize: .init(Float32(target.width), Float32(target.height)),
                                          bezierCount: UInt32(bezierCount))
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
                encoder.drawMeshThreadgroups(threadgroupsPerGrid: .init(width: dispatchedBezierCount, height: 1, depth: 1),
                                             threadsPerObjectThreadgroup: .init(width: objectThreadExecutionWidth, height: 1, depth: 1),
                                             threadsPerMeshThreadgroup: .init(width: meshThreadExecutionWidth, height: 1, depth: 1))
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
    public func artwork(style: Bezier.Style = .init()) -> Bezier.Renderer {
        .init(beziers: Array(self), style: style)
    }
}

extension Bezier {
    @usableFromInline
    struct Uniforms {
        @usableFromInline let points01: SIMD4<Float32>
        @usableFromInline let points23: SIMD4<Float32>

        @inlinable
        init(bezier: Bezier) {
            points01 = .init(SIMD4<Float64>(lowHalf: bezier.start, highHalf: bezier.control0))
            points23 = .init(SIMD4<Float64>(lowHalf: bezier.control1, highHalf: bezier.end))
        }
    }

    @usableFromInline
    struct SceneUniforms {
        @usableFromInline let strokeColor: SIMD4<Float32>
        @usableFromInline let metrics: SIMD4<Float32>
        @usableFromInline let counts: SIMD4<UInt32>

        @inlinable
        init(style: Style, viewportSize: SIMD2<Float32>, bezierCount: UInt32) {
            strokeColor = style.strokeColor
            metrics = .init(viewportSize.x, viewportSize.y, style.strokeWidth, 0)
            counts = .init(bezierCount, 0, 0, 0)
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
