//
//  Camera.swift
//  MUGE
//
//  Created by Kota on 12/7/25.
//
@preconcurrency import typealias Foundation.NSObject
@preconcurrency import typealias CoreVideo.CVImageBuffer
@preconcurrency import typealias AVFoundation.AVCaptureSession
@preconcurrency import typealias AVFoundation.AVCaptureDevice
@preconcurrency import typealias AVFoundation.AVCaptureDeviceInput
@preconcurrency import typealias AVFoundation.AVCaptureOutput
@preconcurrency import typealias AVFoundation.AVCaptureVideoDataOutput
@preconcurrency import typealias AVFoundation.AVCaptureConnection
@preconcurrency import protocol AVFoundation.AVCaptureVideoDataOutputSampleBufferDelegate
@preconcurrency import typealias CoreMedia.CMSampleBuffer
@preconcurrency import func CoreMedia.CMSampleBufferGetImageBuffer
@preconcurrency import func CoreMedia.CMSampleBufferGetPresentationTimeStamp
@preconcurrency import let CoreVideo.kCVPixelBufferPixelFormatTypeKey
@preconcurrency import let CoreVideo.kCVPixelFormatType_32BGRA
@preconcurrency import typealias CoreVideo.CVBuffer
import Signal
import Synchronization
@preconcurrency import CoreImage
import Artwork
import CIArtwork

extension CVBuffer: @retroactive @unchecked Sendable {}
public final class Camera: NSObject, @unchecked Sendable {
    enum Error: Swift.Error {
        case Input
        case Output
    }
    @usableFromInline
    let avCaptureSession: AVCaptureSession
    public let cvImageBufferSubject: Property<Optional<CVImageBuffer>>
    public init(device: AVCaptureDevice) throws {
        avCaptureSession = .init()
        cvImageBufferSubject = .init(.none)
        super.init()
        let input = try AVCaptureDeviceInput(device: device)
        guard avCaptureSession.canAddInput(input) else { throw Error.Input }
        let output = AVCaptureVideoDataOutput()
        output.setSampleBufferDelegate(self, queue: .global(qos: .userInitiated))
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [:]
//        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] // MPS-Compatible
        guard avCaptureSession.canAddOutput(output) else { throw Error.Output }
        avCaptureSession.beginConfiguration()
        avCaptureSession.addInput(input)
        avCaptureSession.addOutput(output)
        avCaptureSession.commitConfiguration()
        avCaptureSession.startRunning()
    }
    deinit {
        avCaptureSession.stopRunning()
    }
}
extension Camera: AVArtwork {
    @inlinable
    public func start() {
        avCaptureSession.startRunning()
    }
    @inlinable
    public func stop() {
        avCaptureSession.stopRunning()
    }
    @inlinable
    public func cvImageBuffer(at timestamp: CFTimeInterval) -> Optional<CVImageBuffer> {
        cvImageBufferSubject.value
    }
}
private struct FrameSlotHolders: @unchecked Sendable {
    var slots: [(CVMetalTexture?, CVMetalTexture?)]
}

extension Camera: Artwork {
    public func callAsFunction(as format: Format, on queue: any MTL4CommandQueue, using compiler: any MTL4Compiler, with events: some Signal<(SIMD2<Float64>, GestureEvent)>) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
        let device = queue.device
        let slotCount = max(1, format.slot)
        var memory: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, .none, device, .none, &memory) == kCVReturnSuccess,
              let cache = memory else {
            throw Error.Output
        }
        let rgb = try Blit.Uni(with: compiler, to: format.output, slotCount: slotCount, scale: .init(1, -1), name: "RGB2RGB")
        let yuv = try Blit.Bi(with: compiler, to: format.output, slotCount: slotCount, scale: .init(1, -1), name: "YCbCr2RGB")
        let slotResidencies = try (0..<slotCount).map { _ in
            try device.makeResidencySet(descriptor: .init())
        }
        let holders = Mutex(FrameSlotHolders(slots: Array(repeating: (nil, nil), count: slotCount)))
        nonisolated(unsafe) let textureCache = cache
        nonisolated(unsafe) let residencies = slotResidencies

        return { [cvImageBufferSubject] cursor, commandBuffer, target in
            guard let buffer = cvImageBufferSubject.value else { return }
            let slot = ((cursor.slot % slotCount) + slotCount) % slotCount
            let residency = residencies[slot]

            switch CVPixelBufferGetPixelFormatType(buffer) {
            case kCVPixelFormatType_32RGBA:
                assert(!CVPixelBufferIsPlanar(buffer))
                var cvMetalTexture: CVMetalTexture?
                guard CVMetalTextureCacheCreateTextureFromImage(
                    .none, textureCache, buffer, .none, .rgba8Unorm,
                    CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &cvMetalTexture
                ) == kCVReturnSuccess,
                let cvTex = cvMetalTexture,
                let texture = CVMetalTextureGetTexture(cvTex) else { return }
                holders.withLock { $0.slots[slot] = (cvTex, nil) }
                residency.removeAllAllocations()
                residency.addAllocation(texture)
                residency.commit()
                commandBuffer.useResidencySet(residency)
                rgb.render(to: target, with: commandBuffer, primary: texture, slot: slot)

            case kCVPixelBufferPixelFormatType_32BGRA_compat:
                assert(!CVPixelBufferIsPlanar(buffer))
                var cvMetalTexture: CVMetalTexture?
                guard CVMetalTextureCacheCreateTextureFromImage(
                    .none, textureCache, buffer, .none, .bgra8Unorm,
                    CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &cvMetalTexture
                ) == kCVReturnSuccess,
                let cvTex = cvMetalTexture,
                let texture = CVMetalTextureGetTexture(cvTex) else { return }
                holders.withLock { $0.slots[slot] = (cvTex, nil) }
                residency.removeAllAllocations()
                residency.addAllocation(texture)
                residency.commit()
                commandBuffer.useResidencySet(residency)
                rgb.render(to: target, with: commandBuffer, primary: texture, slot: slot)

            case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
                assert(CVPixelBufferIsPlanar(buffer))
                assert(CVPixelBufferGetPlaneCount(buffer) == 2)
                var yPlane: CVMetalTexture?
                var cPlane: CVMetalTexture?
                guard CVMetalTextureCacheCreateTextureFromImage(
                    .none, textureCache, buffer, .none, .r8Unorm,
                    CVPixelBufferGetWidthOfPlane(buffer, 0), CVPixelBufferGetHeightOfPlane(buffer, 0), 0, &yPlane
                ) == kCVReturnSuccess,
                CVMetalTextureCacheCreateTextureFromImage(
                    .none, textureCache, buffer, .none, .rg8Unorm,
                    CVPixelBufferGetWidthOfPlane(buffer, 1), CVPixelBufferGetHeightOfPlane(buffer, 1), 1, &cPlane
                ) == kCVReturnSuccess,
                let cvY = yPlane,
                let cvC = cPlane,
                let texY = CVMetalTextureGetTexture(cvY),
                let texC = CVMetalTextureGetTexture(cvC) else {
                    return
                }
                holders.withLock { $0.slots[slot] = (cvY, cvC) }
                residency.removeAllAllocations()
                residency.addAllocations([texY, texC])
                residency.commit()
                commandBuffer.useResidencySet(residency)
                yuv.render(to: target, with: commandBuffer, primary: texY, secondary: texC, slot: slot)

            default:
                break
            }
        }
    }
}

private let kCVPixelBufferPixelFormatType_32BGRA_compat = kCVPixelFormatType_32BGRA
//extension Camera: CVImageSource {
//    @inlinable
//    public var cvImage: Optional<CVImageBuffer> {
//        avCaptureSession.isRunning ? cvImageBufferSubject.value : .none
//    }
//}
extension Camera: Signal {
    public typealias Element = CVImageBuffer
    @discardableResult
    public func subscribe(_ yield: @escaping @Sendable (CVImageBuffer) -> Void) -> any CancellableToken {
        cvImageBufferSubject.compactMap { $0 }.subscribe(yield)
    }
}
extension Camera: AVCaptureVideoDataOutputSampleBufferDelegate {
    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        CMSampleBufferGetImageBuffer(sampleBuffer).map(cvImageBufferSubject.send)
    }
    public func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
    }
}
