import simd

/// Independent line pairs, ready for a Metal line-list draw.
public struct LineMesh: Sendable {
    public private(set) var vertices: [SIMD3<Float>] = []
    public init() {}

    public mutating func segment(_ from: SIMD3<Float>, _ to: SIMD3<Float>) {
        vertices.append(from)
        vertices.append(to)
    }

    public mutating func box(minimum: SIMD3<Float>, maximum: SIMD3<Float>) {
        for axis in 0..<3 {
            let u = (axis + 1) % 3, v = (axis + 2) % 3
            for mask in 0..<4 {
                var start = minimum
                if mask & 1 != 0 { start[u] = maximum[u] }
                if mask & 2 != 0 { start[v] = maximum[v] }
                var end = start
                end[axis] = maximum[axis]
                segment(start, end)
            }
        }
    }
}
