//
//  RayMarch.swift
//  MUGE
//
//  Created by Kota on 12/6/25.
//
@preconcurrency import protocol Combine.Publisher
@preconcurrency import Metal
import protocol SwiftUI.Gesture
import Artwork
import Synchronization
public struct Raymarch {
    public init() {}
}
extension Raymarch: Artwork {
    public func callAsFunction(as format: Format, on queue: any MTL4CommandQueue, with events: some Publisher<(SIMD2<Float64>, any Gesture), Never>) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
        let device = queue.device
        let compiler = try device.makeCompiler(descriptor: .init())
        let library = try compiler.device.makeDefaultLibrary(bundle: .module)
        
        let vsDescriptor = MTL4LibraryFunctionDescriptor()
        vsDescriptor.library = library
        vsDescriptor.name = "vertexMain"
        
        let fsDescriptor = MTL4LibraryFunctionDescriptor()
        fsDescriptor.library = library
//        fsDescriptor.name = "fragmentMenger"
        fsDescriptor.name = "fragmentCyber"
//        fsDescriptor.name = "fragmentMain"
        fsDescriptor.name = "fragmentJulia"
        
        let rpDescriptor = MTL4RenderPipelineDescriptor()
        rpDescriptor.vertexFunctionDescriptor = vsDescriptor
        rpDescriptor.fragmentFunctionDescriptor = fsDescriptor
        rpDescriptor.colorAttachments[0].pixelFormat = format.output
        rpDescriptor.colorAttachments[0].blendingState = .disabled
        
        let pipeline = try compiler.makeRenderPipelineState(descriptor: rpDescriptor)
        
        let buffer = device.makeBuffer(length: MemoryLayout<Float32>.size, options: .storageModeShared).unsafelyUnwrapped
        let atDescriptor = MTL4ArgumentTableDescriptor()
        atDescriptor.maxBufferBindCount = 1
        let argument = try device.makeArgumentTable(descriptor: atDescriptor)
        argument.setAddress(buffer.gpuAddress, index: 0)
        let residency = try device.makeResidencySet(descriptor: .init())
        residency.addAllocation(buffer)
        residency.commit()
        queue.addResidencySet(residency)
        
        return {
           
//            print($0, elapse.add(1, ordering: .acquiringAndReleasing))
            buffer.contents().storeBytes(of: Float32(fmod($0.timestamp, 3600)), as: Float32.self)
//            buffer.contents().storeBytes(of: 0.01 * Float32(elapse.add(1, ordering: .acquiringAndReleasing).oldValue), as: Float32.self)
            let descriptor = MTL4RenderPassDescriptor()
            descriptor.colorAttachments[0].texture = $2
            descriptor.colorAttachments[0].clearColor = .init(red: 0, green: 0, blue: 0, alpha: 0)
            descriptor.colorAttachments[0].loadAction = .clear
            descriptor.colorAttachments[0].storeAction = .store
            
            let encoder = $1.makeRenderCommandEncoder(descriptor: descriptor)
            encoder?.setArgumentTable(argument, stages: .vertex)
            encoder?.setArgumentTable(argument, stages: .fragment)
            encoder?.setRenderPipelineState(pipeline)
            encoder?.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder?.endEncoding()
            
            // 頂点バッファは不要なのでnil
//            renderEncoder.setVertexBytes(nil, length: 0, index: 0)  Vertex Pullingなので不要だが念の為
            // 4頂点でTriangleStripを描く
//            renderEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
    }
}
