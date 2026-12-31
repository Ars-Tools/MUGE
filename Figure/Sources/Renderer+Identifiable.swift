//
//  Renderer+Identifiable.swift
//  MUGE
//
//  Created by Kota on 7/29/26.
//
import Artwork
import class Dispatch.DispatchQueue
import Signal
import Synchronization
import simd

private struct PickTextureBox: @unchecked Sendable {
    var texture: any MTLTexture
}

extension Renderer {
    @usableFromInline
    struct Identifiable<Elements: Collection<any Shape> & Sendable>: Sendable where Elements.Index: Strideable, Elements.Index.Stride: BinaryInteger {
        @usableFromInline let queue: DispatchQueue
        @usableFromInline let clear: MTLClearColor
        @usableFromInline let color: SIMD4<Float32>
        @usableFromInline let elements: Elements
        @usableFromInline let dispatch: @Sendable (Elements.Index, SIMD2<Float64>, GestureEvent) -> Void
    }
}

extension Renderer.Identifiable: Artwork {
    @usableFromInline
    func callAsFunction(
        as format: Format,
        on queue: any MTL4CommandQueue,
        using compiler: any MTL4Compiler,
        with events: some Signal<(SIMD2<Double>, GestureEvent)>
    ) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
        let clearColor = clear
        guard !elements.isEmpty else {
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
        let slotCount = max(1, format.slot)
        let elementByteLength = max(MemoryLayout<UInt32>.stride, elements.count * MemoryLayout<UInt32>.stride)
        let uniformByteLength = MemoryLayout<SIMD4<Float32>>.stride

        let heapDesc = MTLHeapDescriptor()
        heapDesc.storageMode = .shared
        heapDesc.size = [
            device.heapBufferSizeAndAlign(length: elementByteLength),
            device.heapBufferSizeAndAlign(length: uniformByteLength),
        ].reduce(0) { acc, req in
            let align = max(1, req.align)
            let aligned = ((max(1, req.size) + align - 1) / align) * align
            return acc + aligned
        }
        guard let heap = device.makeHeap(descriptor: heapDesc),
              let element = heap.makeBuffer(length: elementByteLength),
              let uniform = heap.makeBuffer(length: uniformByteLength) else {
            throw Triangle.Error.noBufferAllocated
        }

        let ids = UnsafeMutableRawBufferPointer(start: element.contents(), count: element.length)
            .assumingMemoryBound(to: UInt32.self)
        for i in 0..<elements.count {
            ids[i] = UInt32(i + 1)
        }
        uniform.contents().storeBytes(of: color, as: SIMD4<Float32>.self)

        let lease = try QueueResidencyLease(
            device: device,
            queue: queue,
            allocations: [heap, element, uniform]
        )

        var builtTables: [any MTL4ArgumentTable] = []
        builtTables.reserveCapacity(elements.count)
        for index in 0..<elements.count {
            let arg = try device.makeArgumentTable(descriptor: .init(maxBufferCount: 2))
            arg.setAddress(uniform.gpuAddress, index: 0)
            arg.setAddress(element.gpuAddress + UInt64(index * MemoryLayout<UInt32>.stride), index: 1)
            builtTables.append(arg)
        }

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

        let initialDesc = MTLTextureDescriptor()
        initialDesc.width = 1
        initialDesc.height = 1
        initialDesc.textureType = .type2DArray
        initialDesc.arrayLength = slotCount
        initialDesc.pixelFormat = .r32Uint
        initialDesc.storageMode = .shared
        initialDesc.usage = .renderTarget
        guard let initialTexture = device.makeTexture(descriptor: initialDesc) else {
            throw Triangle.Error.noBufferAllocated
        }
        let textureBox = Mutex(PickTextureBox(texture: initialTexture))
        let slotResidencies = try (0..<slotCount).map { _ in
            try device.makeResidencySet(descriptor: .init())
        }

        let dispatchQueue = self.queue
        let signalEvent = format.signal
        let elementsCopy = self.elements
        let dispatchCopy = self.dispatch
        let subscription = events.sink { pt, gesture in
            dispatchQueue.async {
                let completed = signalEvent.signaledValue
                guard completed > 0 else { return }
                let tex = textureBox.withLock(\.texture)
                let w = tex.width
                let h = tex.height
                guard w > 0, h > 0 else { return }

                // Gesture coordinates use bottom-up Y in [0, 1]; Metal textures use top-down Y.
                let px = min(max(Int((pt.x * Double(w)).rounded(.down)), 0), w - 1)
                let py = min(max(Int(((1.0 - pt.y) * Double(h)).rounded(.down)), 0), h - 1)
                let slice = Int((completed - 1) % UInt64(tex.arrayLength))

                var pickedID: UInt32 = 0
                tex.getBytes(
                    &pickedID,
                    bytesPerRow: MemoryLayout<UInt32>.stride,
                    bytesPerImage: MemoryLayout<UInt32>.stride,
                    from: MTLRegion(origin: MTLOrigin(x: px, y: py, z: 0), size: MTLSize(width: 1, height: 1, depth: 1)),
                    mipmapLevel: 0,
                    slice: slice
                )
                guard pickedID > 0,
                      let offset = Elements.Index.Stride(exactly: pickedID - 1) else {
                    return
                }
                let index = elementsCopy.startIndex.advanced(by: offset)
                if elementsCopy.indices.contains(index) {
                    dispatchCopy(index, pt, gesture)
                }
            }
        }

        nonisolated(unsafe) let tables = builtTables
        nonisolated(unsafe) let residencies = slotResidencies

        return { [lease, pipelines, subscription] cursor, command, target in
            _ = (lease, subscription)
            let slot = ((cursor.slot % slotCount) + slotCount) % slotCount
            let tex = textureBox.withLock { box -> any MTLTexture in
                if box.texture.width == target.width && box.texture.height == target.height {
                    return box.texture
                }
                let desc = MTLTextureDescriptor()
                desc.width = max(1, target.width)
                desc.height = max(1, target.height)
                desc.textureType = .type2DArray
                desc.arrayLength = slotCount
                desc.pixelFormat = .r32Uint
                desc.storageMode = .shared
                desc.usage = .renderTarget
                if let allocated = command.device.makeTexture(descriptor: desc) {
                    box.texture = allocated
                }
                return box.texture
            }

            let slotResidency = residencies[slot]
            slotResidency.removeAllAllocations()
            slotResidency.addAllocation(tex)
            slotResidency.commit()
            command.useResidencySet(slotResidency)

            let descriptor = MTL4RenderPassDescriptor()
            descriptor.colorAttachments[0].texture = target
            descriptor.colorAttachments[0].clearColor = clearColor
            descriptor.colorAttachments[0].loadAction = .clear
            descriptor.colorAttachments[0].storeAction = .store
            descriptor.colorAttachments[1].texture = tex
            descriptor.colorAttachments[1].slice = slot
            descriptor.colorAttachments[1].clearColor = .init()
            descriptor.colorAttachments[1].loadAction = .clear
            descriptor.colorAttachments[1].storeAction = .store

            if let encoder = command.makeRenderCommandEncoder(descriptor: descriptor) {
                defer { encoder.endEncoding() }
                for (argument, pipeline) in zip(tables, pipelines) {
                    encoder.setArgumentTable(argument, stages: .fragment)
                    pipeline(encoder)
                }
            }
        }
    }
}

extension Collection where Self: Sendable, Element == any Shape, Index: Strideable, Index.Stride: BinaryInteger {
    public func artwork(
        clear: MTLClearColor,
        color: SIMD4<some BinaryFloatingPoint>,
        on queue: DispatchQueue = .global(),
        handlers: @Sendable @escaping (Index, SIMD2<Float64>, GestureEvent) -> Void
    ) -> some Artwork {
        Renderer.Identifiable(
            queue: queue,
            clear: clear,
            color: .init(color),
            elements: self,
            dispatch: handlers
        )
    }
}
