//
//  BezierTestCases.swift
//  MUGE
//
//  Created by Kota on 6/1/26.
//
import Artwork
import Metal
import Signal
import Testing
import Viewport
import simd
@testable import Design

@Suite
struct BezierTestCases {
    let curve = Bézier.Curve(
        p₀: .init(0.1, 0.1),
        p₁: .init(0.1, 0.9),
        p₂: .init(0.9, 0.1),
        p₃: .init(0.9, 0.9)
    )

    @Test
    func arcLengthAndEqualSplitsAgree() {
        let modern = Bezier(
            start: curve.p₀,
            control0: curve.p₁,
            control1: curve.p₂,
            end: curve.p₃
        )
        #expect(abs(curve.length - modern.length) < 1e-5)

        let segments = modern.splitByLength(into: 4)
        #expect(segments.count == 4)
        let targetLen = modern.length / 4.0
        for seg in segments {
            #expect(abs(seg.length - targetLen) < 1e-4)
        }
        #expect(simd_distance(segments.first!.start, modern.start) < 1e-12)
        #expect(simd_distance(segments.last!.end, modern.end) < 1e-12)
    }

    @Test
    func vectorizedPointEvaluationMatchesScalarAndSequence() {
        let ts: [Float64] = [0.0, 0.17, 0.43, 0.79, 1.0]
        let scalarPts = ts.map(curve.point(at:))
        let accelPts = curve.point(at: ts)
        let seq: AnySequence<Float64> = AnySequence(ts)
        let seqPts = curve.point(at: seq)

        #expect(accelPts.count == ts.count)
        #expect(seqPts.count == ts.count)
        for i in ts.indices {
            #expect(simd_distance(accelPts[i], scalarPts[i]) < 1e-12)
            #expect(simd_distance(seqPts[i], scalarPts[i]) < 1e-12)
        }
        #expect(simd_distance(accelPts.first!, curve.p₀) < 1e-12)
        #expect(simd_distance(accelPts.last!, curve.p₃) < 1e-12)
    }

    @Test
    func pointKernelRadiusLayoutAndDesignOffscreenRender() throws {
        guard let context = Metal4Context(slotCount: 2, label: "Design.Test") else { return }
        let residency = try context.device.makeResidencySet(descriptor: .init())
        let kernel = try context.withCompiler { compiler in
            try Point.Kernel(instance: 3, as: .bgra8Unorm, with: compiler, in: residency)
        }
        #expect(kernel.radius.count == 3)
        kernel.radius[1] = 0.25
        #expect(abs(kernel.radius[1] - 0.25) < 1e-6)
        #expect(abs(kernel.radius[0] - 5e-3) < 1e-6)

        let bezierRenderer = Bezier.preview.artwork(style: Bezier.previewStyle)
        let pointRenderer = Point(x: 0.5, y: 0.5).artwork(style: .init(color: .init(1, 0, 0, 1), radius: 6))
        let relay = Relay<(SIMD2<Double>, GestureEvent)>()
        let (bKernel, pKernel) = try context.withCompiler { compiler in
            let bk = try bezierRenderer(
                as: Format(interval: 1.0 / 60.0, slot: context.slotCount, signal: context.gate.event, output: .bgra8Unorm),
                on: context.queue,
                using: compiler,
                with: relay
            )
            let pk = try pointRenderer(
                as: Format(interval: 1.0 / 60.0, slot: context.slotCount, signal: context.gate.event, output: .bgra8Unorm),
                on: context.queue,
                using: compiler,
                with: relay
            )
            return (bk, pk)
        }

        let tex = try #require(context.renderOffscreen(width: 64, height: 64) { slot, cmdBuf, target in
            let clearPass = MTL4RenderPassDescriptor()
            clearPass.colorAttachments[0].texture = target
            clearPass.colorAttachments[0].loadAction = .clear
            clearPass.colorAttachments[0].storeAction = .store
            if let enc = cmdBuf.makeRenderCommandEncoder(descriptor: clearPass) {
                enc.endEncoding()
            }
            bKernel(Cursor(timestamp: 0, slot: slot), cmdBuf, target)
            pKernel(Cursor(timestamp: 0, slot: slot), cmdBuf, target)
            return true
        })
        var centerPixel = [UInt8](repeating: 0, count: 4)
        tex.getBytes(&centerPixel, bytesPerRow: 256, from: MTLRegionMake2D(32, 32, 1, 1), mipmapLevel: 0)
        // Red point at center (0.5, 0.5) -> BGRA8 R == 255
        #expect(centerPixel[2] == 255)
        #expect(centerPixel[3] == 255)
    }
}
