//
//  Renderer+ViewOnly.swift
//  MUGE
//
//  Created by Kota on 7/29/26.
//
import Artwork
import simd

extension Renderer {
    @usableFromInline
    struct ViewOnly: Sendable {
        @usableFromInline let clear: MTLClearColor
        @usableFromInline let color: SIMD4<Float32>
        @usableFromInline let shapes: Array<any Shape>
    }
}

extension Renderer.ViewOnly: Artwork {
    @usableFromInline
    func callAsFunction(
        as format: Format,
        on queue: any MTL4CommandQueue,
        using compiler: any MTL4Compiler,
        with events: some Signal<(SIMD2<Double>, GestureEvent)>
    ) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
        let clearColor = clear
        guard !shapes.isEmpty else {
            return { _, command, target in
                let descriptor = MTL4RenderPassDescriptor()
                descriptor.colorAttachments[0].texture = target
                descriptor.colorAttachments[0].clearColor = clearColor
                descriptor.colorAttachments[0].loadAction = .clear
                descriptor.colorAttachments[0].storeAction = .store
                if let encoder = command.makeRenderCommandEncoder(descriptor: descriptor) {
                    encoder.endEncoding()
                }
            }
        }

        let device = queue.device
        guard let uniform = device.makeBuffer(length: MemoryLayout<SIMD4<Float32>>.stride, options: .storageModeShared) else {
            throw Triangle.Error.noBufferAllocated
        }
        uniform.contents().storeBytes(of: color, as: SIMD4<Float32>.self)
        let lease = try QueueResidencyLease(device: device, queue: queue, allocations: [uniform])

        let arguments = try device.makeArgumentTable(descriptor: .init(maxBufferCount: 1))
        arguments.setAddress(uniform.gpuAddress, index: 0)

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
        nonisolated(unsafe) let table = arguments

        return { [lease, pipelines] _, command, target in
            _ = lease
            let descriptor = MTL4RenderPassDescriptor()
            descriptor.colorAttachments[0].texture = target
            descriptor.colorAttachments[0].clearColor = clearColor
            descriptor.colorAttachments[0].loadAction = .clear
            descriptor.colorAttachments[0].storeAction = .store
            if let encoder = command.makeRenderCommandEncoder(descriptor: descriptor) {
                defer { encoder.endEncoding() }
                encoder.setArgumentTable(table, stages: .fragment)
                for pipeline in pipelines {
                    pipeline(encoder)
                }
            }
        }
    }
}

extension Array where Element: Shape {
    public func artwork(with device: MTLDevice) throws -> some Artwork {
        Renderer.ViewOnly(clear: .init(), color: .init(1, 1, 1, 1), shapes: self)
    }
}
