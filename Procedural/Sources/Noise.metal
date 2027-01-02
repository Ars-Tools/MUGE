//
//  Noise.metal
//  MUGE
//
//  Reusable deterministic 3D GPU procedural noise library.
//
#ifndef MUGE_PROCEDURAL_NOISE_METAL
#define MUGE_PROCEDURAL_NOISE_METAL

#include <metal_stdlib>
using namespace metal;

namespace noise {

// MARK: - Deterministic Integer Hashes (PCG3D)

inline uint3 pcg3d(uint3 v) {
    v = v * 1664525u + 1013904223u;
    v.x += v.y * v.z;
    v.y += v.z * v.x;
    v.z += v.x * v.y;
    v ^= v >> 16u;
    v.x += v.y * v.z;
    v.y += v.z * v.x;
    v.z += v.x * v.y;
    return v;
}

inline uint hash11(uint x, uint seed) {
    uint h = x * 747796405u + (seed * 2891336453u + 2891336453u);
    uint word = ((h >> ((h >> 28u) + 4u)) ^ h) * 277803737u;
    return (word >> 22u) ^ word;
}

inline float hash31(int3 p, uint seed) {
    uint3 q = as_type<uint3>(p) ^ uint3(seed, seed * 1664525u + 1013904223u, seed * 2246822519u + 3266489917u);
    uint3 h = pcg3d(q);
    return float(h.x >> 8u) * (1.0f / 16777216.0f);
}

inline float3 hash33(int3 p, uint seed) {
    uint3 q = as_type<uint3>(p) ^ uint3(seed, seed * 1664525u + 1013904223u, seed * 2246822519u + 3266489917u);
    uint3 h = pcg3d(q);
    return float3(h >> 8u) * (1.0f / 16777216.0f);
}

// MARK: - Internal Helpers

inline int wrapAxis(int c, int period) {
    // Keep the divisor valid even on lanes disabled by a runtime mask.
    int span = max(1, period);
    int r = c % span;
    return period > 0 ? (r < 0 ? r + span : r) : c;
}

inline int3 wrapCell(int3 c, int3 period) {
    return int3(
        wrapAxis(c.x, period.x),
        wrapAxis(c.y, period.y),
        wrapAxis(c.z, period.z)
    );
}

/// Maps a lattice cell + seed to a unit-length 3D gradient direction using an unbiased 12-edge cube table
/// blended with PCG jitter, avoiding zero-vector singularities.
inline float3 latticeGradient(int3 cell, uint seed) {
    uint3 q = as_type<uint3>(cell) ^ uint3(seed * 2654435761u, seed * 2246822519u + 1u, seed * 3266489917u + 3u);
    uint3 h = pcg3d(q);
    // Uniform point on unit sphere via cylindrical equal-area projection
    float z = (float(h.x >> 8u) * (1.0f / 16777216.0f)) * 2.0f - 1.0f;
    float phi = (float(h.y >> 8u) * (1.0f / 16777216.0f)) * (2.0f * M_PI_F);
    float r = sqrt(max(0.0f, 1.0f - z * z));
    return float3(r * cos(phi), r * sin(phi), z);
}

inline float3 quinticFade(float3 t) {
    return t * t * t * (t * (t * 6.0f - 15.0f) + 10.0f);
}

inline float3 quinticFadeDeriv(float3 t) {
    return 30.0f * t * t * (t * (t - 2.0f) + 1.0f);
}

inline float4 gradient3DCore(float3 p, int3 intPeriod, uint seed) {
    float3 fl = floor(p);
    int3 i0 = int3(fl);
    float3 f = p - fl;

    float3 u = quinticFade(f);
    float3 du = quinticFadeDeriv(f);

    float3 g000 = latticeGradient(wrapCell(i0 + int3(0, 0, 0), intPeriod), seed);
    float3 g100 = latticeGradient(wrapCell(i0 + int3(1, 0, 0), intPeriod), seed);
    float3 g010 = latticeGradient(wrapCell(i0 + int3(0, 1, 0), intPeriod), seed);
    float3 g110 = latticeGradient(wrapCell(i0 + int3(1, 1, 0), intPeriod), seed);
    float3 g001 = latticeGradient(wrapCell(i0 + int3(0, 0, 1), intPeriod), seed);
    float3 g101 = latticeGradient(wrapCell(i0 + int3(1, 0, 1), intPeriod), seed);
    float3 g011 = latticeGradient(wrapCell(i0 + int3(0, 1, 1), intPeriod), seed);
    float3 g111 = latticeGradient(wrapCell(i0 + int3(1, 1, 1), intPeriod), seed);

    float n000 = dot(g000, f - float3(0.0f, 0.0f, 0.0f));
    float n100 = dot(g100, f - float3(1.0f, 0.0f, 0.0f));
    float n010 = dot(g010, f - float3(0.0f, 1.0f, 0.0f));
    float n110 = dot(g110, f - float3(1.0f, 1.0f, 0.0f));
    float n001 = dot(g001, f - float3(0.0f, 0.0f, 1.0f));
    float n101 = dot(g101, f - float3(1.0f, 0.0f, 1.0f));
    float n011 = dot(g011, f - float3(0.0f, 1.0f, 1.0f));
    float n111 = dot(g111, f - float3(1.0f, 1.0f, 1.0f));

    // Trilinear polynomial form for exact analytical derivatives
    float k0 = n000;
    float k1 = n100 - n000;
    float k2 = n010 - n000;
    float k3 = n001 - n000;
    float k4 = n000 - n100 - n010 + n110;
    float k5 = n000 - n010 - n001 + n011;
    float k6 = n000 - n100 - n001 + n101;
    float k7 = -n000 + n100 + n010 - n110 + n001 - n101 - n011 + n111;

    float val = k0 + k1 * u.x + k2 * u.y + k3 * u.z
              + k4 * u.x * u.y + k5 * u.y * u.z + k6 * u.z * u.x
              + k7 * u.x * u.y * u.z;

    float3 g = g000
             + (g100 - g000) * u.x
             + (g010 - g000) * u.y
             + (g001 - g000) * u.z
             + (g000 - g100 - g010 + g110) * (u.x * u.y)
             + (g000 - g010 - g001 + g011) * (u.y * u.z)
             + (g000 - g100 - g001 + g101) * (u.z * u.x)
             + (-g000 + g100 + g010 - g110 + g001 - g101 - g011 + g111) * (u.x * u.y * u.z);

    float3 dval = g + du * float3(
        k1 + k4 * u.y + k6 * u.z + k7 * u.y * u.z,
        k2 + k5 * u.z + k4 * u.x + k7 * u.z * u.x,
        k3 + k6 * u.x + k5 * u.y + k7 * u.x * u.y
    );

    // Scale to approximately [-1, 1] (3D unit-sphere gradient noise peaks near ~0.75)
    constexpr float scale = 1.35f;
    return float4(val * scale, dval * scale);
}

inline void snapPeriodicSpace(float3 p, float3 period, thread float3 &pOut, thread int3 &intPeriodOut, thread float3 &scaleOut) {
    // A zero period leaves the axis unwrapped. Avoid speculative division
    // by zero under fast math when the period comes from a uniform buffer.
    bool3 tiled = period > 0.0f;
    float3 safePeriod = select(float3(1.0f), period, tiled);
    int3 count = max(int3(1), int3(round(safePeriod)));
    scaleOut = float3(count) / safePeriod;
    intPeriodOut = select(int3(0), count, tiled);
    pOut = p * scaleOut;
}

// MARK: - 3D Gradient Noise

inline float gradient3D(float3 p, uint seed) {
    return gradient3DCore(p, int3(0), seed).x;
}

inline float4 gradient3DWithDeriv(float3 p, uint seed) {
    return gradient3DCore(p, int3(0), seed);
}

inline float periodicGradient3D(float3 p, float3 period, uint seed) {
    float3 ps;
    int3 ip;
    float3 sc;
    snapPeriodicSpace(p, period, ps, ip, sc);
    return gradient3DCore(ps, ip, seed).x;
}

inline float4 periodicGradient3DWithDeriv(float3 p, float3 period, uint seed) {
    float3 ps;
    int3 ip;
    float3 sc;
    snapPeriodicSpace(p, period, ps, ip, sc);
    float4 r = gradient3DCore(ps, ip, seed);
    return float4(r.x, r.yzw * sc);
}

// MARK: - 3D fBM & Domain Warping

inline float fbm3D(float3 p, float3 period, int octaves, float lacunarity, float gain, uint seed) {
    int count = clamp(octaves, 1, 8);
    float sum = 0.0f;
    float norm = 0.0f;
    float amp = 1.0f;
    float freq = 1.0f;
    for (int i = 0; i < count; ++i) {
        float3 per = period * freq;
        sum += amp * periodicGradient3D(p * freq, per, seed + uint(i) * 1013u);
        norm += amp;
        amp *= gain;
        freq *= lacunarity;
    }
    return norm > 0.0f ? (sum / norm) : 0.0f;
}

inline float3 warp3D(float3 p, float3 period, float amplitude, int octaves, uint seed) {
    float wx = fbm3D(p + float3(13.7f, 29.3f, 7.1f), period, octaves, 2.0f, 0.5f, seed + 17u);
    float wy = fbm3D(p + float3(41.2f, 5.9f, 19.8f), period, octaves, 2.0f, 0.5f, seed + 53u);
    float wz = fbm3D(p + float3(3.4f, 47.6f, 31.5f), period, octaves, 2.0f, 0.5f, seed + 97u);
    return float3(wx, wy, wz) * amplitude;
}

// MARK: - 3D Worley / Cellular Noise

/// Returns `float3(F1, F2, cellHash)` where `F1` is nearest feature distance,
/// `F2` is second-nearest feature distance, and `cellHash` is a deterministic `[0, 1)` ID of the nearest cell.
inline float3 worley3D(float3 p, float3 period, uint seed) {
    float3 ps;
    int3 ip;
    float3 sc;
    snapPeriodicSpace(p, period, ps, ip, sc);

    float3 fl = floor(ps);
    int3 baseCell = int3(fl);
    float3 frac = ps - fl;

    float d1 = 1e9f;
    float d2 = 1e9f;
    float bestHash = 0.0f;

    for (int dz = -1; dz <= 1; ++dz) {
        for (int dy = -1; dy <= 1; ++dy) {
            for (int dx = -1; dx <= 1; ++dx) {
                int3 offset = int3(dx, dy, dz);
                int3 cell = wrapCell(baseCell + offset, ip);
                float3 rnd = hash33(cell, seed);
                // Keep feature points slightly inset from cell boundaries for well-formed vessels/eyes
                float3 feature = float3(offset) + (0.1f + 0.8f * rnd) - frac;
                float d2Sq = dot(feature, feature);
                if (d2Sq < d1) {
                    d2 = d1;
                    d1 = d2Sq;
                    bestHash = hash31(cell, seed ^ 0x9E3779B9u);
                } else if (d2Sq < d2) {
                    d2 = d2Sq;
                }
            }
        }
    }

    return float3(sqrt(d1), sqrt(d2), bestHash);
}

} // namespace noise

#endif // MUGE_PROCEDURAL_NOISE_METAL
