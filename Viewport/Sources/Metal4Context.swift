import CoreMedia
import Foundation
import Metal
import QuartzCore
import Synchronization

/// Metal 4 execution context sharing a single per-device `MTL4CommandQueue` while owning
/// per-surface `MTL4CommandAllocator`s, `MTL4CommandBuffer`, `MTLResidencySet`, and `InFlightGate`.
/// `MTL4Compiler` instances are created transiently during shader/PSO setup and never retained at steady state.
public final class Metal4Context: @unchecked Sendable {
    private final class SharedQueue: @unchecked Sendable {
        let queue: any MTL4CommandQueue
        let submitLock = Mutex<Void>(())

        init?(device: any MTLDevice) {
            let desc = MTL4CommandQueueDescriptor()
            desc.label = "MUGE.Viewport.SharedQueue"
            guard let q = try? device.makeMTL4CommandQueue(descriptor: desc) else { return nil }
            self.queue = q
        }
    }

    private static let sharedQueues = Mutex<[UInt64: SharedQueue]>([:])

    private static func sharedQueue(for device: any MTLDevice) -> SharedQueue? {
        let id = device.registryID
        if let existing = sharedQueues.withLock({ $0[id] }) {
            return existing
        }
        guard let created = SharedQueue(device: device) else { return nil }
        return sharedQueues.withLock { table in
            if let raced = table[id] { return raced }
            table[id] = created
            return created
        }
    }

    /// Returns the single process-wide `MTL4CommandQueue` shared for `device`.
    public static func commandQueue(
        for device: (any MTLDevice)? = MTLCreateSystemDefaultDevice()
    ) -> (any MTL4CommandQueue)? {
        guard let dev = device else { return nil }
        return sharedQueue(for: dev)?.queue
    }

    /// Executes an atomic submission sequence (`waitForDrawable`, `commit`, `signalEvent`, `signalDrawable`)
    /// serialized on the single shared `MTL4CommandQueue` for `device`.
    @discardableResult
    public static func withCommandQueue<R>(
        for device: any MTLDevice,
        _ body: (any MTL4CommandQueue) throws -> R
    ) rethrows -> R? {
        guard let shared = sharedQueue(for: device) else { return nil }
        return try shared.submitLock.withLock { _ in
            try body(shared.queue)
        }
    }

    public let device: any MTLDevice
    public var queue: any MTL4CommandQueue { sharedQueue.queue }
    public let residencySet: any MTLResidencySet
    public let slotCount: Int
    public let gate: InFlightGate
    public let label: String?

    private struct RetiredBox: @unchecked Sendable {
        var slots: [[any MTLAllocation]]
    }

    private let sharedQueue: SharedQueue
    private let allocators: [any MTL4CommandAllocator]
    private let commandBuffer: any MTL4CommandBuffer
    private let encodeLock = Mutex<Void>(())
    private let residencyLock: Mutex<RetiredBox>

    public init?(
        device: (any MTLDevice)? = MTLCreateSystemDefaultDevice(),
        slotCount: Int = 3,
        label: String? = nil
    ) {
        let count = max(1, slotCount)
        let residencyDesc = MTLResidencySetDescriptor()
        residencyDesc.label = label
        residencyDesc.initialCapacity = 32

        guard let dev = device,
              let shared = Self.sharedQueue(for: dev),
              let residency = try? dev.makeResidencySet(descriptor: residencyDesc),
              let cmdBuf = dev.makeCommandBuffer(),
              let gate = InFlightGate(device: dev, capacity: count) else {
            return nil
        }
        cmdBuf.label = label

        var allocs: [any MTL4CommandAllocator] = []
        allocs.reserveCapacity(count)
        let allocDesc = MTL4CommandAllocatorDescriptor()
        allocDesc.label = label
        for _ in 0..<count {
            guard let alloc = try? dev.makeCommandAllocator(descriptor: allocDesc) else {
                return nil
            }
            allocs.append(alloc)
        }

        self.device = dev
        self.sharedQueue = shared
        self.residencySet = residency
        self.slotCount = count
        self.gate = gate
        self.label = label
        self.allocators = allocs
        self.commandBuffer = cmdBuf
        self.residencyLock = Mutex(RetiredBox(slots: Array(repeating: [], count: count)))
    }

    @inlinable
    public static func align256(_ bytes: Int) -> Int {
        (max(1, bytes) + 255) & ~255
    }

    // MARK: - Residency Management

    public func addResident(_ allocation: any MTLAllocation, commit: Bool = true) {
        nonisolated(unsafe) let item = allocation
        residencyLock.withLock { _ in
            residencySet.addAllocation(item)
            if commit {
                residencySet.commit()
            }
        }
    }

    public func addResidents(_ allocations: [any MTLAllocation], commit: Bool = true) {
        nonisolated(unsafe) let items = allocations
        residencyLock.withLock { _ in
            for allocation in items {
                residencySet.addAllocation(allocation)
            }
            if commit {
                residencySet.commit()
            }
        }
    }

    /// Adds `new` to `residencySet` immediately and defers removing `old` until `slot` next cycles
    /// (guaranteeing all prior in-flight GPU frames referencing `old` have completed).
    /// Safe to call both inside and outside `present` / `renderOffscreen` `encode` closures.
    public func swapResident(
        old: (any MTLAllocation)?,
        new: (any MTLAllocation)?,
        retiringSlot slot: Int
    ) {
        let idx = ((slot % slotCount) + slotCount) % slotCount
        nonisolated(unsafe) let newItem = new
        nonisolated(unsafe) let oldItem = old
        residencyLock.withLock { box in
            if let newItem {
                residencySet.addAllocation(newItem)
                residencySet.commit()
            }
            if let oldItem, (newItem == nil || (oldItem as AnyObject) !== (newItem as AnyObject)) {
                box.slots[idx].append(oldItem)
            }
        }
    }

    private func drainRetiredAllocations(forSlot slot: Int) {
        residencyLock.withLock { box in
            guard !box.slots[slot].isEmpty else { return }
            for item in box.slots[slot] {
                residencySet.removeAllocation(item)
            }
            box.slots[slot].removeAll(keepingCapacity: true)
            residencySet.commit()
        }
    }

    // MARK: - Metal 4 Transient Compiler, Pipeline & Argument Table Builders

    /// Creates a transient `MTL4Compiler` for batching multiple shader/PSO builds within an initializer.
    public func makeCompiler() -> (any MTL4Compiler)? {
        let desc = MTL4CompilerDescriptor()
        desc.label = label
        return try? device.makeCompiler(descriptor: desc)
    }

    public func makeLibrary(
        source: String,
        options: MTLCompileOptions? = nil,
        name: String? = nil,
        compiler: (any MTL4Compiler)? = nil
    ) -> (any MTLLibrary)? {
        guard let comp = compiler ?? makeCompiler() else { return nil }
        let desc = MTL4LibraryDescriptor()
        desc.source = source
        desc.options = options
        desc.name = name
        return try? comp.makeLibrary(descriptor: desc)
    }

    public func makeArgumentTable(maxBufferCount: Int = 0, maxTextureCount: Int = 0, maxSamplerCount: Int = 0) -> (any MTL4ArgumentTable)? {
        let desc = MTL4ArgumentTableDescriptor()
        desc.maxBufferBindCount = maxBufferCount
        desc.maxTextureBindCount = maxTextureCount
        desc.maxSamplerStateBindCount = maxSamplerCount
        desc.initializeBindings = true
        return try? device.makeArgumentTable(descriptor: desc)
    }

    public func makeRenderPipeline(
        library: any MTLLibrary,
        vertex: String,
        fragment: String,
        pixelFormat: MTLPixelFormat = .bgra8Unorm,
        sampleCount: Int = 1,
        alphaBlend: Bool = false,
        compiler: (any MTL4Compiler)? = nil
    ) -> (any MTLRenderPipelineState)? {
        guard let comp = compiler ?? makeCompiler() else { return nil }
        let vf = MTL4LibraryFunctionDescriptor()
        vf.library = library
        vf.name = vertex

        let ff = MTL4LibraryFunctionDescriptor()
        ff.library = library
        ff.name = fragment

        let desc = MTL4RenderPipelineDescriptor()
        desc.vertexFunctionDescriptor = vf
        desc.fragmentFunctionDescriptor = ff
        desc.rasterSampleCount = sampleCount

        guard let att = desc.colorAttachments[0] else { return nil }
        att.pixelFormat = pixelFormat
        if alphaBlend {
            att.blendingState = .enabled
            att.rgbBlendOperation = .add
            att.alphaBlendOperation = .add
            att.sourceRGBBlendFactor = .sourceAlpha
            att.destinationRGBBlendFactor = .oneMinusSourceAlpha
            att.sourceAlphaBlendFactor = .one
            att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        } else {
            att.blendingState = .disabled
        }
        return try? comp.makeRenderPipelineState(descriptor: desc)
    }

    // MARK: - Frame Presentation & Offscreen Execution

    /// Encodes and presents `frame.drawable` on `MTL4CommandQueue` bounded by `frame.deadline`.
    /// `encode` receives `(slotIndex, commandBuffer)` and returns `true` if encoding succeeded.
    public func present(
        _ frame: DisplayFrame,
        encode: (Int, any MTL4CommandBuffer) -> Bool
    ) {
        guard let ticket = gate.acquire(until: frame.deadline) else { return }
        let slot = Int((ticket - 1) % UInt64(slotCount))
        let drawable = frame.drawable

        let committed = encodeLock.withLock { _ -> Bool in
            drainRetiredAllocations(forSlot: slot)
            let allocator = allocators[slot]
            allocator.reset()
            commandBuffer.beginCommandBuffer(allocator: allocator)
            commandBuffer.useResidencySet(residencySet)
            commandBuffer.useResidencySet(drawable.layer.residencySet)

            let ok = encode(slot, commandBuffer)
            commandBuffer.endCommandBuffer()
            guard ok else { return false }

            let q = sharedQueue.queue
            sharedQueue.submitLock.withLock { _ in
                q.waitForDrawable(drawable)
                q.commit([commandBuffer])
                gate.signal(q, ticket: ticket)
                q.signalDrawable(drawable)
            }
            return true
        }

        if committed {
            drawable.present()
        } else {
            gate.cancel(ticket)
        }
    }

    /// Synchronously renders an offscreen `bgra8Unorm` shared texture on `MTL4CommandQueue` for headless tests & snapshots.
    public func renderOffscreen(
        width: Int,
        height: Int,
        encode: (Int, any MTL4CommandBuffer, any MTLTexture) -> Bool
    ) -> (any MTLTexture)? {
        guard let texture = MetalOffscreen.makeTexture(device: device, width: width, height: height),
              let tempResidency = try? device.makeResidencySet(descriptor: MTLResidencySetDescriptor()) else {
            return nil
        }
        tempResidency.addAllocation(texture)
        tempResidency.commit()

        let deadline = CMClock.hostTimeClock.time + CMTime(value: 5, timescale: 1)
        guard let ticket = gate.acquire(until: deadline) else { return nil }
        let slot = Int((ticket - 1) % UInt64(slotCount))

        let committed = encodeLock.withLock { _ -> Bool in
            drainRetiredAllocations(forSlot: slot)
            let allocator = allocators[slot]
            allocator.reset()
            commandBuffer.beginCommandBuffer(allocator: allocator)
            commandBuffer.useResidencySet(residencySet)
            commandBuffer.useResidencySet(tempResidency)

            let ok = encode(slot, commandBuffer, texture)
            commandBuffer.endCommandBuffer()
            guard ok else { return false }

            let q = sharedQueue.queue
            sharedQueue.submitLock.withLock { _ in
                q.commit([commandBuffer])
                gate.signal(q, ticket: ticket)
            }
            return true
        }

        guard committed else {
            gate.cancel(ticket)
            return nil
        }
        guard gate.event.wait(untilSignaledValue: ticket, timeoutMS: 5_000) else {
            return nil
        }
        return texture
    }
}
