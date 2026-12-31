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

    private struct RetiredEntry: @unchecked Sendable {
        let retireAfterTicket: UInt64
        let allocation: any MTLAllocation
    }

    private struct RetiredBox: @unchecked Sendable {
        var activeEncodingTicket: UInt64? = nil
        var lastSubmittedTicket: UInt64 = 0
        var pending: [RetiredEntry] = []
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
        self.residencyLock = Mutex(RetiredBox())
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

    /// Adds `new` to `residencySet` immediately and defers removing `old` until all GPU command buffers
    /// up through the active or latest submitted ticket have signaled completion on `MTLSharedEvent`.
    /// Safe to call both inside and outside `present` / `renderOffscreen` `encode` closures.
    public func swapResident(
        old: (any MTLAllocation)?,
        new: (any MTLAllocation)?,
        retiringSlot slot: Int = 0
    ) {
        _ = slot
        nonisolated(unsafe) let newItem = new
        nonisolated(unsafe) let oldItem = old
        residencyLock.withLock { box in
            var needsCommit = false
            if let newItem {
                residencySet.addAllocation(newItem)
                needsCommit = true
            }
            if let oldItem, (newItem == nil || (oldItem as AnyObject) !== (newItem as AnyObject)) {
                let retireTicket = box.activeEncodingTicket ?? box.lastSubmittedTicket
                let signaled = gate.event.signaledValue
                if box.activeEncodingTicket == nil && signaled >= retireTicket {
                    residencySet.removeAllocation(oldItem)
                    needsCommit = true
                } else {
                    box.pending.append(RetiredEntry(retireAfterTicket: retireTicket, allocation: oldItem))
                }
            }
            if needsCommit {
                residencySet.commit()
            }
        }
    }

    private func beginEncodingTicket(_ ticket: UInt64) {
        let signaled = gate.event.signaledValue
        residencyLock.withLock { box in
            box.activeEncodingTicket = ticket
            guard !box.pending.isEmpty else { return }
            var removedAny = false
            box.pending.removeAll { entry in
                if signaled >= entry.retireAfterTicket {
                    residencySet.removeAllocation(entry.allocation)
                    removedAny = true
                    return true
                }
                return false
            }
            if removedAny {
                residencySet.commit()
            }
        }
    }

    private func finishEncodingTicket(_ ticket: UInt64) {
        residencyLock.withLock { box in
            box.activeEncodingTicket = nil
            if ticket > box.lastSubmittedTicket {
                box.lastSubmittedTicket = ticket
            }
        }
    }

    // MARK: - Metal 4 Transient Compiler, Pipeline & Argument Table Builders

    /// Creates a transient `MTL4Compiler` for batching multiple shader/PSO builds within an initializer.
    public func makeCompiler() -> (any MTL4Compiler)? {
        let desc = MTL4CompilerDescriptor()
        desc.label = label
        return try? device.makeCompiler(descriptor: desc)
    }

    /// Runs `body` with a single transient `MTL4Compiler` for `device` so all shaders/PSOs
    /// created across an initialization pass share one compiler and release it on scope exit.
    public static func withCompiler<R>(
        for device: any MTLDevice,
        descriptor: MTL4CompilerDescriptor = .init(),
        _ body: (any MTL4Compiler) throws -> R
    ) throws -> R {
        let compiler = try device.makeCompiler(descriptor: descriptor)
        return try body(compiler)
    }

    /// Runs `body` with a single transient `MTL4Compiler` scoped to this context's device.
    public func withCompiler<R>(
        label: String? = nil,
        _ body: (any MTL4Compiler) throws -> R
    ) throws -> R {
        let desc = MTL4CompilerDescriptor()
        desc.label = label ?? self.label
        return try Self.withCompiler(for: device, descriptor: desc, body)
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

    public func makeComputePipeline(
        library: any MTLLibrary,
        function: String,
        compiler: (any MTL4Compiler)? = nil
    ) -> (any MTLComputePipelineState)? {
        guard let comp = compiler ?? makeCompiler() else { return nil }
        let fn = MTL4LibraryFunctionDescriptor()
        fn.library = library
        fn.name = function
        let desc = MTL4ComputePipelineDescriptor()
        desc.computeFunctionDescriptor = fn
        return try? comp.makeComputePipelineState(descriptor: desc)
    }

    public func makeRenderPipeline(
        library: any MTLLibrary,
        vertex: String,
        fragment: String,
        pixelFormat: MTLPixelFormat = .bgra8Unorm,
        sampleCount: Int = 1,
        alphaBlend: Bool = false,
        compiler: (any MTL4Compiler)? = nil,
        vertexDescriptor: MTLVertexDescriptor? = nil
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
        desc.vertexDescriptor = vertexDescriptor
        desc.rasterSampleCount = max(1, sampleCount)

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
        let drawable = frame.drawable
        let committed = encodeLock.withLock { _ -> Bool in
            guard let ticket = gate.acquire(until: frame.deadline) else { return false }
            let slot = Int((ticket - 1) % UInt64(slotCount))
            beginEncodingTicket(ticket)
            defer { finishEncodingTicket(ticket) }

            let allocator = allocators[slot]
            allocator.reset()
            commandBuffer.beginCommandBuffer(allocator: allocator)
            commandBuffer.useResidencySet(residencySet)
            commandBuffer.useResidencySet(drawable.layer.residencySet)

            let ok = encode(slot, commandBuffer)
            commandBuffer.endCommandBuffer()

            let q = sharedQueue.queue
            if ok {
                sharedQueue.submitLock.withLock { _ in
                    q.waitForDrawable(drawable)
                    q.commit([commandBuffer])
                    gate.signal(q, ticket: ticket)
                    q.signalDrawable(drawable)
                }
                return true
            } else {
                sharedQueue.submitLock.withLock { _ in
                    gate.signal(q, ticket: ticket)
                }
                return false
            }
        }

        if committed {
            drawable.present()
        }
    }

    /// Synchronously renders an offscreen shared texture on `MTL4CommandQueue` for headless tests & snapshots.
    public func renderOffscreen(
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat = .bgra8Unorm,
        timeoutMS: UInt64 = 5_000,
        encode: (Int, any MTL4CommandBuffer, any MTLTexture) -> Bool
    ) -> (any MTLTexture)? {
        guard let texture = MetalOffscreen.makeTexture(device: device, width: width, height: height, pixelFormat: pixelFormat),
              let tempResidency = try? device.makeResidencySet(descriptor: MTLResidencySetDescriptor()) else {
            return nil
        }
        tempResidency.addAllocation(texture)
        tempResidency.commit()

        let timeoutSeconds = Double(max(1, timeoutMS)) / 1_000.0
        let deadline = CMClock.hostTimeClock.time + CMTime(seconds: timeoutSeconds, preferredTimescale: 1_000_000)

        let submittedTicket = encodeLock.withLock { _ -> UInt64? in
            guard let ticket = gate.acquire(until: deadline) else { return nil }
            let slot = Int((ticket - 1) % UInt64(slotCount))
            beginEncodingTicket(ticket)
            defer { finishEncodingTicket(ticket) }

            let allocator = allocators[slot]
            allocator.reset()
            commandBuffer.beginCommandBuffer(allocator: allocator)
            commandBuffer.useResidencySet(residencySet)
            commandBuffer.useResidencySet(tempResidency)

            let ok = encode(slot, commandBuffer, texture)
            commandBuffer.endCommandBuffer()

            let q = sharedQueue.queue
            if ok {
                sharedQueue.submitLock.withLock { _ in
                    q.commit([commandBuffer])
                    gate.signal(q, ticket: ticket)
                }
                return ticket
            } else {
                sharedQueue.submitLock.withLock { _ in
                    gate.signal(q, ticket: ticket)
                }
                return nil
            }
        }

        guard let ticket = submittedTicket,
              gate.event.wait(untilSignaledValue: ticket, timeoutMS: max(1, timeoutMS)) else {
            return nil
        }
        return texture
    }
}
