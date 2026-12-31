//
//  Bezier+Editor.metal
//  MUGE
//
//  Created by Kota on 5/28/26.
//

#include <metal_stdlib>
using namespace metal;

constant int bezierEditorSegmentCount = 64;
constant int bezierEditorCurveVertexCount = 2 * (bezierEditorSegmentCount + 1);
constant int bezierEditorCurvePrimitiveCount = 2 * bezierEditorSegmentCount;
constant int bezierEditorCurveIndexCount = 3 * bezierEditorCurvePrimitiveCount;
constant int bezierEditorControlVertexCount = 4;
constant int bezierEditorControlPrimitiveCount = 2;
constant int bezierEditorHandleVertexCount = 16;
constant int bezierEditorHandlePrimitiveCount = 8;
constant int bezierEditorHandleIndexCount = 24;
constant int bezierEditorMeshThreadCount = 64;

struct BezierEditorCurve {
    float4 points01;
    float4 points23;
    float4 strokeColor;
    float4 metrics;
};

struct BezierEditorScene {
    float4 metrics;
    uint4 selection;
    uint4 points;
};

struct BezierEditorStage {
    float4 position [[position]];
    float4 color;
};

struct BezierEditorSample {
    float2 point;
    float2 tangent;
};

BezierEditorSample bezierEditorSample(constant BezierEditorCurve &curve, float t) {
    float2 const p0 = curve.points01.xy;
    float2 const p1 = curve.points01.zw;
    float2 const p2 = curve.points23.xy;
    float2 const p3 = curve.points23.zw;
    float2 const tt = float2(t);

    float2 const q0 = fma(tt, p1 - p0, p0);
    float2 const q1 = fma(tt, p2 - p1, p1);
    float2 const q2 = fma(tt, p3 - p2, p2);
    float2 const r0 = fma(tt, q1 - q0, q0);
    float2 const r1 = fma(tt, q2 - q1, q1);

    BezierEditorSample out;
    out.point = fma(tt, r1 - r0, r0);
    out.tangent = 3.0f * (r1 - r0);
    return out;
}

float2 bezierEditorHandlePoint(constant BezierEditorCurve &curve, uint handleID) {
    switch (handleID) {
    case 0:
        return curve.points01.xy;
    case 1:
        return curve.points01.zw;
    case 2:
        return curve.points23.xy;
    default:
        return curve.points23.zw;
    }
}

float4 bezierEditorClipPosition(float2 pixelPosition, float2 viewportSize) {
    float2 const uv = pixelPosition / max(viewportSize, float2(1.0f));
    return float4(fma(float2(2.0f), uv, float2(-1.0f)), 0.0f, 1.0f);
}

float4 bezierEditorCurveColor(constant BezierEditorCurve &curve, constant BezierEditorScene &scene, uint curveID) {
    float4 color = curve.strokeColor;
    if (curveID == scene.selection.x) {
        color = mix(color, float4(0.2f, 0.9f, 1.0f, 1.0f), 0.35f);
    }
    return color;
}

BezierEditorStage bezierEditorCurveVertex(constant BezierEditorCurve &curve, constant BezierEditorScene &scene, uint curveID, uint vertexID) {
    float2 const viewportSize = max(scene.metrics.xy, float2(1.0f));
    float const strokeWidth = max(curve.metrics.x, 0.0f);
    uint const sampleID = vertexID / 2;
    float const t = float(sampleID) / float(bezierEditorSegmentCount);
    BezierEditorSample const sample = bezierEditorSample(curve, t);
    float2 const center = sample.point * viewportSize;
    float2 const tangent = sample.tangent * viewportSize;
    float const tangentLength = length(tangent);
    float2 const normal = tangentLength > 0.0f ? float2(-tangent.y, tangent.x) / tangentLength : float2(0.0f, 1.0f);
    float const side = (vertexID & 1) == 0 ? -0.5f : 0.5f;

    BezierEditorStage out;
    out.position = bezierEditorClipPosition(center + normal * strokeWidth * side, viewportSize);
    out.color = bezierEditorCurveColor(curve, scene, curveID);
    return out;
}

uint bezierEditorCurveIndex(uint indexID) {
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
void bezierEditorCurveMesh(mesh<BezierEditorStage, void, bezierEditorCurveVertexCount, bezierEditorCurvePrimitiveCount, topology::triangle> out,
                           constant BezierEditorCurve *curves [[buffer(0)]],
                           constant BezierEditorScene &scene [[buffer(1)]],
                           uint const lid [[thread_position_in_threadgroup]],
                           uint3 const groupID [[threadgroup_position_in_grid]]) {
    uint const curveID = groupID.x;
    if (curveID >= scene.selection.z) {
        if (lid == 0) {
            out.set_primitive_count(0);
        }
        return;
    }

    constant BezierEditorCurve &curve = curves[curveID];
    for (uint vertexID = lid; vertexID < uint(bezierEditorCurveVertexCount); vertexID += uint(bezierEditorMeshThreadCount)) {
        out.set_vertex(vertexID, bezierEditorCurveVertex(curve, scene, curveID, vertexID));
    }
    for (uint indexID = lid; indexID < uint(bezierEditorCurveIndexCount); indexID += uint(bezierEditorMeshThreadCount)) {
        out.set_index(indexID, uchar(bezierEditorCurveIndex(indexID)));
    }
    if (lid == 0) {
        out.set_primitive_count(bezierEditorCurvePrimitiveCount);
    }
}

BezierEditorStage bezierEditorControlVertex(constant BezierEditorCurve &curve, constant BezierEditorScene &scene, uint curveID, uint vertexID) {
    float2 const viewportSize = max(scene.metrics.xy, float2(1.0f));
    uint const handleID = vertexID;

    BezierEditorStage out;
    out.position = bezierEditorClipPosition(bezierEditorHandlePoint(curve, handleID) * viewportSize, viewportSize);
    out.color = curveID == scene.selection.x ? float4(0.2f, 0.75f, 1.0f, 1.0f) : float4(0.36f, 0.38f, 0.44f, 1.0f);
    return out;
}

[[mesh]]
void bezierEditorControlMesh(mesh<BezierEditorStage, void, bezierEditorControlVertexCount, bezierEditorControlPrimitiveCount, topology::line> out,
                             constant BezierEditorCurve *curves [[buffer(0)]],
                             constant BezierEditorScene &scene [[buffer(1)]],
                             uint const lid [[thread_position_in_threadgroup]],
                             uint3 const groupID [[threadgroup_position_in_grid]]) {
    uint const curveID = groupID.x;
    if (curveID >= scene.selection.z) {
        if (lid == 0) {
            out.set_primitive_count(0);
        }
        return;
    }

    constant BezierEditorCurve &curve = curves[curveID];
    for (uint vertexID = lid; vertexID < uint(bezierEditorControlVertexCount); vertexID += uint(bezierEditorMeshThreadCount)) {
        out.set_vertex(vertexID, bezierEditorControlVertex(curve, scene, curveID, vertexID));
        out.set_index(vertexID, uchar(vertexID));
    }
    if (lid == 0) {
        out.set_primitive_count(bezierEditorControlPrimitiveCount);
    }
}

uint bezierEditorHandleIndex(uint indexID) {
    uint const handleID = indexID / 6;
    uint const lane = indexID % 6;
    uint const base = 4 * handleID;

    switch (lane) {
    case 0:
        return base;
    case 1:
        return base + 1;
    case 2:
        return base + 2;
    case 3:
        return base + 1;
    case 4:
        return base + 3;
    default:
        return base + 2;
    }
}

BezierEditorStage bezierEditorHandleVertex(constant BezierEditorCurve &curve, constant BezierEditorScene &scene, uint curveID, uint vertexID) {
    float2 const viewportSize = max(scene.metrics.xy, float2(1.0f));
    uint const handleID = vertexID / 4;
    uint const cornerID = vertexID % 4;
    bool const selected = curveID == scene.selection.x && handleID == scene.selection.y;
    bool const control = handleID == 1 || handleID == 2;
    float const radius = scene.metrics.z + (selected ? 2.0f : 0.0f);
    float2 const corner = float2((cornerID & 1) == 0 ? -1.0f : 1.0f,
                                 (cornerID & 2) == 0 ? -1.0f : 1.0f);
    float2 const center = bezierEditorHandlePoint(curve, handleID) * viewportSize;

    BezierEditorStage out;
    out.position = bezierEditorClipPosition(center + corner * radius, viewportSize);
    out.color = selected ? float4(1.0f, 1.0f, 1.0f, 1.0f) : (control ? float4(1.0f, 0.72f, 0.24f, 1.0f) : float4(0.25f, 0.9f, 1.0f, 1.0f));
    return out;
}

[[mesh]]
void bezierEditorHandleMesh(mesh<BezierEditorStage, void, bezierEditorHandleVertexCount, bezierEditorHandlePrimitiveCount, topology::triangle> out,
                            constant BezierEditorCurve *curves [[buffer(0)]],
                            constant BezierEditorScene &scene [[buffer(1)]],
                            uint const lid [[thread_position_in_threadgroup]],
                            uint3 const groupID [[threadgroup_position_in_grid]]) {
    uint const curveID = groupID.x;
    if (curveID >= scene.selection.z) {
        if (lid == 0) {
            out.set_primitive_count(0);
        }
        return;
    }

    constant BezierEditorCurve &curve = curves[curveID];
    for (uint vertexID = lid; vertexID < uint(bezierEditorHandleVertexCount); vertexID += uint(bezierEditorMeshThreadCount)) {
        out.set_vertex(vertexID, bezierEditorHandleVertex(curve, scene, curveID, vertexID));
    }
    for (uint indexID = lid; indexID < uint(bezierEditorHandleIndexCount); indexID += uint(bezierEditorMeshThreadCount)) {
        out.set_index(indexID, uchar(bezierEditorHandleIndex(indexID)));
    }
    if (lid == 0) {
        out.set_primitive_count(bezierEditorHandlePrimitiveCount);
    }
}

[[fragment]]
float4 bezierEditorFragment(BezierEditorStage in [[stage_in]]) {
    return in.color;
}
