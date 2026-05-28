//
//  Point+Editor.swift
//  MUGE
//
//  Created by Kota on 5/28/26.
//

import simd

extension Point {
    @usableFromInline
    struct EditorUniform {
        @usableFromInline var position: SIMD4<Float32>
        @usableFromInline var color: SIMD4<Float32>
        @usableFromInline var metrics: SIMD4<Float32>

        @usableFromInline
        init(point: Point, style: Style) {
            position = .init(Float32(point.position.x), Float32(point.position.y), 0, 0)
            color = style.color
            metrics = .init(style.radius, 0, 0, 0)
        }
    }
}
