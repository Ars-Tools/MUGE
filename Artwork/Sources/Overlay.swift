//
//  Overlay.swift
//  MUGE
//
//  Created by Kota on 5/28/26.
//
extension Sequence where Element: Artwork {
    public func callAsFunction(as format: Format, on queue: any MTL4CommandQueue, using compiler: any MTL4Compiler, with events: some Signal<(SIMD2<Float64>, GestureEvent)>) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
        let kernel = try map { try $0(as: format, on: queue, using: compiler, with: events) }.reversed()
        return { cursor, command, target in
            kernel.forEach {
                $0(cursor, command, target)
            }
        }
    }
}
extension Array: Artwork where Element: Artwork {}
extension ArraySlice: Artwork where Element: Artwork {}
