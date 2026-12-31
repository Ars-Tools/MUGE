//
//  Line2D.metal
//  MUGE
//
//  Created by Kota on 12/12/25.
//
#include <metal_stdlib>
using namespace metal;

constant uint const N [[ function_constant(0) ]];

struct Stage {
    float4 position [[ position ]];
};

[[vertex]]
Stage line2Dvs(constant float const *x [[ buffer(0) ]],
               constant float const *y [[ buffer(1) ]],
               constant uint const &k [[ buffer(2) ]],
               uint const iid [[ instance_id ]],
               uint const vid [[ vertex_id ]]) {
    uint const idx = iid * N + (vid + k) % N;
    return {
        .position = float4(x[idx], y[idx], 0.0f, 1.0f)
    };
}

[[fragment]]
half4 line2Dfs(Stage in [[ stage_in ]]) {
    return half4(1.0h);
}
