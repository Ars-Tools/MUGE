import CoreGraphics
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

@Test func metalRendererTimelineAndFrameRateRange() throws {
    let range = CAFrameRateRange.targetFPS(60)
    #expect(range.preferred == 60)
    #expect(range.maximum == 60)
    #expect(range.minimum == 30)

    guard let renderer = MetalRenderer(maxInFlightFrames: 2) else {
        return
    }
    #expect(renderer.elapsedSeconds(at: 100.25) == 0)
    #expect(abs(renderer.elapsedSeconds(at: 101.75) - 1.5) < 1e-5)
    renderer.resetTimeline()
    #expect(renderer.elapsedSeconds(at: 250.0) == 0)
}
