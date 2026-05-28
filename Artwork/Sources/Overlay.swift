//
//  Overlay.swift
//  MUGE
//
//  Created by Kota on 5/28/26.
//
extension Sequence where Element: Artwork {
    public func callAsFunction(as format: MTLPixelFormat, on queue: any MTL4CommandQueue, signal: some Publisher<(SIMD2<Float64>, any Gesture), Never>) throws -> @Sendable (CFTimeInterval, any MTL4CommandBuffer, any MTLTexture) -> Void {
        let kernel = try map { try $0(as: format, on: queue, signal: signal) }.reversed()
        return { timestamp, command, target in
            kernel.forEach {
                $0(timestamp, command, target)
            }
        }
    }
}
extension Array: Artwork where Element: Artwork {}
extension ArraySlice: Artwork where Element: Artwork {}
