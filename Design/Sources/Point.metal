//
//  Point.metal
//  MUGE
//
//  Created by Kota on 5/28/26.
//

#include <metal_stdlib>
using namespace metal;

constant int pointSegmentCount = 32;
constant int pointVertexCount = pointSegmentCount + 1;
constant int pointPrimitiveCount = pointSegmentCount;
constant int pointIndexCount = 3 * pointPrimitiveCount;
constant int pointMeshThreadCount = 64;
constant float pointTau = 6.28318530717958647692;

struct PointUniforms {
    float4 position;
    float4 color;
    float4 metrics;
};

struct PointStage {
    float4 position [[position]];
};

float4 pointClipPosition(float2 pixelPosition, float2 viewportSize) {
    float2 const uv = pixelPosition / max(viewportSize, float2(1.0));
    return float4(fma(float2(2.0), uv, float2(-1.0)), 0.0, 1.0);
}

PointStage pointVertex(constant PointUniforms &uniforms, uint vertexID) {
    float2 const viewportSize = max(uniforms.metrics.yz, float2(1.0));
    float const radius = max(uniforms.metrics.x, 0.0);
    float2 const center = uniforms.position.xy * viewportSize;
    float2 offset = float2(0.0);

    if (vertexID > 0) {
        float const angle = pointTau * float(vertexID - 1) / float(pointSegmentCount);
        offset = float2(cos(angle), sin(angle)) * radius;
    }

    return {
        .position=pointClipPosition(center + offset, viewportSize)
    };
}

uint pointIndex(uint indexID) {
    uint const triangleID = indexID / 3;
    uint const lane = indexID % 3;

    switch (lane) {
    case 0:
        return 0;
    case 1:
        return triangleID + 1;
    default:
        return ((triangleID + 1) % uint(pointSegmentCount)) + 1;
    }
}

[[mesh]]
void pointMesh(mesh<PointStage, void, pointVertexCount, pointPrimitiveCount, topology::triangle> out,
               constant PointUniforms &uniforms [[buffer(0)]],
               uint const lid [[thread_position_in_threadgroup]]) {
    for (uint vertexID = lid; vertexID < uint(pointVertexCount); vertexID += uint(pointMeshThreadCount)) {
        out.set_vertex(vertexID, pointVertex(uniforms, vertexID));
    }
    for (uint indexID = lid; indexID < uint(pointIndexCount); indexID += uint(pointMeshThreadCount)) {
        out.set_index(indexID, uchar(pointIndex(indexID)));
    }
    if (lid == 0) {
        out.set_primitive_count(pointPrimitiveCount);
    }
}

[[fragment]]
float4 pointFragment(PointStage in [[stage_in]],
                     constant PointUniforms &uniforms [[buffer(0)]]) {
    return uniforms.color;
}
