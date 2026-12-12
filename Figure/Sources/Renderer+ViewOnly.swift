//
//  Renderer+ViewOnly.swift
//  MUGE
//
//  Created by Kota on 7/29/26.
//
import Artwork
extension Renderer {
    @usableFromInline
    struct ViewOnly: Sendable {
        @usableFromInline let clear: MTLClearColor
        @usableFromInline let color: SIMD4<Float32>
        @usableFromInline let shapes: Array<Shape>
    }
}
extension Renderer.ViewOnly: Artwork {
    @usableFromInline
    func callAsFunction(as format: Format, on queue: any MTL4CommandQueue, with events: some Publisher<(SIMD2<Double>, any Gesture), Never>) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
        let device = queue.device
        let compiler = try device.defaultCompiler()
        let residency = try device.makeResidencySet(descriptor: .init())
        let uniform = device.makeBuffer(length: MemoryLayout<SIMD4<Float32>>.size).unsafelyUnwrapped
        uniform.contents().storeBytes(of: color, as: SIMD4<Float32>.self)
        let arguments = try unsafeBitCast(device.makeArgumentTable(descriptor: .init(maxBufferCount: 1)), to: (MTL4ArgumentTable & Sendable).self)
        arguments.setAddress(uniform.gpuAddress, index: 0)
        residency.addAllocation(uniform)
        residency.commit()
        queue.addResidencySet(residency)
        let functionDescriptor = MTL4LibraryFunctionDescriptor()
        functionDescriptor.name = "view_only_fs_with_color"
        functionDescriptor.library = try device.defaultLibrary(package: .module)
        let pipelines = try shapes.map {
            let descriptor = MTL4RenderPipelineDescriptor()
            descriptor.colorAttachments[0].pixelFormat = format.output
            descriptor.colorAttachments[0].blendingState = .disabled
            descriptor.fragmentFunctionDescriptor = functionDescriptor
            return try $0.callAsFunction(for: descriptor, with: compiler)
        }
        return { [clear, arguments] in
            let descriptor = MTL4RenderPassDescriptor()
            descriptor.colorAttachments[0].texture = $2
            descriptor.colorAttachments[0].clearColor = clear
            descriptor.colorAttachments[0].loadAction = .clear
            descriptor.colorAttachments[0].storeAction = .store
            if case.some(let encoder) = $1.makeRenderCommandEncoder(descriptor: descriptor) {
                defer {
                    encoder.endEncoding()
                }
                encoder.setArgumentTable(arguments, stages: .fragment)
                for pipeline in pipelines {
                    pipeline(encoder)
                }
            }
        }
    }
}
extension Array where Element: Shape {
    public func artwork(with device: MTLDevice) throws -> some Artwork {
        Renderer.ViewOnly(clear: .init(), color: .init(), shapes: self)
    }
}
