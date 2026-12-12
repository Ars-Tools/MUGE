//
//  Point.metal
//  MUGE
//
//  Created by Kota on 5/28/26.
//

#include <metal_stdlib>
using namespace metal;
constant uint point_parallelism_count = 64;
typedef float2 point_t;
typedef float4 point_attr_t; // color (xyz) + radius (w)
typedef struct {
    float4 const position [[ position ]];
    float2 const local;
    half4 const color;
} point_stage_t;

[[mesh]]
void point_square_ms(mesh<point_stage_t, void, 4, 2, topology::triangle> out,
                     device point_t const * const instance [[ buffer(0) ]],
                     device point_attr_t const * const attr [[ buffer(1) ]],
                     constant uint32_t const & count [[ buffer(2) ]],
                     uint32_t const lid [[ thread_position_in_threadgroup ]],
                     uint32_t const gid [[ threadgroup_position_in_grid ]]) {
    vec<float, 2> const centre = instance[gid];
    vec<half, 4> const colour(vec<half, 3>(attr[gid].xyz), 1);
    float const radius = attr[gid].w;
    switch ( lid ) {
        case 0:
            out.set_primitive_count(2);
            out.set_index(0, 0);
            out.set_vertex(0, {
                .position = float4(fma(float2(-1, -1), radius, centre), 0, 1),
                .local = float2(-1, -1),
                .color = colour
            });
            break;
        case 1:
            out.set_index(1, 1);
            out.set_index(5, 1);
            out.set_vertex(1, {
                .position = float4(fma(float2( 1, -1), radius, centre), 0, 1),
                .local = float2( 1, -1),
                .color = colour
            });
            break;
        case 2:
            out.set_index(2, 2);
            out.set_index(4, 2);
            out.set_vertex(2, {
                .position = float4(fma(float2(-1,  1), radius, centre), 0, 1),
                .local = float2(-1,  1),
                .color = colour
            });
            break;
        case 3:
            out.set_index(3, 3);
            out.set_vertex(3, {
                .position = float4(fma(float2( 1,  1), radius, centre), 0, 1),
                .local = float2( 1,  1),
                .color = colour
            });
            break;
    }
}
[[mesh]]
[[max_total_threads_per_threadgroup(point_parallelism_count)]]
void point_square_vs(mesh<point_stage_t, void, point_parallelism_count * 4, point_parallelism_count, topology::triangle> out,
                     device point_t const * const instance [[ buffer(0) ]],
                     device point_attr_t const * const attr [[ buffer(1) ]],
                     constant uint32_t const & count [[ buffer(2) ]],
                     uint32_t const lid [[ thread_index_in_threadgroup ]],
                     uint32_t const tid [[ thread_position_in_grid ]]) {
    uint32_t const index = tid / 2;
    if ( index < count ) {
        vec<float, 2> const centre(instance[index]);
        vec<half, 4> const colour(vec<half, 3>(attr[index].xyz), 1);
        float const radius = attr[index].w;
        if ( !lid )
            out.set_primitive_count(point_parallelism_count);
        if ( lid % 2 ) {
            out.set_vertex(lid * 4 + 0, {
                .position = float4(fma(float2(-1, -1), radius, centre), 0, 1),
                .local = float2(-1, -1),
                .color = colour
            });
            out.set_vertex(lid * 4 + 1, {
                .position = float4(fma(float2( 1, -1), radius, centre), 0, 1),
                .local = float2( 1, -1),
                .color = colour
            });
            out.set_index(lid * 6 + 0, lid * 4 + 0);
            out.set_index(lid * 6 + 1, lid * 4 + 1);
            out.set_index(lid * 6 + 2, lid * 4 + 2);
        } else {
            out.set_vertex(lid * 4 + 2, {
                .position = float4(fma(float2(-1,  1), radius, centre), 0, 1),
                .local = float2(-1,  1),
                .color = colour
            });
            out.set_vertex(lid * 4 + 3, {
                .position = float4(fma(float2( 1,  1), radius, centre), 0, 1),
                .local = float2( 1,  1),
                .color = colour
            });
            out.set_index(lid * 6 + 3, lid * 4 + 3);
            out.set_index(lid * 6 + 4, lid * 4 + 2);
            out.set_index(lid * 6 + 5, lid * 4 + 1);
        }
    }
}
[[fragment]]
half4 point_square_fs(point_stage_t in [[ stage_in ]]) {
    return 1;
}

[[fragment]]
half4 point_circle_fs(point_stage_t in [[ stage_in ]]) {
    float const alpha = length_squared(in.local);
    if ( 1 < alpha )
        discard_fragment();
    return half4(in.color.xyz, half(sqrt(1.0 - alpha)));
}


constant int pointVertexCount = 4;
constant int pointPrimitiveCount = 2;
constant int pointIndexCount = 3 * pointPrimitiveCount;

struct PointUniforms {
    float4 position;
};

struct PointScene {
    float4 color;
    float4 metrics;
    uint4 counts;
};

struct PointStage {
    float4 position [[position]];
    float2 local;
};

float4 pointClipPosition(float2 pixelPosition, float2 viewportSize) {
    float2 const uv = pixelPosition / max(viewportSize, float2(1.0));
    return float4(fma(uv, 2.0, -1.0), 0.0, 1.0);
}

float2 pointLocal(uint vertexID) {
    uint const local = vertexID & 0x3u;
    return fma(float2(uint2(local & 0x1u, local >> 1)), 2.0, -1.0);
}

PointStage pointVertex(constant PointUniforms &point, constant PointScene &scene, uint vertexID) {
    float2 const viewportSize = max(scene.metrics.yz, float2(1.0));
    float const radius = max(scene.metrics.x, 0.0);
    float2 const local = pointLocal(vertexID);
    float2 const center = point.position.xy * viewportSize;
    
    return {
        .position = pointClipPosition(center + local * radius, viewportSize),
        .local = local
    };
}

uint pointIndex(uint indexID) {
    // Packed 2-bit indices for 0, 1, 2, 1, 3, 2.
    return (0xB64u >> (indexID << 1)) & 0x3u;
}

[[mesh]]
void pointMesh(mesh<PointStage, void, pointVertexCount, pointPrimitiveCount, topology::triangle> out,
               constant PointUniforms *points [[buffer(0)]],
               constant PointScene &scene [[buffer(1)]],
               uint const lid [[thread_position_in_threadgroup]],
               uint3 const groupID [[threadgroup_position_in_grid]],
               uint3 const threadsPerThreadgroup [[threads_per_threadgroup]]) {
    if (groupID.x >= scene.counts.x) {
        if (lid == 0) {
            out.set_primitive_count(0);
        }
        return;
    }

    uint const meshThreadCount = max(threadsPerThreadgroup.x, 1u);
    constant PointUniforms &point = points[groupID.x];
    for (uint vertexID = lid; vertexID < uint(pointVertexCount); vertexID += meshThreadCount) {
        out.set_vertex(vertexID, pointVertex(point, scene, vertexID));
    }
    for (uint indexID = lid; indexID < uint(pointIndexCount); indexID += meshThreadCount) {
        out.set_index(indexID, uchar(pointIndex(indexID)));
    }
    if (lid == 0) {
        out.set_primitive_count(pointPrimitiveCount);
    }
}

[[fragment]]
float4 pointFragment(PointStage in [[stage_in]],
                     constant PointScene &scene [[buffer(1)]]) {
    if (dot(in.local, in.local) > 1.0) {
        discard_fragment();
    }
    return scene.color;
}
