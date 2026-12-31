import CoreGraphics
import Testing
import Viewport
import simd

@Test func orthographicParallelRaysAndZeroForeshortening() throws {
    let target = SIMD3<Float>(0.0, 0.0, 1.2)
    let nearZ: Float = 0.08
    let farZ: Float = 20.0
    let cam = OrbitCamera.orthographic(
        target: target,
        azimuth: 0.45,
        elevation: 0.55,
        distance: 8.0,
        orthoHeight: 4.0,
        aspect: 1.6,
        near: nearZ,
        far: farZ
    )
    let vp = ViewportProjection(size: CGSize(width: 800, height: 500), matrix: cam.projection)

    let p1 = CGPoint(x: 120, y: 95)
    let p2 = CGPoint(x: 680, y: 410)
    let (o1, d1) = try #require(vp.ray(at: p1))
    let (o2, d2) = try #require(vp.ray(at: p2))

    #expect(simd_distance(o1, o2) > 0.1)
    #expect(simd_length(simd_normalize(d1) - simd_normalize(d2)) < 1e-6)
    #expect(abs(simd_length(d1) - Double(farZ - nearZ)) < 1e-4)

    let forwardF = simd_normalize(target - cam.eye)
    let clipNear = cam.projection * SIMD4<Float>(cam.eye + nearZ * forwardF, 1.0)
    let clipFar = cam.projection * SIMD4<Float>(cam.eye + farZ * forwardF, 1.0)
    #expect(abs(clipNear.z) < 1e-6)
    #expect(abs(clipNear.w - 1.0) < 1e-6)
    #expect(abs(clipFar.z - 1.0) < 1e-6)
    #expect(abs(clipFar.w - 1.0) < 1e-6)

    let center = SIMD3<Double>(target)
    let forward = SIMD3<Double>(forwardF)
    let right = simd_normalize(simd_cross(forward, SIMD3<Double>(0, 0, 1)))

    let nearA = try #require(vp.point(center - 2.0 * forward - 0.5 * right))
    let nearB = try #require(vp.point(center - 2.0 * forward + 0.5 * right))
    let farA = try #require(vp.point(center + 2.0 * forward - 0.5 * right))
    let farB = try #require(vp.point(center + 2.0 * forward + 0.5 * right))

    let spanNear = hypot(nearB.x - nearA.x, nearB.y - nearA.y)
    let spanFar = hypot(farB.x - farA.x, farB.y - farA.y)
    #expect(abs(spanNear - spanFar) < 1e-4)
    #expect(abs(spanNear - 125.0) < 1e-3)
}

@Test func orthographicRoundTripTopDownAndOblique() throws {
    let target = SIMD3<Float>(0.5, -0.25, 1.0)
    let elevations: [Float] = [1.48, 0.35]
    let samples: [SIMD3<Double>] = [
        SIMD3<Double>(0.5, -0.25, 1.0),
        SIMD3<Double>(1.2, 0.3, 1.35),
        SIMD3<Double>(-0.4, -0.7, 0.65),
    ]

    for elevation in elevations {
        let cam = OrbitCamera.orthographic(
            target: target,
            azimuth: 0.6,
            elevation: elevation,
            distance: 6.0,
            orthoHeight: 3.2,
            aspect: 2.0
        )
        let vp = ViewportProjection(size: CGSize(width: 1000, height: 500), matrix: cam.projection)
        for sample in samples {
            let screen = try #require(vp.point(sample))
            let recovered = try #require(vp.horizontalPoint(at: screen, height: sample.z))
            #expect(simd_distance(recovered, sample) < 1e-5)
        }
    }
}

@Test func orthographicHeightDragScalesWithOrthoHeight() throws {
    let target = SIMD3<Float>(0.0, 0.0, 1.0)
    let size = CGSize(width: 800, height: 400)
    let sample = SIMD3<Double>(0.4, -0.3, 1.2)
    let dragPixels: CGFloat = 40.0

    for orthoHeight: Float in [2.6, 10.0] {
        let cam = OrbitCamera.orthographic(
            target: target,
            azimuth: 0.4,
            elevation: 0.5,
            distance: 12.0,
            orthoHeight: orthoHeight,
            aspect: Float(size.width / size.height),
            near: 0.08,
            far: 40.0
        )
        let vp = ViewportProjection(size: size, matrix: cam.projection)
        let p0 = try #require(vp.point(sample))
        let z1 = vp.height(from: sample, translation: dragPixels)
        let p1 = try #require(vp.point(SIMD3<Double>(sample.x, sample.y, z1)))
        #expect(abs((p1.y - p0.y) - dragPixels) < 1e-2)
    }
}
