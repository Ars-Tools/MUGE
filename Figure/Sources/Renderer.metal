//
//  Renderer.metal
//  MUGE
//
//  Created by Kota on 7/29/26.
//
#include <metal_stdlib>
#include "Renderer.h"
using namespace metal;

struct IdentifiableColor {
    float4 color [[color(0)]];
    uint id [[color(1)]];
};

[[fragment]]
float4 view_only_fs_with_color(StageIn stageIn [[stage_in]],
                               constant float4 const &color [[buffer(0)]]) {
    return color;
}

[[fragment]]
IdentifiableColor identifiable_fs_with_color(StageIn stageIn [[stage_in]],
                                             constant float4 const &color [[buffer(0)]],
                                             constant uint const &id [[buffer(1)]]) {
    return {
        .color = color,
        .id = id
    };
}
