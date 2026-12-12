//
//  Renderer+Identifiable.swift
//  MUGE
//
//  Created by Kota on 7/29/26.
//
import Artwork
import class Dispatch.DispatchQueue
import simd
import Synchronization
import Signal
extension Renderer {
    @usableFromInline
    struct Identifiable<Elements: Collection<Shape> & Sendable>: Sendable where Elements.Index: Strideable, Elements.Index.Stride: BinaryInteger {
        @usableFromInline let queue: DispatchQueue
        @usableFromInline let clear: MTLClearColor
        @usableFromInline let color: SIMD4<Float32>
        @usableFromInline let elements: Elements
        @usableFromInline let dispatch: @Sendable (Elements.Index, SIMD2<Float64>, GestureEvent) -> Void
    }
}
extension Renderer.Identifiable: Artwork {
    @usableFromInline
    func callAsFunction(as format: Format, on queue: any MTL4CommandQueue, with events: some Signal<(SIMD2<Double>, GestureEvent)>) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
        let device = queue.device
        let compiler = try device.defaultCompiler()
        let residency = try device.makeResidencySet(descriptor: .init())
        let heap: MTLHeap
        do {
            let descriptor = MTLHeapDescriptor()
            descriptor.storageMode = .shared
            descriptor.size = [
                device.heapBufferSizeAndAlign(length: elements.count * MemoryLayout<UInt32>.stride),
                device.heapBufferSizeAndAlign(length: MemoryLayout<SIMD4<Float32>>.stride)
            ].reduce(0) {
                $0 + ( ( $1.size - 1 ) / $1.align + 1 ) * $1.align
            }
            heap = device.makeHeap(descriptor: descriptor).unsafelyUnwrapped
        }
        residency.addAllocation(heap)
        let element: MTLBuffer
        do {
            element = heap.makeBuffer(length: elements.count * MemoryLayout<UInt32>.stride).unsafelyUnwrapped
            let buffer = UnsafeMutableRawBufferPointer(start: element.contents(), count: element.length).assumingMemoryBound(to: UInt32.self)
            let finish = buffer.initialize(from: 1...).index
            assert(finish == buffer.endIndex)
        }
        residency.addAllocation(element)
        let uniform: MTLBuffer
        do {
            uniform = heap.makeBuffer(length: MemoryLayout<SIMD4<Float32>>.size).unsafelyUnwrapped
            uniform.contents().storeBytes(of: color, as: SIMD4<Float32>.self)
        }
        residency.addAllocation(uniform)
        let arguments = try unsafeBitCast(repeatElement(MTL4ArgumentTableDescriptor(maxBufferCount: 2), count: elements.count).map(device.makeArgumentTable(descriptor:)), to: Array<MTL4ArgumentTable & Sendable>.self)
        for (index, argument) in arguments.enumerated() {
            argument.setAddress(uniform.gpuAddress, index: 0)
            argument.setAddress(element.gpuAddress + .init(index * MemoryLayout<UInt32>.stride), index: 1)
        }
        residency.commit()
        queue.addResidencySet(residency)
        let functionDescriptor = MTL4LibraryFunctionDescriptor()
        functionDescriptor.name = "identifiable_fs_with_color"
        functionDescriptor.library = try device.defaultLibrary(package: .module)
        let pipelines = try elements.map {
            let descriptor = MTL4RenderPipelineDescriptor()
            descriptor.colorAttachments[0].pixelFormat = format.output
            descriptor.colorAttachments[0].blendingState = .disabled
            descriptor.colorAttachments[1].pixelFormat = .r32Uint
            descriptor.colorAttachments[1].blendingState = .disabled
            descriptor.fragmentFunctionDescriptor = functionDescriptor
            return try $0.callAsFunction(for: descriptor, with: compiler)
        }
        let texture: Mutex<MTLTexture>
        do {
            let descriptor = MTLTextureDescriptor()
            descriptor.width = 1
            descriptor.height = 1
            descriptor.textureType = .type2DArray
            descriptor.arrayLength = format.slot
            descriptor.pixelFormat = .r32Uint
            descriptor.storageMode = .shared
            descriptor.usage = .renderTarget
            switch device.makeTexture(descriptor: descriptor) {
            case.some(let allocated):
                texture = .init(allocated)
            case.none:
                fatalError()
            }
        }
        let oneshot = try unsafeBitCast(repeatElement(MTLResidencySetDescriptor(), count: format.slot).map(device.makeResidencySet(descriptor:)), to: Array<MTLResidencySet & Sendable>.self)
        let dispatchQueue = self.queue
        let subscription = events.sink { [format, elements, dispatch, dispatchQueue] pt, gesture in
            dispatchQueue.async {
                let texture = texture.withLock(\.self)
                let size = SIMD2<Int>(texture.width, texture.height)
                let origin = SIMD2<Int>(clamp(pt * .init(size), min: .init(repeating: 0.0), max: .init(size &- 1)))
                let id = withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 1) {
                    $0.baseAddress.map {
                        texture.getBytes($0,
                                         bytesPerRow: MemoryLayout<UInt32>.stride,
                                         bytesPerImage: MemoryLayout<UInt32>.stride,
                                         from: .init(origin: .init(x: origin.x,
                                                                   y: origin.y,
                                                                   z: 0),
                                                     size: .init(width: 1, height: 1, depth: 1)),
                                         mipmapLevel: 0,
                                         slice: .init(format.signal.signaledValue) % texture.arrayLength)
                        return $0.pointee
                    }
                }
                switch id.flatMap(Elements.Index.Stride.init(exactly:)).map(elements.startIndex.advanced(by: -1).advanced(by:)) {
                case.some(let index) where elements.indices.contains(index):
                    dispatch(index, pt, gesture)
                case.some,.none:
                    break
                }
            }
        }
        return { [clear, arguments, subscription] cursor, command, target in
            let texture = texture.withLock {
                assert($0.pixelFormat == .r32Uint)
                if $0.width == target.width, $0.height == target.height {
                    return unsafeBitCast($0, to: (MTLTexture & Sendable).self)
                } else {
                    let descriptor = MTLTextureDescriptor.init()
                    descriptor.width = target.width
                    descriptor.height = target.height
                    descriptor.textureType = .type2DArray
                    descriptor.arrayLength = format.slot
                    descriptor.pixelFormat = .r32Uint
                    descriptor.storageMode = .shared
                    descriptor.usage = .renderTarget
                    let allocated = command.device.makeTexture(descriptor: descriptor).unsafelyUnwrapped
                    $0 = allocated
                    return unsafeBitCast(allocated, to: (MTLTexture & Sendable).self)
                }
            }
            assert(oneshot.indices ~= cursor.slot)
            let oneshot = oneshot[cursor.slot]
            oneshot.removeAllAllocations()
            oneshot.addAllocation(texture)
            oneshot.commit()
            command.useResidencySet(oneshot)
            let descriptor = withExtendedLifetime(subscription, MTL4RenderPassDescriptor.init)
            descriptor.colorAttachments[0].texture = target
            descriptor.colorAttachments[0].clearColor = clear
            descriptor.colorAttachments[0].loadAction = .clear
            descriptor.colorAttachments[0].storeAction = .store
            descriptor.colorAttachments[1].texture = texture
            descriptor.colorAttachments[1].slice = cursor.slot
            descriptor.colorAttachments[1].clearColor = .init()
            descriptor.colorAttachments[1].loadAction = .clear
            descriptor.colorAttachments[1].storeAction = .store
            assert(cursor.slot < texture.arrayLength)
            if case.some(let encoder) = command.makeRenderCommandEncoder(descriptor: descriptor) {
                defer {
                    encoder.endEncoding()
                }
                for (argument, pipeline) in zip(arguments, pipelines) {
                    encoder.setArgumentTable(argument, stages: .fragment)
                    pipeline(encoder)
                }
            }
        }
    }
}
extension Collection where Self: Sendable, Element == any Shape, Index: Strideable, Index.Stride: BinaryInteger {
    public func artwork(clear: MTLClearColor, color: SIMD4<some BinaryFloatingPoint>, on queue: DispatchQueue = .global(), handlers: @Sendable @escaping (Index, SIMD2<Float64>, GestureEvent) -> Void) -> some Artwork {
        Renderer.Identifiable(queue: queue,
                              clear: clear,
                              color: .init(color),
                              elements: self,
                              dispatch: handlers)
    }
}
