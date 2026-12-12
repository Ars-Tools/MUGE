//
//  Bézier.metal
//  MUGE
//
//  Created by Kota on 5/28/26.
//

#include<metal_stdlib>
using namespace metal;
constant uint bezier_interpolate_count = 64;
typedef matrix<float, 4, 2> bezier_t;
typedef struct {
    float4 position [[ position ]];
    half4 color;
} bezier_stage_t;

inline float2 const bezier_position(bezier_t const object, float const t) {
    float const
        s = 1 - t,
        s2 = s * s,
        t2 = t * t;
    return object * float4(s2 * s, 3 * s2 * t, t * t2, 3 * s * t2);
}

inline float2 const bezier_tangent(bezier_t const object, float const t) {
    matrix<float, 3, 2> const delta = matrix<float, 3, 2>(object[1], object[2], object[3]) - matrix<float, 3, 2>(object[0], object[1], object[2]);
    float const s = 1 - t;
    return 3.0 * delta * float3(s * s, t * t, 2 * s * t);
}

[[mesh]]
[[max_total_threads_per_threadgroup(bezier_interpolate_count)]]
void bezier_thin_ms(mesh<bezier_stage_t, void, bezier_interpolate_count + 1, bezier_interpolate_count, topology::line> out,
                    device bezier_t const * const instance [[ buffer(0) ]],
                    device half4 const * const color [[ buffer(1) ]],
                    uint const lid [[ thread_position_in_threadgroup ]],
                    uint const gid [[ threadgroup_position_in_grid ]]) {
    switch ( lid ) {
        case 0:
            out.set_primitive_count(bezier_interpolate_count);
            out.set_vertex(lid + 0, {
                .position = float4(bezier_position(instance[gid], 0), 0, 1),
                .color = color[gid]
            });
        default:
            out.set_vertex(lid + 1, {
                .position = float4(bezier_position(instance[gid], float(lid + 1) / bezier_interpolate_count), 0, 1),
                .color = color[gid]
            });
            out.set_index(2 * lid + 0, lid + 0);
            out.set_index(2 * lid + 1, lid + 1);
            break;
    }
}

[[fragment]]
half4 bezier_thin_fs(bezier_stage_t const in [[ stage_in ]]) {
    return in.color;
}

constant int bezierSegmentCount = 64;
constant int bezierVertexCount = 2 * (bezierSegmentCount + 1);
constant int bezierPrimitiveCount = 2 * bezierSegmentCount;
constant int bezierIndexCount = 3 * bezierPrimitiveCount;
struct BezierUniforms {
    float4 points01;
    float4 points23;
};

struct BezierScene {
    float4 strokeColor;
    float4 metrics;
    uint4 counts;
};

struct BezierStage {
    float4 position [[position]];
};

struct BezierSample {
    float2 point;
    float2 tangent;
};


BezierSample bezierSample(constant BezierUniforms &uniforms, float t) {
    float2 const p0 = uniforms.points01.xy;
    float2 const p1 = uniforms.points01.zw;
    float2 const p2 = uniforms.points23.xy;
    float2 const p3 = uniforms.points23.zw;
    float2 const tt = float2(t);

    float2 const q0 = fma(tt, p1 - p0, p0);
    float2 const q1 = fma(tt, p2 - p1, p1);
    float2 const q2 = fma(tt, p3 - p2, p2);
    float2 const r0 = fma(tt, q1 - q0, q0);
    float2 const r1 = fma(tt, q2 - q1, q1);

    return {
        .point=fma(tt, r1 - r0, r0),
        .tangent=3.0 * (r1 - r0)
    };
}

float4 bezierClipPosition(float2 pixelPosition, float2 viewportSize) {
    float2 const uv = pixelPosition / max(viewportSize, float2(1.0));
    return float4(fma(float2(2.0), uv, float2(-1.0)), 0.0, 1.0);
}

BezierStage bezierVertex(constant BezierUniforms &uniforms, constant BezierScene &scene, uint vertexID) {
    float2 const viewportSize = max(scene.metrics.xy, float2(1.0));
    float const strokeWidth = max(scene.metrics.z, 0.0);
    uint const sampleID = vertexID / 2;
    float const t = float(sampleID) / float(bezierSegmentCount);
    BezierSample const sample = bezierSample(uniforms, t);
    float2 const center = sample.point * viewportSize;
    float2 const tangent = sample.tangent * viewportSize;
    float const tangentLength = length(tangent);
    float2 const normal = tangentLength > 0.0 ? float2(-tangent.y, tangent.x) / tangentLength : float2(0.0, 1.0);
    float const side = (vertexID & 1) == 0 ? -0.5 : 0.5;
    
    return {
        .position=bezierClipPosition(center + normal * strokeWidth * side, viewportSize)
    };
}

uint bezierIndex(uint indexID) {
    uint const triangleID = indexID / 3;
    uint const lane = indexID % 3;
    uint const segmentID = triangleID / 2;
    uint const base = 2 * segmentID;

    if ((triangleID & 1) == 0) {
        switch (lane) {
        case 0:
            return base;
        case 1:
            return base + 1;
        default:
            return base + 2;
        }
    }

    switch (lane) {
    case 0:
        return base + 1;
    case 1:
        return base + 3;
    default:
        return base + 2;
    }
}

[[mesh]]
void bezierCurveMesh(mesh<BezierStage, void, bezierVertexCount, bezierPrimitiveCount, topology::triangle> out,
                     constant BezierUniforms *beziers [[buffer(0)]],
                     constant BezierScene &scene [[buffer(1)]],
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
    constant BezierUniforms &bezier = beziers[groupID.x];
    for (uint vertexID = lid; vertexID < uint(bezierVertexCount); vertexID += meshThreadCount) {
        out.set_vertex(vertexID, bezierVertex(bezier, scene, vertexID));
    }
    for (uint indexID = lid; indexID < uint(bezierIndexCount); indexID += meshThreadCount) {
        out.set_index(indexID, uchar(bezierIndex(indexID)));
    }
    if (lid == 0) {
        out.set_primitive_count(bezierPrimitiveCount);
    }
}

[[fragment]]
float4 bezierCurveFragment(BezierStage in [[stage_in]],
                           constant BezierScene &scene [[buffer(1)]]) {
    return scene.strokeColor;
}
