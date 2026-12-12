//
//  Triangle.metal
//  MUGE
//
//  Created by Kota on 7/29/26.
//
#include <metal_stdlib>
#include "Renderer.h"
using namespace metal;

[[vertex]]
StageIn triangle_vs(constant float2 const *vertices [[buffer(0)]],
                    uint const vertexID [[vertex_id]]) {
    return {
        .position = float4(vertices[vertexID], 0.0, 1.0)
    };
}
