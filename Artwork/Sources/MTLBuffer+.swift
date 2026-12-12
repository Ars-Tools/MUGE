//
//  MTLBuffer+.swift
//  MUGE
//
//  Created by Kota on 6/2/26.
//
extension MTLBuffer {
    @inlinable
    package func withUnsafeMutableRawBufferPointer<R, E: Error>(
        _ body: (UnsafeMutableRawBufferPointer) throws (E) -> R
    ) rethrows -> R {
        try body(.init(start: contents(), count: length))
    }
}
