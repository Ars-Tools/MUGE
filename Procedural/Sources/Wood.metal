//
//  Wood.metal
//  MUGE
//
//  Physically motivated 3D procedural wood evaluation, 2D/3D PBR bake kernels,
//  and dual-lobe anisotropic clearcoat preview shader (Metal 4).
//
#include <metal_stdlib>
#include "Noise.metal"
using namespace metal;

// MARK: - Uniforms & Output Sample

struct WoodUniforms {
    float4x4 cutTransform;
    float4x4 cutInverseLinear;
    float4 physicalExtentAndTime; // xyz = physical extent (m), w = preview time (s)
    float4 tilePeriodAndPad;      // xyz = periodic tile period (m, <=0 non-periodic)
    float4 ringParams0;           // x = ringDensity, y = ringWidthVariation, z = latewoodRatio, w = latewoodSharpness
    float4 ringParams1;           // x = ringWobbleAmp, y = ringWobbleFreq, z = pithWanderAmp, w = pithWanderFreq
    float4 poreParams0;           // x = poreDensity, y = poreSize, z = poreDepth, w = poreElongation
    float4 poreRayParams;         // x = ringPorosity, y = rayStrength, z = rayFrequency, w = rayHeight
    float4 figureParams0;         // x = curlAmplitude, y = curlFrequency, z = curlWarp, w = birdseyeStrength
    float4 figureParams1;         // x = birdseyeDensity, y = streakStrength, z = streakFrequency, w = grainRelief
    float4 earlywoodColorRough;   // rgb = earlywoodColor, a = earlywoodRoughness
    float4 latewoodColorRough;    // rgb = latewoodColor, a = latewoodRoughness
    float4 poreColorRough;        // rgb = poreColor, a = poreRoughness
    float4 rayColorAniso;         // rgb = rayColor, a = anisotropy
    float4 streakColorSSS;        // rgb = streakColor, a = subsurfaceWeight
    float4 finishParams0;         // x = clearcoat, y = clearcoatRoughness, z = clearcoatIOR, w = poreFill
    float4 finishTintThick;       // rgb = clearcoatTint, a = clearcoatThickness
    float4 stainColorStrength;    // rgb = stainColor, a = stainStrength
    float4 opticalParams;         // rgb = subsurfaceColor, a = specularIOR
    uint4 flags;                  // x = seed, y = previewChannel, z = 0, w = 0
};

static_assert(sizeof(WoodUniforms) == 416, "WoodUniforms byte size must match Swift layout (416 bytes)");

struct WoodSample {
    float3 albedo;
    float height;
    float3 normalOrGradient; // 2D: tangent-space unit normal; 3D: object-space height gradient ∇h
    float ao;
    float roughness;
    float clearcoat;
    float clearcoatRoughness;
    float anisotropy;
    float3 fiberDirection;   // unit 3D fiber direction (tangent-space in 2D, object-space in 3D)
    float subsurfaceWeight;
};

// MARK: - Internal Wood Point Evaluation

struct WoodPointEval {
    float3 albedo;
    float height;
    float ao;
    float roughness;
    float clearcoat;
    float clearcoatRoughness;
    float anisotropy;
    float3 fiberDirection;
    float subsurfaceWeight;
};

static inline float3 safeNormalize(float3 v, float3 fallback) {
    float lenSq = dot(v, v);
    return lenSq > 1e-12f ? (v * rsqrt(lenSq)) : fallback;
}

static inline float2 pithOffsetXZ(float y, float amp, float freq, uint seed) {
    if (amp <= 1e-6f || freq <= 1e-6f) {
        return float2(0.0f);
    }
    float px = noise::gradient3D(float3(y * freq, 3.17f, 7.91f), seed + 11u);
    float pz = noise::gradient3D(float3(y * freq, 19.43f, 2.53f), seed + 29u);
    return float2(px, pz) * amp;
}

static inline WoodPointEval evaluateWoodPoint(float3 pObj, constant WoodUniforms &u, bool heightOnly) {
    uint seed = u.flags.x;
    float3 tilePeriod = u.tilePeriodAndPad.xyz;
    bool isPeriodic = (tilePeriod.x > 0.0f) || (tilePeriod.y > 0.0f) || (tilePeriod.z > 0.0f);

    float ringDensity = u.ringParams0.x;
    float ringWidthVar = u.ringParams0.y;
    float latewoodRatio = u.ringParams0.z;
    float latewoodSharpness = u.ringParams0.w;

    float wobbleAmp = u.ringParams1.x;
    float wobbleFreq = u.ringParams1.y;
    float pithAmp = u.ringParams1.z;
    float pithFreq = u.ringParams1.w;

    float poreDensity = u.poreParams0.x;
    float poreSize = u.poreParams0.y;
    float poreDepth = u.poreParams0.z;
    float poreElong = u.poreParams0.w;

    float ringPorosity = u.poreRayParams.x;
    float rayStrength = u.poreRayParams.y;
    float rayFreq = u.poreRayParams.z;
    float rayHeight = u.poreRayParams.w;

    float curlAmp = u.figureParams0.x;
    float curlFreq = u.figureParams0.y;
    float curlWarp = u.figureParams0.z;
    float birdseyeStrength = u.figureParams0.w;

    float birdseyeDensity = u.figureParams1.x;
    float streakStrength = u.figureParams1.y;
    float streakFreq = u.figureParams1.z;

    float poreFill = u.finishParams0.w;

    // Transform to log space (grain along +Y, radial cross-section in XZ)
    float3 q = (u.cutTransform * float4(pObj, 1.0f)).xyz;

    // Per-axis alignment with log grain (+Y) vs radial/tangential (XZ) for periodic anisotropic scaling
    float3 grainAlign = float3(
        abs(u.cutTransform[0].y),
        abs(u.cutTransform[1].y),
        abs(u.cutTransform[2].y)
    );
    float3 crossAlign = float3(
        length(u.cutTransform[0].xz),
        length(u.cutTransform[1].xz),
        length(u.cutTransform[2].xz)
    );

    // Secondary growth deviations are shared by rings, vessels and fiber
    // bundles. Sample around the wandering pith, not a fixed lattice plane.
    float3 tissue = q;
    float ringPhase = 0.0f;
    float ringIndexMod = 0.0f;
    float3 localRadialLog = float3(1.0f, 0.0f, 0.0f);
    float3 localTangLog = float3(0.0f, 0.0f, 1.0f);
    float3 localGrainLog = float3(0.0f, 1.0f, 0.0f);
    float theta = 0.0f;
    float radialDist = 0.1f;

    if (!isPeriodic) {
        // Non-periodic solid 3D cylindrical log evaluation
        float2 pith = pithOffsetXZ(q.y, pithAmp, pithFreq, seed);
        float2 pithNext = pithOffsetXZ(q.y + 0.02f, pithAmp, pithFreq, seed);
        float2 dpithDy = (pithNext - pith) / 0.02f;
        localGrainLog = safeNormalize(float3(dpithDy.x, 1.0f, dpithDy.y), float3(0.0f, 1.0f, 0.0f));

        float2 radXZ = q.xz - pith;
        radialDist = length(radXZ);
        float2 radDir2 = radialDist > 1e-5f ? (radXZ / radialDist) : float2(1.0f, 0.0f);
        localRadialLog = float3(radDir2.x, 0.0f, radDir2.y);
        localTangLog = float3(-radDir2.y, 0.0f, radDir2.x);
        theta = atan2(radDir2.y, radDir2.x);

        // Low-frequency 3D domain warp for organic growth ring wobble
        float3 warpSample = float3(q.x * wobbleFreq, q.y * wobbleFreq * 0.25f, q.z * wobbleFreq);
        float wobble = noise::fbm3D(warpSample, float3(0.0f), 3, 2.05f, 0.5f, seed + 101u);
        float rWarped = max(0.0f, radialDist + wobble * wobbleAmp);

        float3 driftPos = (q + float3(0.037f, 0.0f, 0.071f)) * float3(36, 8, 36);
        float drift = noise::fbm3D(driftPos, float3(0), 3, 2.03f, 0.43f, seed + 127u);
        float shift = drift * min(0.003f, wobbleAmp * 0.55f);
        tissue.xz = radXZ + float2(shift, 0.63f * shift);
        float basePhase = (rWarped + shift) * ringDensity;
        // Organic per-ring width variation
        float widthMod = noise::fbm3D(float3(basePhase * 0.22f, q.y * 0.6f, theta * 0.5f), float3(0.0f), 2, 2.0f, 0.5f, seed + 193u);
        // Interpolate displaced annual boundaries monotonically so very
        // narrow rings can sit next to wide ones without crossing.
        int year = int(floor(basePhase));
        float a = noise::hash31(int3(year, 0, 0), seed + 221u);
        float b = noise::hash31(int3(year+1, 0, 0), seed + 221u);
        float jitter = mix(a, b, fract(basePhase)) - 0.5f;
        ringPhase = basePhase + ringWidthVar * (widthMod * 1.8f + jitter * 0.85f);
        ringIndexMod = noise::hash31(int3(int(floor(ringPhase)), 0, 0), seed + 241u);
    } else {
        // Seamless periodic evaluation in object space with snapped integer ring counts
        float3 pCenter = float3(
            tilePeriod.x > 0.0f ? 0.5f * tilePeriod.x : 0.0f,
            tilePeriod.y > 0.0f ? 0.5f * tilePeriod.y : 0.0f,
            tilePeriod.z > 0.0f ? 0.5f * tilePeriod.z : 0.0f
        );
        float3 qCenter = (u.cutTransform * float4(pCenter, 1.0f)).xyz;
        float rCenter = length(qCenter.xz);
        float2 radDir2 = rCenter > 1e-4f ? (qCenter.xz / rCenter) : float2(1.0f, 0.0f);
        float2 tangDir2 = float2(-radDir2.y, radDir2.x);
        localRadialLog = float3(radDir2.x, 0.0f, radDir2.y);
        localTangLog = float3(tangDir2.x, 0.0f, tangDir2.y);

        float phaseAccum = 0.0f;
        if (rCenter < 0.02f && tilePeriod.x > 0.0f && tilePeriod.y > 0.0f) {
            // End-grain periodic concentric rings
            float2 d = sin(M_PI_F * (pObj.xy / tilePeriod.xy)) * (tilePeriod.xy / M_PI_F);
            radialDist = length(d);
            theta = atan2(d.y, d.x);
            phaseAccum = radialDist * ringDensity;
        } else {
            for (int i = 0; i < 3; ++i) {
                float2 colXZ = u.cutTransform[i].xz;
                if (tilePeriod[i] > 0.0f) {
                    float2 v = colXZ * tilePeriod[i];
                    float dr = dot(v, radDir2);
                    float dt = dot(v, tangDir2);
                    float nRings = round(dr * ringDensity);
                    float uCoord = pObj[i] / tilePeriod[i];
                    phaseAccum += uCoord * nRings;
                    // Smooth periodic tangential cathedral arch when cut is tangential
                    float archAmp = (0.5f * dt * dt / max(0.08f, 4.0f * max(rCenter, 0.05f))) * ringDensity;
                    phaseAccum += archAmp * (0.5f - 0.5f * cos(2.0f * M_PI_F * uCoord));
                } else {
                    phaseAccum += dot(colXZ, radDir2) * pObj[i] * ringDensity;
                }
            }
            radialDist = max(0.05f, rCenter);
            theta = atan2(radDir2.y, radDir2.x);
        }

        float3 wobbleFreqVec = wobbleFreq * (crossAlign + 0.25f * grainAlign);
        float wobble = noise::fbm3D(pObj * wobbleFreqVec, tilePeriod * wobbleFreqVec, 3, 2.05f, 0.5f, seed + 101u);
        float3 widthFreqVec = max(float3(1.0f), ringDensity * 0.08f * crossAlign + 0.6f * grainAlign);
        float widthMod = noise::fbm3D(pObj * widthFreqVec, tilePeriod * widthFreqVec, 2, 2.0f, 0.5f, seed + 193u);
        ringPhase = phaseAccum + wobble * wobbleAmp * ringDensity + widthMod * ringWidthVar * 0.85f;
        ringIndexMod = 0.5f + 0.5f * widthMod;
    }

    // Birdseye conical ring dimples
    float birdseyeFactor = 0.0f;
    if (birdseyeStrength > 1e-4f && birdseyeDensity > 1e-4f) {
        float3 eyePos;
        float3 eyePer;
        if (!isPeriodic) {
            eyePos = float3(q.x * birdseyeDensity, q.y * birdseyeDensity * 0.65f, q.z * birdseyeDensity);
            eyePer = float3(0.0f);
        } else {
            float3 eyeFreq = birdseyeDensity * (crossAlign + 0.65f * grainAlign);
            eyePos = pObj * eyeFreq;
            eyePer = tilePeriod * eyeFreq;
        }
        float3 eyeCell = noise::worley3D(eyePos, eyePer, seed + 701u);
        float occupancy = smoothstep(0.38f, 0.55f, eyeCell.z);
        float dimple = (1.0f - smoothstep(0.0f, 0.42f, eyeCell.x)) * occupancy;
        birdseyeFactor = dimple * birdseyeStrength;
        ringPhase += birdseyeFactor * 2.4f;
    }

    // Asymmetric botanical earlywood -> latewood growth ring profile
    float t = fract(ringPhase);
    float split = clamp(1.0f - latewoodRatio, 0.08f, 0.94f);
    float sharpNorm = clamp((latewoodSharpness - 0.5f) / 14.0f, 0.0f, 1.0f);
    split = clamp(split + (ringIndexMod - 0.5f) * ringWidthVar * 0.42f, 0.06f, 0.94f);
    float ramp = mix(0.32f, 0.025f, sharpNorm);
    float riseEdge0 = max(0.0f, split - ramp);
    float riseEdge1 = max(riseEdge0 + 0.01f, min(0.955f, split + 0.025f));
    float rise = smoothstep(riseEdge0, riseEdge1, t);
    float dormancyFall = 1.0f - smoothstep(0.955f, 1.0f, t);
    float latewood = clamp(rise * dormancyFall, 0.0f, 1.0f);

    // Vessels / Pores (elongated 3D Worley cells along grain +Y)
    float pore = 0.0f;
    if (poreDensity > 1e-3f && poreSize > 1e-4f && poreDepth > 1e-4f) {
        float3 porePos;
        float3 porePer;
        if (!isPeriodic) {
            porePos = tissue * float3(poreDensity, poreDensity / poreElong, poreDensity) + 0.37f;
            porePer = float3(0.0f);
        } else {
            float3 poreFreq = poreDensity * (crossAlign + grainAlign / poreElong);
            porePos = pObj * poreFreq;
            porePer = tilePeriod * poreFreq;
        }
        float3 wPore = noise::worley3D(porePos, porePer, seed + 307u);
        float cellOpen = smoothstep(0.22f, 0.78f, wPore.z);
        float radius = mix(0.10f, 0.42f, poreSize) * mix(0.65f, 1.15f, cellOpen);
        float rawPore = 1.0f - smoothstep(radius * 0.40f, radius, wPore.x);

        // Ring-porous species (Oak) concentrate large vessels in the earlywood band
        float earlyBand = (1.0f - latewood) * smoothstep(0.01f, 0.09f, t) * (1.0f - smoothstep(0.24f, 0.56f, t));
        float smallLate = 0.16f * (1.0f - smoothstep(radius * 0.20f, radius * 0.52f, wPore.x));
        float bandWeight = mix(1.0f, earlyBand, ringPorosity);
        pore = clamp(max(rawPore * bandWeight, smallLate * ringPorosity) * cellOpen, 0.0f, 1.0f);
    }

    // Medullary rays (thin radial ribbons elongated along r & subtly along y)
    float ray = 0.0f;
    if (rayStrength > 1e-4f && rayFreq > 1e-3f) {
        float3 rayPos;
        float3 rayPer;
        if (!isPeriodic) {
            // Cylindrical coordinates naturally stretch rays radially and compress them tangentially
            float rScale = max(0.08f, radialDist);
            float tangCoord = theta * rScale * rayFreq;
            float radCoord = radialDist * (rayFreq * 0.08f);
            float yCoord = q.y * rayHeight;
            rayPos = float3(radCoord, yCoord, tangCoord);
            rayPer = float3(0.0f);
        } else {
            float3 rayFreqVec = float3(
                rayFreq * 0.12f * abs(dot(u.cutTransform[0].xz, localRadialLog.xz))
                    + rayFreq * abs(dot(u.cutTransform[0].xz, localTangLog.xz))
                    + rayHeight * grainAlign.x,
                rayFreq * 0.12f * abs(dot(u.cutTransform[1].xz, localRadialLog.xz))
                    + rayFreq * abs(dot(u.cutTransform[1].xz, localTangLog.xz))
                    + rayHeight * grainAlign.y,
                rayFreq * 0.12f * abs(dot(u.cutTransform[2].xz, localRadialLog.xz))
                    + rayFreq * abs(dot(u.cutTransform[2].xz, localTangLog.xz))
                    + rayHeight * grainAlign.z
            );
            rayPos = pObj * rayFreqVec;
            rayPer = tilePeriod * rayFreqVec;
        }
        float rNoise = 0.5f + 0.5f * noise::fbm3D(rayPos, rayPer, 2, 2.1f, 0.5f, seed + 419u);
        ray = smoothstep(0.62f, 0.88f, rNoise) * rayStrength;
    }

    // Fine longitudinal fiber micro-grain height
    float microFiber = 0.0f;
    float striation = 0.0f;
    {
        float fDensity = clamp(ringDensity * 2.7f, 410.0f, 720.0f);
        float3 fPos;
        float3 fPer;
        if (!isPeriodic) {
            fPos = tissue * float3(fDensity, fDensity * 0.04f, fDensity) + 0.39f;
            fPer = float3(0.0f);
        } else {
            float3 fFreq = fDensity * (crossAlign + 0.04f * grainAlign);
            fPos = pObj * fFreq;
            fPer = tilePeriod * fFreq;
        }
        // Fine longitudinal bundles are much narrower than an annual ring.
        // Bend the finer strands with the larger ones in the same log space.
        float bundle = noise::periodicGradient3D(fPos, fPer, seed + 521u);
        float fineScale = clamp(1550.0f / fDensity, 1.0f, 10.0f);
        float strand = noise::periodicGradient3D(fPos * fineScale + bundle,
                                                  fPer * fineScale, seed + 523u);
        microFiber = bundle + 0.89f * strand;
        if (!heightOnly) {
            // Finer differences in absorption survive sanding. Keep them
            // out of the height derivatives to avoid sparkling highlights.
            float scale = 2370.0f / fDensity;
            striation = noise::periodicGradient3D(fPos * scale + 0.44f * strand,
                                                   fPer * scale, seed + 541u);
        }
    }

    // Raw substrate micro-height in roughly [-1, 1]
    float rawHeight = 0.28f * latewood + 0.10f * microFiber + 0.08f * ray - pore * poreDepth * 0.95f;
    // Grain filler levels physical relief while leaving underlying color/fibers visible
    float effectiveHeight = mix(rawHeight, rawHeight * 0.06f, poreFill);

    WoodPointEval out;
    out.height = effectiveHeight;

    if (heightOnly) {
        out.albedo = float3(0.0f);
        out.ao = 1.0f;
        out.roughness = 0.5f;
        out.clearcoat = 0.0f;
        out.clearcoatRoughness = 0.5f;
        out.anisotropy = 0.0f;
        out.fiberDirection = float3(0.0f, 1.0f, 0.0f);
        out.subsurfaceWeight = 0.0f;
        return out;
    }

    // Curl / Flame figure & 3D Fiber Direction (Chatoyancy)
    float diveAngle = 0.0f;
    if (curlAmp > 1e-5f && curlFreq > 1e-3f) {
        float warpNoise = 0.0f;
        float curlPhase = 0.0f;
        if (!isPeriodic) {
            float3 cwPos = tissue * float3(24.0f, 12.0f, 24.0f);
            warpNoise = noise::fbm3D(cwPos, float3(0.0f), 4, 2.03f, 0.55f, seed + 613u);
            curlPhase = q.y * curlFreq * (2.0f * M_PI_F) + curlWarp * 9.0f * warpNoise;
        } else {
            float3 cwFreq = float3(8.0f) * crossAlign + float3(4.5f) * grainAlign;
            warpNoise = noise::fbm3D(pObj * cwFreq, tilePeriod * cwFreq, 2, 2.0f, 0.5f, seed + 613u);
            for (int i = 0; i < 3; ++i) {
                float gy = u.cutTransform[i].y;
                if (tilePeriod[i] > 0.0f) {
                    float cycles = round(gy * tilePeriod[i] * curlFreq);
                    curlPhase += (pObj[i] / tilePeriod[i]) * cycles * (2.0f * M_PI_F);
                } else {
                    curlPhase += gy * pObj[i] * curlFreq * (2.0f * M_PI_F);
                }
            }
            curlPhase += curlWarp * 3.2f * warpNoise;
        }
        diveAngle = curlAmp * sin(curlPhase) * clamp(0.86f + 0.75f * warpNoise, 0.18f, 1.0f);
    }

    // In real fiddleback/curly wood, fibers undulate predominantly tangentially with a secondary radial component,
    // so both quarter-sawn (radial face) and flat-sawn (tangential face) cuts exhibit rich out-of-plane fiber dive!
    float3 curlAxisLog = safeNormalize(0.85f * localTangLog + 0.52f * localRadialLog, localTangLog);
    float3 fiberLog = safeNormalize(
        localGrainLog * cos(diveAngle) + curlAxisLog * sin(diveAngle) + localRadialLog * (birdseyeFactor * 0.35f),
        localGrainLog
    );

    // Transform log-space fiber tangent back to object space
    float3x3 invLin = float3x3(
        u.cutInverseLinear[0].xyz,
        u.cutInverseLinear[1].xyz,
        u.cutInverseLinear[2].xyz
    );
    float3 fiberObj = safeNormalize(invLin * fiberLog, float3(0.0f, 1.0f, 0.0f));

    // Mineral / Ink streaks
    float streak = 0.0f;
    if (streakStrength > 1e-4f && streakFreq > 1e-3f) {
        float3 sPos;
        float3 sPer;
        if (!isPeriodic) {
            sPos = tissue * float3(streakFreq, streakFreq * 0.13f, streakFreq) + 0.47f;
            sPer = float3(0.0f);
        } else {
            float3 sFreq = streakFreq * (crossAlign + 0.08f * grainAlign);
            sPos = pObj * sFreq;
            sPer = tilePeriod * sFreq;
        }
        float sNoise = 0.5f + 0.5f * noise::fbm3D(sPos, sPer, 3, 2.0f, 0.52f, seed + 823u);
        streak = smoothstep(0.50f, 0.84f, sNoise) * streakStrength;
    }

    // Linear RGB Albedo composition
    float ringTone = mix(0.93f, 1.05f, ringIndexMod);
    float3 baseWood = mix(u.earlywoodColorRough.rgb, u.latewoodColorRough.rgb, latewood) * ringTone;
    float fiberTone = 0.33f * microFiber + 0.36f * striation;
    baseWood *= clamp(1.0f + fiberTone, 0.35f, 1.6f);
    // Subtle end-fiber absorption where curl dives steeply
    baseWood *= (1.0f - 0.12f * abs(sin(diveAngle)));
    // Birdseye dark pin-core & lighter shimmering rim
    baseWood = mix(baseWood, u.latewoodColorRough.rgb * 0.82f, clamp(birdseyeFactor * 0.55f, 0.0f, 0.65f));
    // Medullary ray luster
    baseWood = mix(baseWood, u.rayColorAniso.rgb, clamp(ray * 0.72f, 0.0f, 0.85f));
    // Mineral streaks
    baseWood = mix(baseWood, u.streakColorSSS.rgb, clamp(streak, 0.0f, 0.90f));
    // Darkened vessel interiors
    baseWood = mix(baseWood, u.poreColorRough.rgb, clamp(pore * poreDepth * 0.90f, 0.0f, 0.92f));

    // Stain / Opaque lacquer tinting
    float stainStrength = u.stainColorStrength.w;
    float3 stainColor = u.stainColorStrength.rgb;
    float3 stained = mix(baseWood * stainColor, stainColor, stainStrength * stainStrength);
    float3 finalAlbedo = clamp(mix(baseWood, stained, stainStrength), float3(0.0f), float3(1.0f));

    // Roughness, AO, Clearcoat, Anisotropy, SSS
    float woodRough = mix(u.earlywoodColorRough.w, u.latewoodColorRough.w, latewood);
    woodRough = mix(woodRough, u.poreColorRough.w, pore * (1.0f - 0.70f * poreFill));
    woodRough = mix(woodRough, max(0.08f, woodRough * 0.80f), poreFill * 0.5f);
    woodRough = clamp(woodRough - 0.12f * fiberTone * (1.0f - poreFill), 0.04f, 1.0f);

    float openPore = pore * (1.0f - 0.65f * poreFill);
    float ao = clamp(1.0f - 0.48f * openPore * poreDepth - 0.07f * latewood, 0.15f, 1.0f);

    float clearcoat = clamp(u.finishParams0.x * (1.0f - 0.30f * pore * (1.0f - poreFill)), 0.0f, 1.0f);
    float clearcoatRough = clamp(u.finishParams0.y, 0.01f, 1.0f);

    float aniso = clamp(u.rayColorAniso.w * (1.0f - 0.45f * openPore) * (1.0f - 0.85f * stainStrength * stainStrength), 0.0f, 1.0f);
    float sss = clamp(u.streakColorSSS.w * (1.0f - 0.42f * latewood) * (1.0f - stainStrength * stainStrength), 0.0f, 1.0f);

    out.albedo = finalAlbedo;
    out.ao = ao;
    out.roughness = woodRough;
    out.clearcoat = clearcoat;
    out.clearcoatRoughness = clearcoatRough;
    out.anisotropy = aniso;
    out.fiberDirection = fiberObj;
    out.subsurfaceWeight = sss;
    return out;
}

// MARK: - Internal 2D & 3D Surface Evaluation

static inline WoodSample evaluateWood2DImpl(float2 pObjXY, float2 epsXY, constant WoodUniforms &u) {
    float3 p = float3(pObjXY, 0.0f);
    WoodPointEval center = evaluateWoodPoint(p, u, false);

    float relief = u.figureParams1.w;
    float ex = max(1e-5f, epsXY.x);
    float ey = max(1e-5f, epsXY.y);

    float hXp = evaluateWoodPoint(p + float3(ex, 0.0f, 0.0f), u, true).height;
    float hXm = evaluateWoodPoint(p - float3(ex, 0.0f, 0.0f), u, true).height;
    float hYp = evaluateWoodPoint(p + float3(0.0f, ey, 0.0f), u, true).height;
    float hYm = evaluateWoodPoint(p - float3(0.0f, ey, 0.0f), u, true).height;

    float dhdx = ((hXp - hXm) / (2.0f * ex)) * relief;
    float dhdy = ((hYp - hYm) / (2.0f * ey)) * relief;
    // Clamp extreme micro-slopes to preserve smooth grazing reflections
    dhdx = clamp(dhdx, -4.0f, 4.0f);
    dhdy = clamp(dhdy, -4.0f, 4.0f);
    float3 normal = safeNormalize(float3(-dhdx, -dhdy, 1.0f), float3(0.0f, 0.0f, 1.0f));

    WoodSample s;
    s.albedo = center.albedo;
    s.height = center.height;
    s.normalOrGradient = normal;
    s.ao = center.ao;
    s.roughness = center.roughness;
    s.clearcoat = center.clearcoat;
    s.clearcoatRoughness = center.clearcoatRoughness;
    s.anisotropy = center.anisotropy;
    s.fiberDirection = center.fiberDirection;
    s.subsurfaceWeight = center.subsurfaceWeight;
    return s;
}

static inline WoodSample evaluateWood3DImpl(float3 pObj, float3 epsXYZ, constant WoodUniforms &u) {
    WoodPointEval center = evaluateWoodPoint(pObj, u, false);

    float relief = u.figureParams1.w;
    float ex = max(1e-5f, epsXYZ.x);
    float ey = max(1e-5f, epsXYZ.y);
    float ez = max(1e-5f, epsXYZ.z);

    float hXp = evaluateWoodPoint(pObj + float3(ex, 0.0f, 0.0f), u, true).height;
    float hXm = evaluateWoodPoint(pObj - float3(ex, 0.0f, 0.0f), u, true).height;
    float hYp = evaluateWoodPoint(pObj + float3(0.0f, ey, 0.0f), u, true).height;
    float hYm = evaluateWoodPoint(pObj - float3(0.0f, ey, 0.0f), u, true).height;
    float hZp = evaluateWoodPoint(pObj + float3(0.0f, 0.0f, ez), u, true).height;
    float hZm = evaluateWoodPoint(pObj - float3(0.0f, 0.0f, ez), u, true).height;

    float3 gradH = float3(
        (hXp - hXm) / (2.0f * ex),
        (hYp - hYm) / (2.0f * ey),
        (hZp - hZm) / (2.0f * ez)
    ) * relief;
    gradH = clamp(gradH, float3(-4.0f), float3(4.0f));

    WoodSample s;
    s.albedo = center.albedo;
    s.height = center.height;
    s.normalOrGradient = gradH;
    s.ao = center.ao;
    s.roughness = center.roughness;
    s.clearcoat = center.clearcoat;
    s.clearcoatRoughness = center.clearcoatRoughness;
    s.anisotropy = center.anisotropy;
    s.fiberDirection = center.fiberDirection;
    s.subsurfaceWeight = center.subsurfaceWeight;
    return s;
}

// MARK: - Direct Callable Evaluation Functions (Ray-Tracing Ready)

[[visible]]
WoodSample woodEvaluate2D(float2 pObjXY, float2 epsXY, constant WoodUniforms &u) {
    return evaluateWood2DImpl(pObjXY, epsXY, u);
}

[[visible]]
WoodSample woodEvaluate3D(float3 pObj, float3 epsXYZ, constant WoodUniforms &u) {
    return evaluateWood3DImpl(pObj, epsXYZ, u);
}

// MARK: - Metal 4 Compute Bake Kernels

[[kernel]]
void woodBake2D(
    constant WoodUniforms &u [[buffer(0)]],
    texture2d<half, access::write> albedoHeightTex [[texture(0)]],
    texture2d<half, access::write> normalAOTex [[texture(1)]],
    texture2d<half, access::write> surfaceTex [[texture(2)]],
    texture2d<half, access::write> fiberSSSTex [[texture(3)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint width = albedoHeightTex.get_width();
    uint height = albedoHeightTex.get_height();
    if (gid.x >= width || gid.y >= height) {
        return;
    }

    float2 extent = u.physicalExtentAndTime.xy;
    float2 uv = (float2(gid) + 0.5f) / float2(width, height);
    float2 pObj = uv * extent;
    float2 eps = extent / float2(max(width, 1u), max(height, 1u));

    WoodSample s = evaluateWood2DImpl(pObj, eps, u);

    albedoHeightTex.write(half4(half3(s.albedo), half(s.height)), gid);
    normalAOTex.write(half4(half3(s.normalOrGradient), half(s.ao)), gid);
    surfaceTex.write(half4(half(s.roughness), half(s.clearcoat), half(s.clearcoatRoughness), half(s.anisotropy)), gid);
    fiberSSSTex.write(half4(half3(s.fiberDirection), half(s.subsurfaceWeight)), gid);
}

[[kernel]]
void woodBake3D(
    constant WoodUniforms &u [[buffer(0)]],
    texture3d<half, access::write> albedoHeightTex [[texture(0)]],
    texture3d<half, access::write> normalAOTex [[texture(1)]],
    texture3d<half, access::write> surfaceTex [[texture(2)]],
    texture3d<half, access::write> fiberSSSTex [[texture(3)]],
    uint3 gid [[thread_position_in_grid]]
) {
    uint width = albedoHeightTex.get_width();
    uint height = albedoHeightTex.get_height();
    uint depth = albedoHeightTex.get_depth();
    if (gid.x >= width || gid.y >= height || gid.z >= depth) {
        return;
    }

    float3 extent = u.physicalExtentAndTime.xyz;
    float3 uvw = (float3(gid) + 0.5f) / float3(width, height, depth);
    float3 pObj = uvw * extent;
    float3 eps = extent / float3(max(width, 1u), max(height, 1u), max(depth, 1u));

    WoodSample s = evaluateWood3DImpl(pObj, eps, u);

    albedoHeightTex.write(half4(half3(s.albedo), half(s.height)), gid);
    normalAOTex.write(half4(half3(s.normalOrGradient), half(s.ao)), gid);
    surfaceTex.write(half4(half(s.roughness), half(s.clearcoat), half(s.clearcoatRoughness), half(s.anisotropy)), gid);
    fiberSSSTex.write(half4(half3(s.fiberDirection), half(s.subsurfaceWeight)), gid);
}

// MARK: - Live Preview Shading Helpers

static inline float fresnelSchlick(float cosTheta, float f0) {
    float m = clamp(1.0f - cosTheta, 0.0f, 1.0f);
    float m2 = m * m;
    return f0 + (1.0f - f0) * (m2 * m2 * m);
}

static inline float ggxIsotropicD(float ndoth, float alpha) {
    float a2 = alpha * alpha;
    float denom = ndoth * ndoth * (a2 - 1.0f) + 1.0f;
    return a2 / max(1e-5f, M_PI_F * denom * denom);
}

static inline float ggxAnisotropicD(float ndoth, float tdoth, float bdoth, float ax, float ay) {
    float tx = tdoth / max(1e-3f, ax);
    float by = bdoth / max(1e-3f, ay);
    float denom = tx * tx + by * by + ndoth * ndoth;
    return 1.0f / max(1e-5f, M_PI_F * ax * ay * denom * denom);
}

static inline float3 linearToSRGB(float3 c) {
    c = clamp(c, float3(0.0f), float3(1.0f));
    float3 lo = c * 12.92f;
    float3 hi = 1.055f * pow(c, float3(1.0f / 2.4f)) - 0.055f;
    return select(hi, lo, c <= float3(0.0031308f));
}

static inline float3 acesFilm(float3 x) {
    float3 a = x * (2.51f * x + 0.03f);
    float3 b = x * (2.43f * x + 0.59f) + 0.14f;
    return clamp(a / max(b, float3(1e-5f)), float3(0.0f), float3(1.0f));
}

static inline float3 shadeWoodPreview(WoodSample s, float2 uv, constant WoodUniforms &u) {
    float time = u.physicalExtentAndTime.w;
    float3 N = s.normalOrGradient;

    // Gentle perspective view direction across the board so clearcoat & chatoyancy respond spatially
    float3 V = safeNormalize(float3((0.5f - uv.x) * 0.35f, (0.5f - uv.y) * 0.35f, 1.0f), float3(0.0f, 0.0f, 1.0f));

    // Orbiting warm studio key light + cool fill light
    float angle = time * 0.65f + 0.55f;
    float3 L = safeNormalize(float3(0.68f * cos(angle), 0.62f * sin(angle), 0.72f), float3(0.4f, 0.4f, 0.8f));
    float3 H = safeNormalize(L + V, N);

    float ndotl = max(0.0f, dot(N, L));
    float ndotv = max(1e-4f, dot(N, V));
    float vdoth = max(0.0f, dot(V, H));

    // Build orthonormal fiber frame including out-of-plane curl dive angle (chatoyancy!)
    float3 Fdir = s.fiberDirection;
    // Project half-vector onto fiber direction: highlights peak sharply where H is perpendicular to the tilted fiber
    float fDotH = dot(Fdir, H);
    float3 fiberNormal = safeNormalize(N - 0.55f * Fdir * dot(N, Fdir) + 0.45f * float3(0.0f, 0.0f, 1.0f), N);
    float3 T = safeNormalize(Fdir - dot(Fdir, fiberNormal) * fiberNormal, float3(0.0f, 1.0f, 0.0f));
    float3 B = safeNormalize(cross(fiberNormal, T), float3(1.0f, 0.0f, 0.0f));

    // Dielectric F0 from species specularIOR & finish clearcoatIOR
    float iorBase = u.opticalParams.w;
    float f0Base = ((iorBase - 1.0f) / (iorBase + 1.0f));
    f0Base *= f0Base;

    float iorCoat = u.finishParams0.z;
    float f0Coat = ((iorCoat - 1.0f) / (iorCoat + 1.0f));
    f0Coat *= f0Coat;

    // Clearcoat lobe (isotropic dielectric over leveled surface)
    float3 coatN = safeNormalize(mix(N, float3(0.0f, 0.0f, 1.0f), u.finishParams0.w * 0.85f), float3(0.0f, 0.0f, 1.0f));
    float coatNdotH = max(0.0f, dot(coatN, H));
    float coatAlpha = max(0.01f, s.clearcoatRoughness * s.clearcoatRoughness);
    float coatF = fresnelSchlick(vdoth, f0Coat) * s.clearcoat;
    float coatD = ggxIsotropicD(coatNdotH, coatAlpha);
    float coatSpec = (coatF * coatD) / max(0.05f, 4.0f * ndotv * max(0.08f, ndotl));

    // Under-coat anisotropic fiber specular (chatoyancy lobe!)
    float baseAlpha = max(0.04f, s.roughness * s.roughness);
    float aspect = sqrt(max(0.08f, 1.0f - 0.88f * s.anisotropy));
    // Broad along fiber axis, tight perpendicular to fiber -> cross-grain shimmer bands
    float ax = max(0.03f, baseAlpha / aspect);
    float ay = max(0.03f, baseAlpha * aspect);
    // Modulate by out-of-plane fiber dive angle (true 3D chatoyancy)
    float fiberBand = exp(-(fDotH * fDotH) / max(0.02f, 2.0f * ay * ay));
    float baseD = ggxAnisotropicD(max(0.0f, dot(fiberNormal, H)), dot(T, H), dot(B, H), ax, ay);
    float baseF = fresnelSchlick(vdoth, f0Base);
    float3 woodSpecTint = mix(float3(1.0f), s.albedo * 1.4f + float3(0.15f), 0.55f);
    float3 baseSpec = woodSpecTint * (baseF * (0.45f * baseD + 0.55f * fiberBand * 1.6f)) / max(0.20f, 4.0f * ndotv);

    // Diffuse + soft subsurface wrap
    float3 sssTint = u.opticalParams.rgb;
    float wrapDiffuse = clamp((dot(N, L) + 0.35f) / 1.35f, 0.0f, 1.0f);
    float3 diffuse = (s.albedo / M_PI_F) * ndotl + (s.albedo * sssTint) * (s.subsurfaceWeight * 0.22f * wrapDiffuse);

    // Coat transmission tint
    float3 coatTrans = mix(float3(1.0f), u.finishTintThick.rgb, s.clearcoat * 0.55f) * (1.0f - coatF);

    float3 keyRadiance = float3(2.8f, 2.65f, 2.45f);
    float3 ambient = s.albedo * float3(0.16f, 0.17f, 0.19f) * s.ao;
    float3 color = ambient
                 + coatTrans * (diffuse * s.ao + baseSpec * ndotl * s.ao) * keyRadiance
                 + float3(coatSpec) * keyRadiance * max(0.0f, dot(coatN, L));

    return linearToSRGB(acesFilm(color));
}

[[kernel]]
void woodPreview2D(
    constant WoodUniforms &u [[buffer(0)]],
    texture2d<half, access::write> outputTex [[texture(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint width = outputTex.get_width();
    uint height = outputTex.get_height();
    if (gid.x >= width || gid.y >= height) {
        return;
    }

    float2 extent = u.physicalExtentAndTime.xy;
    float2 uv = (float2(gid) + 0.5f) / float2(width, height);
    float2 pObj = uv * extent;
    float2 eps = extent / float2(max(width, 1u), max(height, 1u));

    WoodSample s = evaluateWood2DImpl(pObj, eps, u);
    uint channel = u.flags.y;

    float3 rgb;
    switch (channel) {
        case 0u: // shaded
            rgb = shadeWoodPreview(s, uv, u);
            break;
        case 1u: // albedo (sRGB encoded for display)
            rgb = linearToSRGB(s.albedo);
            break;
        case 2u: // normal
            rgb = s.normalOrGradient * 0.5f + 0.5f;
            break;
        case 3u: // roughness
            rgb = float3(s.roughness);
            break;
        case 4u: // ao
            rgb = float3(s.ao);
            break;
        case 5u: // clearcoat
            rgb = float3(s.clearcoat);
            break;
        case 6u: // fiberDirection
            rgb = s.fiberDirection * 0.5f + 0.5f;
            break;
        case 7u: // height
            rgb = float3(clamp(s.height * 0.5f + 0.5f, 0.0f, 1.0f));
            break;
        default:
            rgb = shadeWoodPreview(s, uv, u);
            break;
    }

    outputTex.write(half4(half3(rgb), half(1.0h)), gid);
}
