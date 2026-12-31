//
//  Gray-Scott.swift
//  MUGE
//
//  Created by Kota on 12/11/25.
//
@preconcurrency import Artwork
@preconcurrency import Metal

public struct GrayScott: Sendable {
    @usableFromInline let size: SIMD2<Int>

    @inlinable
    public init(size: SIMD2<Int>) {
        self.size = size
    }
}
