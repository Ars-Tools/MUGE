//
//  Bézier.metal
//  MUGE
//
//  Created by Kota on 5/28/26.
//

#include <metal_stdlib>
using namespace metal;

constant int bezierSegmentCount = 64;
constant int bezierVertexCount = 2 * (bezierSegmentCount + 1);
constant int bezierPrimitiveCount = 2 * bezierSegmentCount;
constant int bezierIndexCount = 3 * bezierPrimitiveCount;
constant int bezierMeshThreadCount = 64;

struct BezierUniforms {
    float4 points01;
    float4 points23;
    float4 strokeColor;
    float4 metrics;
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

BezierStage bezierVertex(constant BezierUniforms &uniforms, uint vertexID) {
    float2 const viewportSize = max(uniforms.metrics.xy, float2(1.0));
    float const strokeWidth = max(uniforms.metrics.z, 0.0);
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
                     constant BezierUniforms &uniforms [[buffer(0)]],
                     uint const lid [[thread_position_in_threadgroup]]) {
    for (uint vertexID = lid; vertexID < uint(bezierVertexCount); vertexID += uint(bezierMeshThreadCount)) {
        out.set_vertex(vertexID, bezierVertex(uniforms, vertexID));
    }
    for (uint indexID = lid; indexID < uint(bezierIndexCount); indexID += uint(bezierMeshThreadCount)) {
        out.set_index(indexID, uchar(bezierIndex(indexID)));
    }
    if (lid == 0) {
        out.set_primitive_count(bezierPrimitiveCount);
    }
}

[[fragment]]
float4 bezierCurveFragment(BezierStage in [[stage_in]],
                           constant BezierUniforms &uniforms [[buffer(0)]]) {
    return uniforms.strokeColor;
}
