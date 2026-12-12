//
//  Line.swift
//  MUGE
//
//  Created by Kota on 6/3/26.
//

public enum Line {
    public protocol `Protocol`: Sendable {
        var p₀: SIMD2<Float64> { get set }
        var p₁: SIMD2<Float64> { get set }
    }
    public struct Stroke: Protocol, BitwiseCopyable {
        public var p₀: SIMD2<Float64>
        public var p₁: SIMD2<Float64>
    }
}
