//
//  FigureTestCases.swift
//  MUGE
//
//  Created by Kota on 7/28/26.
//

import Artwork
import Dispatch
import Metal
import Signal
import Synchronization
import Testing
import Viewport
@testable import Figure

@Suite
struct FigureTestCases {
    @Test
    func pickIDZeroIsReserved() {
        #expect(PickID.none.rawValue == 0)
        #expect(PickID.none.isNone)
        #expect(!PickID(rawValue: 1).isNone)
    }

    @Test
    func pickTargetsDistinguishShapesAndHandles() {
        let shape = ShapeID(rawValue: 42)
        let handle = HandleID(rawValue: 3)

        #expect(PickTarget.shape(shape) != PickTarget.handle(shape: shape, handle: handle))
    }

    @Test
    func identifiableTriangleRendersAndPicksTopHalfCorrectly() throws {
        guard let context = Metal4Context(slotCount: 2, label: "Figure.Test") else { return }
        let hitCount = Atomic<Int>(0)
        let callbackQueue = DispatchQueue(label: "Figure.Test.Pick")
        // Triangle located strictly in upper half of screen (NDC y in [0.2, 0.9] -> bottom-up pt.y in [0.6, 0.95])
        let upperTri = Triangle(.init(-0.5, 0.2), .init(0.5, 0.2), .init(0.0, 0.9))
        let art = [
            upperTri.onGesture { _, _ in
                _ = hitCount.add(1, ordering: .acquiringAndReleasing)
            }
        ].artwork(clear: .init(), color: .init(0, 1, 0, 1), queue: callbackQueue)

        let relay = Relay<(SIMD2<Double>, GestureEvent)>()
        let kernel = try context.withCompiler { compiler in
            try art(
                as: Format(interval: 1.0 / 60.0, slot: context.slotCount, signal: context.gate.event, output: .bgra8Unorm),
                on: context.queue,
                using: compiler,
                with: relay
            )
        }

        let tex = try #require(context.renderOffscreen(width: 64, height: 64) { slot, cmdBuf, target in
            kernel(Cursor(timestamp: 0.0, slot: slot), cmdBuf, target)
            return true
        })
        _ = tex

        // Tap inside upper triangle (pt.x = 0.5, pt.y = 0.72 bottom-up) -> must hit!
        relay.send((SIMD2<Double>(0.5, 0.72), .tap(count: 1)))
        callbackQueue.sync {}
        #expect(hitCount.load(ordering: .acquiring) == 1)

        // Tap in lower half (pt.x = 0.5, pt.y = 0.20 bottom-up) -> must NOT hit!
        relay.send((SIMD2<Double>(0.5, 0.20), .tap(count: 1)))
        callbackQueue.sync {}
        #expect(hitCount.load(ordering: .acquiring) == 1)
    }
}
