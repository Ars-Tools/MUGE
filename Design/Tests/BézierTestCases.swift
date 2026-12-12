//
//  BézierTestCases.swift
//  MUGE
//
//  Created by Kota on 6/1/26.
//
import Testing
@testable import Design
@Suite
struct BézierTestCases {
    let curve: Bézier.Curve = .init(p₀: .init(0.1, 0.1),
                                    p₁: .init(0.1, 0.9),
                                    p₂: .init(0.9, 0.1),
                                    p₃: .init(0.9, 0.9))
    @Test
    func length() {
        print(curve.length)
    }
    @Test
    func anchor() {
        let point = repeatElement(0.0 ... 1.0, count: 4).map(Float64.random(in:))
        print(point.map(curve.point(at:)))
        print(curve.point(at: point))
        let sequence: some Sequence<Float64> = point
        print(curve.point(at: sequence))
    }
}
