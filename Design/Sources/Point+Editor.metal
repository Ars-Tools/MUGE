//
//  Point+Editor.metal
//  MUGE
//
//  Created by Kota on 5/28/26.
//

#include <metal_stdlib>
using namespace metal;

constant int pointEditorSegmentCount = 32;
constant int pointEditorVertexCount = pointEditorSegmentCount + 1;
constant int pointEditorPrimitiveCount = pointEditorSegmentCount;
constant int pointEditorIndexCount = 3 * pointEditorPrimitiveCount;
constant int pointEditorMeshThreadCount = 64;
constant float pointEditorTau = 6.28318530717958647692;

struct PointEditorPoint {
    float4 position;
    float4 color;
    float4 metrics;
};

struct PointEditorScene {
    float4 metrics;
    uint4 selection;
    uint4 points;
};

struct PointEditorStage {
    float4 position [[position]];
    float4 color;
};

float4 pointEditorClipPosition(float2 pixelPosition, float2 viewportSize) {
    float2 const uv = pixelPosition / max(viewportSize, float2(1.0));
    return float4(fma(float2(2.0), uv, float2(-1.0)), 0.0, 1.0);
}

uint pointEditorIndex(uint indexID) {
    uint const triangleID = indexID / 3;
    uint const lane = indexID % 3;

    switch (lane) {
    case 0:
        return 0;
    case 1:
        return triangleID + 1;
    default:
        return ((triangleID + 1) % uint(pointEditorSegmentCount)) + 1;
    }
}

PointEditorStage pointEditorVertex(constant PointEditorPoint &point, constant PointEditorScene &scene, uint pointID, uint vertexID) {
    float2 const viewportSize = max(scene.metrics.xy, float2(1.0));
    bool const selected = pointID == scene.points.x;
    float const radius = max(point.metrics.x, 0.0) + (selected ? 2.0 : 0.0);
    float2 const center = point.position.xy * viewportSize;
    float2 offset = float2(0.0);

    if (vertexID > 0) {
        float const angle = pointEditorTau * float(vertexID - 1) / float(pointEditorSegmentCount);
        offset = float2(cos(angle), sin(angle)) * radius;
    }

    PointEditorStage out;
    out.position = pointEditorClipPosition(center + offset, viewportSize);
    out.color = selected ? float4(1.0, 1.0, 1.0, 1.0) : point.color;
    return out;
}

[[mesh]]
void pointEditorMesh(mesh<PointEditorStage, void, pointEditorVertexCount, pointEditorPrimitiveCount, topology::triangle> out,
                     constant PointEditorScene &scene [[buffer(1)]],
                     constant PointEditorPoint *points [[buffer(2)]],
                     uint const lid [[thread_position_in_threadgroup]],
                     uint3 const groupID [[threadgroup_position_in_grid]]) {
    uint const pointID = groupID.x;
    if (pointID >= scene.points.y) {
        if (lid == 0) {
            out.set_primitive_count(0);
        }
        return;
    }

    constant PointEditorPoint &point = points[pointID];
    for (uint vertexID = lid; vertexID < uint(pointEditorVertexCount); vertexID += uint(pointEditorMeshThreadCount)) {
        out.set_vertex(vertexID, pointEditorVertex(point, scene, pointID, vertexID));
    }
    for (uint indexID = lid; indexID < uint(pointEditorIndexCount); indexID += uint(pointEditorMeshThreadCount)) {
        out.set_index(indexID, uchar(pointEditorIndex(indexID)));
    }
    if (lid == 0) {
        out.set_primitive_count(pointEditorPrimitiveCount);
    }
}

[[fragment]]
float4 pointEditorFragment(PointEditorStage in [[stage_in]]) {
    return in.color;
}
