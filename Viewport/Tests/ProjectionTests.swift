import CoreGraphics
import Metal
import QuartzCore
import Testing
import simd
import Viewport

@Test func screenAndWorldAgree() throws {
    let camera = OrbitCamera.view(target: SIMD3(2,1,1), azimuth: 0.6, elevation: 0.9, distance: 6, aspect: 2)
    let p = ViewportProjection(size: CGSize(width: 800, height: 400), matrix: camera.projection)
    let source = SIMD3<Double>(1.2, 0.5, 0.9)
    let pixel = try #require(p.point(source))
    let world = try #require(p.horizontalPoint(at: pixel, height: source.z))
    #expect(simd_distance(world, source) < 0.0001)
    var mesh = LineMesh()
    mesh.box(minimum: .zero, maximum: SIMD3(1,2,3))
    #expect(mesh.vertices.count == 24)
}

private func verifyDisplayLinkClock<Link: DisplayLink>(_ linkType: Link.Type, layer: CAMetalLayer) throws {
    let link = try Link(
        layer: layer,
        preferredFrameRateRange: .targetFPS(60),
        schedule: .main,
        handler: { _ in }
    )
    defer { link.invalidate() }

    let initialSign = link.sign
    let t0 = link.time
    let b0 = link.base
    #expect(initialSign.isNumeric)
    #expect(t0.isNumeric)
    #expect(b0.isNumeric)
    #expect(link.rate > 0.5)
    #expect(link.sign == initialSign)

    link.isPaused = true
    let pausedSign = link.sign
    let pausedTime = link.time
    #expect(link.isPaused)
    #expect(link.rate == 0.0)
    #expect(pausedSign != initialSign)
    #expect(link.time == pausedTime)

    link.isPaused = false
    #expect(!link.isPaused)
    #expect(link.rate > 0.5)
    #expect(link.sign != pausedSign)
}

@Test func displayLinkSynchroniseSourcesAndInFlightGate() throws {
    let range = CAFrameRateRange.targetFPS(60)
    #expect(range.preferred == 60)
    #expect(range.maximum == 60)
    #expect(range.minimum == 30)

    let layer = CAMetalLayer()
    try verifyDisplayLinkClock(MetalDisplayLink.self, layer: layer)
    #if os(macOS)
    try verifyDisplayLinkClock(CoreVideoDisplayLink.self, layer: layer)
    #endif

    guard let device = MTLCreateSystemDefaultDevice(),
          let gate = InFlightGate(device: device, capacity: 2) else {
        return
    }
    let now = CMClock.hostTimeClock.time
    let t1 = try #require(gate.acquire(until: now))
    let t2 = try #require(gate.acquire(until: now))
    #expect(t1 == 1)
    #expect(t2 == 2)
    // Capacity saturated and deadline already reached -> non-blocking nil
    #expect(gate.acquire(until: now) == nil)
    gate.cancel(t1)
    let t3 = try #require(gate.acquire(until: CMClock.hostTimeClock.time + CMTime(value: 50, timescale: 1_000)))
    #expect(t3 == 3)
    gate.cancel(t2)
    gate.cancel(t3)
}
