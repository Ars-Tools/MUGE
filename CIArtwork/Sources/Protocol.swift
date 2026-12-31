//
//  Protocol.swift
//  MUGE
//
//  Created by Kota on 12/3/25.
//
@_exported @preconcurrency import CoreImage
@_exported @preconcurrency import CoreImage.CIFilterBuiltins
import Artwork
import Signal
import Synchronization
import Viewport

public protocol CIArtwork: Artwork {
    func ciImage(at: CFTimeInterval) -> Optional<CIImage>
}

@usableFromInline
enum CIArtworkError: Swift.Error {
    case resourceCreationFailed
}

private struct CISlotPool: @unchecked Sendable {
    var textures: [(any MTLTexture)?]
    var nextValue: UInt64 = 1
}

extension CIArtwork where Self: Sendable {
    public func callAsFunction(
        as format: Format,
        on queue: any MTL4CommandQueue,
        using compiler: any MTL4Compiler,
        with events: some Signal<(SIMD2<Float64>, GestureEvent)>
    ) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
        let device = queue.device
        let slotCount = max(1, format.slot)
        // CoreImage OS SDK requires a legacy MTLCommandQueue for CIRenderDestination;
        // cross-queue GPU ordering to MTL4CommandQueue uses MTLSharedEvent + intermediate slot textures.
        guard let ciQueue = device.makeCommandQueue(),
              let syncEvent = device.makeSharedEvent() else {
            throw CIArtworkError.resourceCreationFailed
        }
        let ciContext = CIContext(mtlCommandQueue: ciQueue)
        let blit = try Blit.Uni(
            with: compiler,
            to: format.output,
            slotCount: slotCount,
            scale: .init(1, -1),
            name: "RGB2RGB"
        )
        let slotResidencies = try (0..<slotCount).map { _ in
            try device.makeResidencySet(descriptor: .init())
        }

        let pool = Mutex(CISlotPool(textures: Array(repeating: nil, count: slotCount)))
        nonisolated(unsafe) let residencies = slotResidencies

        return { cursor, commandBuffer, target in
            guard let image = ciImage(at: cursor.timestamp) else { return }
            let extent = image.extent
            let width = extent.isInfinite || extent.width <= 0 ? max(1, target.width) : max(1, min(8192, Int(extent.width.rounded(.up))))
            let height = extent.isInfinite || extent.height <= 0 ? max(1, target.height) : max(1, min(8192, Int(extent.height.rounded(.up))))
            let renderImage = extent.isInfinite
                ? image.cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
                : image

            let slot = ((cursor.slot % slotCount) + slotCount) % slotCount
            let acquired: (any MTLTexture, UInt64)? = pool.withLock { state in
                let tex: any MTLTexture
                if let existing = state.textures[slot], existing.width == width, existing.height == height {
                    tex = existing
                } else {
                    let desc = MTLTextureDescriptor.texture2DDescriptor(
                        pixelFormat: .rgba8Unorm,
                        width: width,
                        height: height,
                        mipmapped: false
                    )
                    desc.usage = [.shaderRead, .shaderWrite, .renderTarget]
                    desc.storageMode = .private
                    guard let created = device.makeTexture(descriptor: desc) else { return nil }
                    state.textures[slot] = created
                    let res = residencies[slot]
                    res.removeAllAllocations()
                    res.addAllocation(created)
                    res.commit()
                    tex = created
                }
                let val = state.nextValue
                state.nextValue &+= 1
                return (tex, val)
            }
            guard let (intermediate, value) = acquired else { return }

            guard let ciCmdBuf = ciQueue.makeCommandBuffer() else { return }
            let destination = CIRenderDestination(
                width: width,
                height: height,
                pixelFormat: .rgba8Unorm,
                commandBuffer: ciCmdBuf,
                mtlTextureProvider: { intermediate }
            )
            do {
                _ = try ciContext.startTask(toRender: renderImage, to: destination)
            } catch {
                return
            }
            ciCmdBuf.encodeSignalEvent(syncEvent, value: value)
            ciCmdBuf.commit()

            Metal4Context.withCommandQueue(for: device) { q in
                q.waitForEvent(syncEvent, value: value)
            }
            commandBuffer.useResidencySet(residencies[slot])
            blit.render(to: target, with: commandBuffer, primary: intermediate, slot: slot)
        }
    }
}

extension CIImage: CIArtwork {
    public func ciImage(at: CFTimeInterval) -> Optional<CIImage> {
        .some(self)
    }
}

extension CIFilter: CIArtwork {
    public func ciImage(at: CFTimeInterval) -> Optional<CIImage> {
        outputImage
    }
}
