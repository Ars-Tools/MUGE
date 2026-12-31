import CoreGraphics
import simd

/// Z-up, right-handed camera. All scene coordinates use the same world units.
public enum OrbitCamera {
    public static func view(target: SIMD3<Float>, azimuth: Float, elevation: Float,
                            distance: Float, aspect: Float, verticalFOV: Float = 42 * .pi / 180,
                            near: Float = 0.08, far: Float = 16) -> (projection: simd_float4x4, eye: SIMD3<Float>) {
        let clampedElev = max(-1.56, min(1.56, elevation))
        let clampedDist = max(0.001, distance)
        let eye = target + clampedDist * SIMD3<Float>(
            cos(clampedElev) * sin(azimuth),
            -cos(clampedElev) * cos(azimuth),
            sin(clampedElev)
        )

        let viewMat = Self.lookAtRHZUp(eye: eye, center: target, up: SIMD3<Float>(0, 0, 1))
        let projMat = Self.perspectiveRHZO(fovYRadians: verticalFOV, aspect: aspect, nearZ: near, farZ: far)

        return (projMat * viewMat, eye)
    }

    public static func orthographic(
        target: SIMD3<Float>,
        azimuth: Float,
        elevation: Float,
        distance: Float = 6.0,
        orthoHeight: Float = 2.6,
        aspect: Float,
        near: Float = 0.08,
        far: Float = 20
    ) -> (projection: simd_float4x4, eye: SIMD3<Float>) {
        let clampedElev = max(-1.56, min(1.56, elevation))
        let clampedDist = max(0.001, distance)
        let eye = target + clampedDist * SIMD3<Float>(
            cos(clampedElev) * sin(azimuth),
            -cos(clampedElev) * cos(azimuth),
            sin(clampedElev)
        )

        let viewMat = Self.lookAtRHZUp(eye: eye, center: target, up: SIMD3<Float>(0, 0, 1))
        let height = max(0.05, orthoHeight)
        let width = height * max(0.05, aspect)
        let projMat = Self.orthoRHZO(width: width, height: height, nearZ: near, farZ: far)

        return (projMat * viewMat, eye)
    }

    private static func lookAtRHZUp(eye: SIMD3<Float>, center: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
        let f = simd_normalize(center - eye)
        let s = simd_normalize(simd_cross(f, up))
        let u = simd_cross(s, f)
        return simd_float4x4(
            SIMD4<Float>(s.x, u.x, -f.x, 0.0),
            SIMD4<Float>(s.y, u.y, -f.y, 0.0),
            SIMD4<Float>(s.z, u.z, -f.z, 0.0),
            SIMD4<Float>(-simd_dot(s, eye), -simd_dot(u, eye), simd_dot(f, eye), 1.0)
        )
    }

    private static func perspectiveRHZO(fovYRadians: Float, aspect: Float, nearZ: Float, farZ: Float) -> simd_float4x4 {
        let clampedFOV = min(max(fovYRadians, 0.01), .pi - 0.01)
        let n = max(1e-4, nearZ)
        let f = max(n + 1e-3, farZ)
        let ys = 1.0 / tan(clampedFOV * 0.5)
        let xs = ys / max(0.05, aspect)
        let zs = f / (n - f)
        return simd_float4x4(
            SIMD4<Float>(xs, 0.0, 0.0, 0.0),
            SIMD4<Float>(0.0, ys, 0.0, 0.0),
            SIMD4<Float>(0.0, 0.0, zs, -1.0),
            SIMD4<Float>(0.0, 0.0, n * zs, 0.0)
        )
    }

    private static func orthoRHZO(width: Float, height: Float, nearZ: Float, farZ: Float) -> simd_float4x4 {
        let f = max(nearZ + 1e-3, farZ)
        let xs = 2.0 / max(1e-4, width)
        let ys = 2.0 / max(1e-4, height)
        let zs = 1.0 / (nearZ - f)
        let tz = nearZ * zs
        return simd_float4x4(
            SIMD4<Float>(xs, 0.0, 0.0, 0.0),
            SIMD4<Float>(0.0, ys, 0.0, 0.0),
            SIMD4<Float>(0.0, 0.0, zs, 0.0),
            SIMD4<Float>(0.0, 0.0, tz, 1.0)
        )
    }
}

public struct ViewportProjection: Sendable {
    public let size: CGSize
    public let matrix: simd_float4x4

    public init(size: CGSize, matrix: simd_float4x4) {
        self.size = size
        self.matrix = matrix
    }

    public func point(_ world: SIMD3<Double>) -> CGPoint? {
        let clip = matrix * SIMD4<Float>(SIMD3<Float>(world), 1)
        guard clip.w > 0, clip.z >= 0, clip.z <= clip.w else { return nil }
        return CGPoint(x: size.width * CGFloat(1 + clip.x / clip.w) / 2,
                       y: size.height * CGFloat(1 - clip.y / clip.w) / 2)
    }

    /// Returns `(nearWorldPoint, nearToFarVector)` for `screen` in viewport point coordinates.
    /// Note: the second element spans from the `near` clip plane (`t = 0`) to the `far` clip plane (`t = 1`).
    public func ray(at screen: CGPoint) -> (SIMD3<Double>, SIMD3<Double>)? {
        guard size.width > 0, size.height > 0 else { return nil }
        let inverse = matrix.inverse
        let clip = SIMD4<Float>(Float(2 * screen.x / size.width - 1), Float(1 - 2 * screen.y / size.height), 0, 1)
        let near = inverse * clip
        let far = inverse * (clip + SIMD4<Float>(0, 0, 1, 0))
        let origin = SIMD3<Double>(SIMD3(near.x, near.y, near.z) / near.w)
        let direction = SIMD3<Double>(SIMD3(far.x, far.y, far.z) / far.w) - origin
        guard origin.x.isFinite, origin.y.isFinite, origin.z.isFinite,
              direction.x.isFinite, direction.y.isFinite, direction.z.isFinite else { return nil }
        return (origin, direction)
    }

    public func horizontalPoint(at screen: CGPoint, height: Double) -> SIMD3<Double>? {
        guard let (origin, direction) = ray(at: screen) else { return nil }
        guard abs(direction.z) > 1e-6 else { return nil }
        let distance = (height - origin.z) / direction.z
        guard (0...1).contains(distance) else { return nil }
        return origin + direction * distance
    }

    public func height(from position: SIMD3<Double>, translation: CGFloat) -> Double {
        let origin = matrix * SIMD4<Float>(SIMD3<Float>(position), 1)
        guard abs(origin.w) > 1e-6 else { return position.z }

        let invW = 1.0 / origin.w
        let ndcY = origin.y * invW
        let c0 = matrix.columns.0
        let c1 = matrix.columns.1
        let vertical = matrix.columns.2

        let jx = (c0.y - ndcY * c0.w) * invW
        let jy = (c1.y - ndcY * c1.w) * invW
        let jz = (vertical.y - ndcY * vertical.w) * invW
        let jRef = (jx * jx + jy * jy + jz * jz).squareRoot()
        guard jRef > 1e-9, jRef.isFinite else { return position.z }

        let offset = Float(2 * translation / max(1, size.height))
        let ndcDenom = jz + offset * vertical.w * invW
        let minFloor = 0.15 * jRef
        let effectiveDenom = max(ndcDenom, minFloor)
        let deltaZ = Double(-offset / effectiveDenom)
        guard deltaZ.isFinite else { return position.z }
        return position.z + deltaZ
    }

}
