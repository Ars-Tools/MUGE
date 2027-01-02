//
//  Wood.swift
//  MUGE
//
//  Botanical wood species, log-cut coordinate conventions, surface finishes,
//  optical constants, and byte-exact Metal 4 uniform bridge.
//
import Foundation
import simd

// MARK: - Wood Species

/// Physically motivated botanical & optical parameters describing a wood species.
///
/// All colors are expressed in **linear RGB** (`[0, 1]`), distances in **meters**,
/// and spatial frequencies in **cycles per meter** (unless otherwise noted).
@frozen
public struct WoodSpecies: Sendable, Hashable {
    // Growth rings
    public var ringDensity: Float
    public var ringWidthVariation: Float
    public var latewoodRatio: Float
    public var latewoodSharpness: Float
    public var ringWobbleAmplitude: Float
    public var ringWobbleFrequency: Float
    public var pithWanderAmplitude: Float
    public var pithWanderFrequency: Float

    // Vessels / Pores (導管)
    public var poreDensity: Float
    public var poreSize: Float
    public var poreDepth: Float
    public var poreElongation: Float
    /// `0` = softwood / diffuse-porous, `1` = ring-porous (e.g. Oak).
    public var ringPorosity: Float

    // Medullary rays (放射組織)
    public var rayStrength: Float
    public var rayFrequency: Float
    public var rayHeight: Float

    // Figure / 杢 (Chatoyancy) & Mineral Streaks
    public var curlAmplitude: Float
    public var curlFrequency: Float
    public var curlWarp: Float
    public var birdseyeStrength: Float
    public var birdseyeDensity: Float
    public var streakStrength: Float
    public var streakFrequency: Float

    // Linear RGB Colors
    public var earlywoodColor: SIMD3<Float>
    public var latewoodColor: SIMD3<Float>
    public var poreColor: SIMD3<Float>
    public var rayColor: SIMD3<Float>
    public var streakColor: SIMD3<Float>

    // Micro-surface & optical properties
    public var earlywoodRoughness: Float
    public var latewoodRoughness: Float
    public var poreRoughness: Float
    public var anisotropy: Float
    public var subsurfaceWeight: Float
    public var subsurfaceColor: SIMD3<Float>
    public var subsurfaceRadius: Float
    public var specularIOR: Float
    public var grainRelief: Float

    public init(
        ringDensity: Float = 260,
        ringWidthVariation: Float = 0.25,
        latewoodRatio: Float = 0.28,
        latewoodSharpness: Float = 6.0,
        ringWobbleAmplitude: Float = 0.004,
        ringWobbleFrequency: Float = 6.0,
        pithWanderAmplitude: Float = 0.015,
        pithWanderFrequency: Float = 0.8,
        poreDensity: Float = 180,
        poreSize: Float = 0.25,
        poreDepth: Float = 0.20,
        poreElongation: Float = 14.0,
        ringPorosity: Float = 0.0,
        rayStrength: Float = 0.15,
        rayFrequency: Float = 90.0,
        rayHeight: Float = 35.0,
        curlAmplitude: Float = 0.04,
        curlFrequency: Float = 40.0,
        curlWarp: Float = 0.35,
        birdseyeStrength: Float = 0.0,
        birdseyeDensity: Float = 24.0,
        streakStrength: Float = 0.08,
        streakFrequency: Float = 18.0,
        earlywoodColor: SIMD3<Float> = SIMD3(0.58, 0.42, 0.24),
        latewoodColor: SIMD3<Float> = SIMD3(0.32, 0.19, 0.09),
        poreColor: SIMD3<Float> = SIMD3(0.14, 0.08, 0.04),
        rayColor: SIMD3<Float> = SIMD3(0.68, 0.52, 0.31),
        streakColor: SIMD3<Float> = SIMD3(0.18, 0.10, 0.05),
        earlywoodRoughness: Float = 0.52,
        latewoodRoughness: Float = 0.36,
        poreRoughness: Float = 0.82,
        anisotropy: Float = 0.65,
        subsurfaceWeight: Float = 0.18,
        subsurfaceColor: SIMD3<Float> = SIMD3(0.75, 0.36, 0.14),
        subsurfaceRadius: Float = 0.003,
        specularIOR: Float = 1.52,
        grainRelief: Float = 0.00035
    ) {
        self.ringDensity = ringDensity
        self.ringWidthVariation = ringWidthVariation
        self.latewoodRatio = latewoodRatio
        self.latewoodSharpness = latewoodSharpness
        self.ringWobbleAmplitude = ringWobbleAmplitude
        self.ringWobbleFrequency = ringWobbleFrequency
        self.pithWanderAmplitude = pithWanderAmplitude
        self.pithWanderFrequency = pithWanderFrequency
        self.poreDensity = poreDensity
        self.poreSize = poreSize
        self.poreDepth = poreDepth
        self.poreElongation = poreElongation
        self.ringPorosity = ringPorosity
        self.rayStrength = rayStrength
        self.rayFrequency = rayFrequency
        self.rayHeight = rayHeight
        self.curlAmplitude = curlAmplitude
        self.curlFrequency = curlFrequency
        self.curlWarp = curlWarp
        self.birdseyeStrength = birdseyeStrength
        self.birdseyeDensity = birdseyeDensity
        self.streakStrength = streakStrength
        self.streakFrequency = streakFrequency
        self.earlywoodColor = earlywoodColor
        self.latewoodColor = latewoodColor
        self.poreColor = poreColor
        self.rayColor = rayColor
        self.streakColor = streakColor
        self.earlywoodRoughness = earlywoodRoughness
        self.latewoodRoughness = latewoodRoughness
        self.poreRoughness = poreRoughness
        self.anisotropy = anisotropy
        self.subsurfaceWeight = subsurfaceWeight
        self.subsurfaceColor = subsurfaceColor
        self.subsurfaceRadius = subsurfaceRadius
        self.specularIOR = specularIOR
        self.grainRelief = grainRelief
    }
}

// MARK: - Curated Botanical Presets

extension WoodSpecies {
    /// Sitka / Alpine tonewood spruce: pale cream-gold, crisp straight annual rings, silky cross-grain rays, negligible pores.
    public static let spruce = WoodSpecies(
        ringDensity: 380,
        ringWidthVariation: 0.18,
        latewoodRatio: 0.22,
        latewoodSharpness: 11.0,
        ringWobbleAmplitude: 0.0018,
        ringWobbleFrequency: 4.5,
        pithWanderAmplitude: 0.008,
        pithWanderFrequency: 0.6,
        poreDensity: 120,
        poreSize: 0.08,
        poreDepth: 0.04,
        poreElongation: 24.0,
        ringPorosity: 0.0,
        rayStrength: 0.22,
        rayFrequency: 130.0,
        rayHeight: 55.0,
        curlAmplitude: 0.035,
        curlFrequency: 48.0,
        curlWarp: 0.25,
        birdseyeStrength: 0.0,
        birdseyeDensity: 20.0,
        streakStrength: 0.04,
        streakFrequency: 14.0,
        earlywoodColor: SIMD3(0.76, 0.62, 0.40),
        latewoodColor: SIMD3(0.46, 0.29, 0.13),
        poreColor: SIMD3(0.36, 0.22, 0.10),
        rayColor: SIMD3(0.84, 0.72, 0.50),
        streakColor: SIMD3(0.54, 0.37, 0.19),
        earlywoodRoughness: 0.46,
        latewoodRoughness: 0.34,
        poreRoughness: 0.62,
        anisotropy: 0.72,
        subsurfaceWeight: 0.28,
        subsurfaceColor: SIMD3(0.86, 0.50, 0.20),
        subsurfaceRadius: 0.0045,
        specularIOR: 1.52,
        grainRelief: 0.00022
    )

    /// Western Red Cedar: warm cinnamon-amber tonewood with gentle softwood rings and rich reddish translucency.
    public static let cedar = WoodSpecies(
        ringDensity: 310,
        ringWidthVariation: 0.24,
        latewoodRatio: 0.26,
        latewoodSharpness: 8.5,
        ringWobbleAmplitude: 0.0028,
        ringWobbleFrequency: 5.0,
        pithWanderAmplitude: 0.012,
        pithWanderFrequency: 0.7,
        poreDensity: 110,
        poreSize: 0.09,
        poreDepth: 0.05,
        poreElongation: 22.0,
        ringPorosity: 0.0,
        rayStrength: 0.14,
        rayFrequency: 110.0,
        rayHeight: 45.0,
        curlAmplitude: 0.03,
        curlFrequency: 36.0,
        curlWarp: 0.3,
        birdseyeStrength: 0.0,
        birdseyeDensity: 20.0,
        streakStrength: 0.14,
        streakFrequency: 16.0,
        earlywoodColor: SIMD3(0.46, 0.24, 0.12),
        latewoodColor: SIMD3(0.24, 0.10, 0.045),
        poreColor: SIMD3(0.16, 0.07, 0.03),
        rayColor: SIMD3(0.55, 0.31, 0.16),
        streakColor: SIMD3(0.18, 0.08, 0.035),
        earlywoodRoughness: 0.54,
        latewoodRoughness: 0.40,
        poreRoughness: 0.68,
        anisotropy: 0.66,
        subsurfaceWeight: 0.24,
        subsurfaceColor: SIMD3(0.76, 0.28, 0.10),
        subsurfaceRadius: 0.004,
        specularIOR: 1.52,
        grainRelief: 0.00028
    )

    /// Japanese Hinoki Cypress: luminous pale ivory-gold, ultra-fine tight rings, velvety low-pore surface.
    public static let hinoki = WoodSpecies(
        ringDensity: 440,
        ringWidthVariation: 0.15,
        latewoodRatio: 0.20,
        latewoodSharpness: 9.0,
        ringWobbleAmplitude: 0.0014,
        ringWobbleFrequency: 4.0,
        pithWanderAmplitude: 0.006,
        pithWanderFrequency: 0.5,
        poreDensity: 100,
        poreSize: 0.06,
        poreDepth: 0.03,
        poreElongation: 26.0,
        ringPorosity: 0.0,
        rayStrength: 0.16,
        rayFrequency: 140.0,
        rayHeight: 60.0,
        curlAmplitude: 0.025,
        curlFrequency: 44.0,
        curlWarp: 0.2,
        birdseyeStrength: 0.0,
        birdseyeDensity: 20.0,
        streakStrength: 0.03,
        streakFrequency: 12.0,
        earlywoodColor: SIMD3(0.80, 0.69, 0.47),
        latewoodColor: SIMD3(0.56, 0.41, 0.22),
        poreColor: SIMD3(0.45, 0.32, 0.16),
        rayColor: SIMD3(0.87, 0.78, 0.57),
        streakColor: SIMD3(0.62, 0.47, 0.27),
        earlywoodRoughness: 0.40,
        latewoodRoughness: 0.28,
        poreRoughness: 0.55,
        anisotropy: 0.76,
        subsurfaceWeight: 0.30,
        subsurfaceColor: SIMD3(0.90, 0.60, 0.26),
        subsurfaceRadius: 0.0045,
        specularIOR: 1.52,
        grainRelief: 0.00018
    )

    /// Hard / Rock Maple: creamy blond hardwood, fine diffuse pores, subtle warm latewood lines, smooth luster.
    public static let maple = WoodSpecies(
        ringDensity: 240,
        ringWidthVariation: 0.22,
        latewoodRatio: 0.18,
        latewoodSharpness: 7.0,
        ringWobbleAmplitude: 0.0032,
        ringWobbleFrequency: 5.5,
        pithWanderAmplitude: 0.012,
        pithWanderFrequency: 0.75,
        poreDensity: 260,
        poreSize: 0.16,
        poreDepth: 0.10,
        poreElongation: 18.0,
        ringPorosity: 0.0,
        rayStrength: 0.20,
        rayFrequency: 105.0,
        rayHeight: 40.0,
        curlAmplitude: 0.03,
        curlFrequency: 42.0,
        curlWarp: 0.30,
        birdseyeStrength: 0.0,
        birdseyeDensity: 24.0,
        streakStrength: 0.05,
        streakFrequency: 16.0,
        earlywoodColor: SIMD3(0.73, 0.58, 0.37),
        latewoodColor: SIMD3(0.50, 0.34, 0.17),
        poreColor: SIMD3(0.38, 0.25, 0.12),
        rayColor: SIMD3(0.80, 0.66, 0.44),
        streakColor: SIMD3(0.42, 0.28, 0.14),
        earlywoodRoughness: 0.38,
        latewoodRoughness: 0.28,
        poreRoughness: 0.60,
        anisotropy: 0.78,
        subsurfaceWeight: 0.22,
        subsurfaceColor: SIMD3(0.84, 0.48, 0.20),
        subsurfaceRadius: 0.0035,
        specularIOR: 1.53,
        grainRelief: 0.00020
    )

    /// Flame / Curly Tiger Maple: dramatic sinusoidal fiber dive producing vivid chatoyancy bands.
    public static let flameMaple = WoodSpecies(
        ringDensity: 250,
        ringWidthVariation: 0.22,
        latewoodRatio: 0.20,
        latewoodSharpness: 7.5,
        ringWobbleAmplitude: 0.0035,
        ringWobbleFrequency: 6.0,
        pithWanderAmplitude: 0.014,
        pithWanderFrequency: 0.8,
        poreDensity: 260,
        poreSize: 0.15,
        poreDepth: 0.10,
        poreElongation: 18.0,
        ringPorosity: 0.0,
        rayStrength: 0.24,
        rayFrequency: 110.0,
        rayHeight: 42.0,
        curlAmplitude: 0.52,
        curlFrequency: 58.0,
        curlWarp: 0.42,
        birdseyeStrength: 0.0,
        birdseyeDensity: 24.0,
        streakStrength: 0.06,
        streakFrequency: 18.0,
        earlywoodColor: SIMD3(0.74, 0.56, 0.31),
        latewoodColor: SIMD3(0.46, 0.29, 0.12),
        poreColor: SIMD3(0.34, 0.20, 0.08),
        rayColor: SIMD3(0.84, 0.68, 0.41),
        streakColor: SIMD3(0.40, 0.24, 0.10),
        earlywoodRoughness: 0.34,
        latewoodRoughness: 0.24,
        poreRoughness: 0.56,
        anisotropy: 0.88,
        subsurfaceWeight: 0.24,
        subsurfaceColor: SIMD3(0.88, 0.48, 0.16),
        subsurfaceRadius: 0.0038,
        specularIOR: 1.53,
        grainRelief: 0.00022
    )

    /// Birdseye Maple: honey-blond maple with swirling conical ring dimples and localized luster.
    public static let birdseyeMaple = WoodSpecies(
        ringDensity: 245,
        ringWidthVariation: 0.25,
        latewoodRatio: 0.20,
        latewoodSharpness: 7.5,
        ringWobbleAmplitude: 0.0042,
        ringWobbleFrequency: 6.5,
        pithWanderAmplitude: 0.015,
        pithWanderFrequency: 0.85,
        poreDensity: 250,
        poreSize: 0.15,
        poreDepth: 0.10,
        poreElongation: 18.0,
        ringPorosity: 0.0,
        rayStrength: 0.20,
        rayFrequency: 105.0,
        rayHeight: 40.0,
        curlAmplitude: 0.14,
        curlFrequency: 46.0,
        curlWarp: 0.45,
        birdseyeStrength: 0.88,
        birdseyeDensity: 30.0,
        streakStrength: 0.06,
        streakFrequency: 16.0,
        earlywoodColor: SIMD3(0.72, 0.55, 0.33),
        latewoodColor: SIMD3(0.47, 0.31, 0.14),
        poreColor: SIMD3(0.35, 0.22, 0.10),
        rayColor: SIMD3(0.82, 0.66, 0.42),
        streakColor: SIMD3(0.40, 0.26, 0.12),
        earlywoodRoughness: 0.36,
        latewoodRoughness: 0.26,
        poreRoughness: 0.58,
        anisotropy: 0.82,
        subsurfaceWeight: 0.22,
        subsurfaceColor: SIMD3(0.85, 0.48, 0.18),
        subsurfaceRadius: 0.0036,
        specularIOR: 1.53,
        grainRelief: 0.00024
    )

    /// Honduran Mahogany: rich reddish-brown heartwood, open elongated diffuse pores, interlocked ribbon sheen.
    public static let mahogany = WoodSpecies(
        ringDensity: 175,
        ringWidthVariation: 0.26,
        latewoodRatio: 0.32,
        latewoodSharpness: 4.5,
        ringWobbleAmplitude: 0.0045,
        ringWobbleFrequency: 5.0,
        pithWanderAmplitude: 0.016,
        pithWanderFrequency: 0.7,
        poreDensity: 210,
        poreSize: 0.34,
        poreDepth: 0.55,
        poreElongation: 15.0,
        ringPorosity: 0.05,
        rayStrength: 0.26,
        rayFrequency: 95.0,
        rayHeight: 36.0,
        curlAmplitude: 0.22,
        curlFrequency: 24.0,
        curlWarp: 0.35,
        birdseyeStrength: 0.0,
        birdseyeDensity: 20.0,
        streakStrength: 0.18,
        streakFrequency: 15.0,
        earlywoodColor: SIMD3(0.34, 0.12, 0.055),
        latewoodColor: SIMD3(0.20, 0.062, 0.026),
        poreColor: SIMD3(0.08, 0.024, 0.012),
        rayColor: SIMD3(0.45, 0.17, 0.075),
        streakColor: SIMD3(0.12, 0.036, 0.015),
        earlywoodRoughness: 0.46,
        latewoodRoughness: 0.34,
        poreRoughness: 0.86,
        anisotropy: 0.76,
        subsurfaceWeight: 0.14,
        subsurfaceColor: SIMD3(0.62, 0.16, 0.05),
        subsurfaceRadius: 0.0024,
        specularIOR: 1.53,
        grainRelief: 0.00048
    )

    /// Khaya, a reddish, ribbon-figured mahogany with fine scattered vessels.
    public static let africanMahogany: WoodSpecies = {
        var wood = WoodSpecies.mahogany
        wood.ringDensity = 205
        wood.ringWidthVariation = 0.48
        wood.poreDensity = 1150
        wood.poreSize = 0.47
        wood.poreElongation = 9
        wood.poreDepth = 0.72
        wood.rayFrequency = 380
        wood.rayHeight = 170
        wood.curlAmplitude = 0.13
        wood.streakFrequency = 58
        wood.streakStrength = 0.48
        wood.earlywoodColor = SIMD3(0.295, 0.092, 0.038)
        wood.latewoodColor = SIMD3(0.213, 0.054, 0.022)
        wood.grainRelief = 0.00021
        return wood
    }()

    /// Golden acacia with dark irregular bands and less curl than figured koa.
    public static let acacia: WoodSpecies = {
        var wood = WoodSpecies.koa
        wood.ringDensity = 148
        wood.ringWidthVariation = 0.54
        wood.poreDensity = 1050
        wood.poreSize = 0.44
        wood.poreElongation = 8
        wood.curlAmplitude = 0.12
        wood.curlFrequency = 28
        wood.streakStrength = 0.67
        wood.streakFrequency = 39
        wood.earlywoodColor = SIMD3(0.415, 0.192, 0.060)
        wood.latewoodColor = SIMD3(0.183, 0.066, 0.016)
        wood.grainRelief = 0.00025
        return wood
    }()

    /// Hawaiian Koa: golden-amber to dark espresso mineral streaks with vivid curly chatoyancy.
    public static let koa = WoodSpecies(
        ringDensity: 190,
        ringWidthVariation: 0.32,
        latewoodRatio: 0.35,
        latewoodSharpness: 5.0,
        ringWobbleAmplitude: 0.006,
        ringWobbleFrequency: 6.0,
        pithWanderAmplitude: 0.020,
        pithWanderFrequency: 0.9,
        poreDensity: 195,
        poreSize: 0.30,
        poreDepth: 0.42,
        poreElongation: 14.0,
        ringPorosity: 0.05,
        rayStrength: 0.22,
        rayFrequency: 90.0,
        rayHeight: 34.0,
        curlAmplitude: 0.44,
        curlFrequency: 50.0,
        curlWarp: 0.48,
        birdseyeStrength: 0.0,
        birdseyeDensity: 20.0,
        streakStrength: 0.48,
        streakFrequency: 22.0,
        earlywoodColor: SIMD3(0.44, 0.21, 0.065),
        latewoodColor: SIMD3(0.22, 0.09, 0.028),
        poreColor: SIMD3(0.08, 0.032, 0.012),
        rayColor: SIMD3(0.58, 0.30, 0.10),
        streakColor: SIMD3(0.075, 0.028, 0.010),
        earlywoodRoughness: 0.40,
        latewoodRoughness: 0.28,
        poreRoughness: 0.80,
        anisotropy: 0.86,
        subsurfaceWeight: 0.16,
        subsurfaceColor: SIMD3(0.75, 0.30, 0.07),
        subsurfaceRadius: 0.0026,
        specularIOR: 1.53,
        grainRelief: 0.00040
    )

    /// American Black Walnut: rich chocolate-taupe heartwood, organic wavy grain, semi-ring-porous medium open vessels.
    public static let walnut = WoodSpecies(
        ringDensity: 185,
        ringWidthVariation: 0.34,
        latewoodRatio: 0.36,
        latewoodSharpness: 5.5,
        ringWobbleAmplitude: 0.0065,
        ringWobbleFrequency: 5.5,
        pithWanderAmplitude: 0.022,
        pithWanderFrequency: 0.85,
        poreDensity: 175,
        poreSize: 0.36,
        poreDepth: 0.58,
        poreElongation: 13.0,
        ringPorosity: 0.35,
        rayStrength: 0.16,
        rayFrequency: 85.0,
        rayHeight: 32.0,
        curlAmplitude: 0.10,
        curlFrequency: 32.0,
        curlWarp: 0.40,
        birdseyeStrength: 0.0,
        birdseyeDensity: 20.0,
        streakStrength: 0.36,
        streakFrequency: 18.0,
        earlywoodColor: SIMD3(0.24, 0.145, 0.088),
        latewoodColor: SIMD3(0.115, 0.064, 0.036),
        poreColor: SIMD3(0.048, 0.026, 0.015),
        rayColor: SIMD3(0.30, 0.19, 0.115),
        streakColor: SIMD3(0.065, 0.035, 0.022),
        earlywoodRoughness: 0.48,
        latewoodRoughness: 0.36,
        poreRoughness: 0.86,
        anisotropy: 0.68,
        subsurfaceWeight: 0.10,
        subsurfaceColor: SIMD3(0.42, 0.19, 0.08),
        subsurfaceRadius: 0.0020,
        specularIOR: 1.53,
        grainRelief: 0.00050
    )

    /// Indian / Brazilian Rosewood: deep burgundy-espresso heartwood with bold dark ink streaks and oily sheen.
    public static let rosewood = WoodSpecies(
        ringDensity: 210,
        ringWidthVariation: 0.30,
        latewoodRatio: 0.40,
        latewoodSharpness: 6.5,
        ringWobbleAmplitude: 0.0055,
        ringWobbleFrequency: 6.5,
        pithWanderAmplitude: 0.018,
        pithWanderFrequency: 0.9,
        poreDensity: 200,
        poreSize: 0.28,
        poreDepth: 0.46,
        poreElongation: 15.0,
        ringPorosity: 0.08,
        rayStrength: 0.14,
        rayFrequency: 100.0,
        rayHeight: 38.0,
        curlAmplitude: 0.12,
        curlFrequency: 34.0,
        curlWarp: 0.42,
        birdseyeStrength: 0.0,
        birdseyeDensity: 20.0,
        streakStrength: 0.65,
        streakFrequency: 26.0,
        earlywoodColor: SIMD3(0.20, 0.068, 0.048),
        latewoodColor: SIMD3(0.082, 0.024, 0.020),
        poreColor: SIMD3(0.028, 0.010, 0.010),
        rayColor: SIMD3(0.26, 0.095, 0.065),
        streakColor: SIMD3(0.022, 0.008, 0.010),
        earlywoodRoughness: 0.34,
        latewoodRoughness: 0.24,
        poreRoughness: 0.78,
        anisotropy: 0.72,
        subsurfaceWeight: 0.08,
        subsurfaceColor: SIMD3(0.45, 0.10, 0.06),
        subsurfaceRadius: 0.0016,
        specularIOR: 1.54,
        grainRelief: 0.00038
    )

    /// Gaboon / Macassar Ebony: dense near-black charcoal with whisper-subtle dark brown streaks and satin polish.
    public static let ebony = WoodSpecies(
        ringDensity: 280,
        ringWidthVariation: 0.22,
        latewoodRatio: 0.48,
        latewoodSharpness: 5.0,
        ringWobbleAmplitude: 0.0030,
        ringWobbleFrequency: 5.0,
        pithWanderAmplitude: 0.010,
        pithWanderFrequency: 0.7,
        poreDensity: 300,
        poreSize: 0.14,
        poreDepth: 0.18,
        poreElongation: 20.0,
        ringPorosity: 0.0,
        rayStrength: 0.08,
        rayFrequency: 120.0,
        rayHeight: 45.0,
        curlAmplitude: 0.04,
        curlFrequency: 38.0,
        curlWarp: 0.30,
        birdseyeStrength: 0.0,
        birdseyeDensity: 20.0,
        streakStrength: 0.32,
        streakFrequency: 24.0,
        earlywoodColor: SIMD3(0.028, 0.022, 0.019),
        latewoodColor: SIMD3(0.014, 0.011, 0.010),
        poreColor: SIMD3(0.007, 0.006, 0.006),
        rayColor: SIMD3(0.038, 0.028, 0.022),
        streakColor: SIMD3(0.052, 0.032, 0.020),
        earlywoodRoughness: 0.26,
        latewoodRoughness: 0.19,
        poreRoughness: 0.56,
        anisotropy: 0.62,
        subsurfaceWeight: 0.02,
        subsurfaceColor: SIMD3(0.14, 0.07, 0.04),
        subsurfaceRadius: 0.0008,
        specularIOR: 1.55,
        grainRelief: 0.00018
    )

    /// White / Quartersawn Oak: golden-tan heartwood, pronounced earlywood ring-porosity, bold tiger-ray medullary fleck.
    public static let oak = WoodSpecies(
        ringDensity: 215,
        ringWidthVariation: 0.30,
        latewoodRatio: 0.42,
        latewoodSharpness: 10.0,
        ringWobbleAmplitude: 0.0048,
        ringWobbleFrequency: 5.5,
        pithWanderAmplitude: 0.015,
        pithWanderFrequency: 0.75,
        poreDensity: 155,
        poreSize: 0.44,
        poreDepth: 0.78,
        poreElongation: 11.0,
        ringPorosity: 0.92,
        rayStrength: 0.72,
        rayFrequency: 62.0,
        rayHeight: 22.0,
        curlAmplitude: 0.04,
        curlFrequency: 30.0,
        curlWarp: 0.30,
        birdseyeStrength: 0.0,
        birdseyeDensity: 20.0,
        streakStrength: 0.10,
        streakFrequency: 14.0,
        earlywoodColor: SIMD3(0.50, 0.34, 0.18),
        latewoodColor: SIMD3(0.30, 0.19, 0.092),
        poreColor: SIMD3(0.11, 0.065, 0.032),
        rayColor: SIMD3(0.68, 0.50, 0.28),
        streakColor: SIMD3(0.22, 0.135, 0.065),
        earlywoodRoughness: 0.56,
        latewoodRoughness: 0.42,
        poreRoughness: 0.92,
        anisotropy: 0.62,
        subsurfaceWeight: 0.12,
        subsurfaceColor: SIMD3(0.68, 0.36, 0.14),
        subsurfaceRadius: 0.0022,
        specularIOR: 1.52,
        grainRelief: 0.00062
    )
}

// MARK: - Wood Cut (Object Space -> Log Space)

/// Maps 3D object-space coordinates (in meters) into cylindrical log-space coordinates (in meters).
///
/// **Log coordinate convention**:
/// - The pith / fiber grain runs along **`+Y`**.
/// - The radial cross-section lies in the **`XZ` plane** with the pith centered near `(0, y, 0)`.
/// - For 2D planar bakes (`bake2D`), UV `[0, 1]^2` maps to object-space XY `(u * size.x, v * size.y, 0)` with outward normal `+Z`.
@frozen
public struct WoodCut: Sendable, Hashable {
    public var transform: simd_float4x4
    public var seed: UInt32
    /// Per-axis seamless periodic period in object-space meters.
    /// Components `<= 0` are non-periodic infinite solid wood (default `.zero`).
    public var tilePeriod: SIMD3<Float>

    public init(
        transform: simd_float4x4 = matrix_identity_float4x4,
        seed: UInt32 = 0x574F4F44,
        tilePeriod: SIMD3<Float> = .zero
    ) {
        self.transform = transform
        self.seed = seed
        self.tilePeriod = tilePeriod
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(transform.columns.0)
        hasher.combine(transform.columns.1)
        hasher.combine(transform.columns.2)
        hasher.combine(transform.columns.3)
        hasher.combine(seed)
        hasher.combine(tilePeriod)
    }

    /// Quarter-sawn (radial-longitudinal) cut: straight parallel annual rings running along `+Y` with prominent medullary ray fleck.
    public static func quarterSawn(
        offset: SIMD3<Float> = SIMD3(0.18, 0.0, 0.0),
        scale: Float = 1.0,
        tilt: Float = 0.025,
        seed: UInt32 = 0x574F4F44,
        tilePeriod: SIMD3<Float> = .zero
    ) -> WoodCut {
        let s = max(1e-4, scale)
        let c = cos(tilt)
        let sn = sin(tilt)
        let rotZ = simd_float4x4(
            SIMD4<Float>(c * s, sn * s, 0, 0),
            SIMD4<Float>(-sn * s, c * s, 0, 0),
            SIMD4<Float>(0, 0, s, 0),
            SIMD4<Float>(offset.x, offset.y, offset.z, 1)
        )
        return WoodCut(transform: rotZ, seed: seed, tilePeriod: tilePeriod)
    }

    /// Flat-sawn (tangential / cathedral) cut: board face tangent to growth rings with gentle `tilt` creating parabolic cathedral arches.
    public static func flatSawn(
        offset: SIMD3<Float> = SIMD3(-0.20, 0.0, 0.12),
        scale: Float = 1.0,
        tilt: Float = 0.08,
        seed: UInt32 = 0x574F4F44,
        tilePeriod: SIMD3<Float> = .zero
    ) -> WoodCut {
        let s = max(1e-4, scale)
        let c = cos(tilt)
        let sn = sin(tilt)
        let rotX = simd_float4x4(
            SIMD4<Float>(s, 0, 0, 0),
            SIMD4<Float>(0, c * s, sn * s, 0),
            SIMD4<Float>(0, -sn * s, c * s, 0),
            SIMD4<Float>(offset.x, offset.y, offset.z, 1)
        )
        return WoodCut(transform: rotX, seed: seed, tilePeriod: tilePeriod)
    }

    /// End-grain (transverse cross-section) cut: concentric annual rings and star-like radial medullary rays centered near the pith.
    public static func endGrain(
        offset: SIMD3<Float> = SIMD3(-0.20, 0.0, -0.20),
        scale: Float = 1.0,
        tilt: Float = 0.0,
        seed: UInt32 = 0x574F4F44,
        tilePeriod: SIMD3<Float> = .zero
    ) -> WoodCut {
        let s = max(1e-4, scale)
        let angle = Float.pi * 0.5 + tilt
        let c = cos(angle)
        let sn = sin(angle)
        let rotX = simd_float4x4(
            SIMD4<Float>(s, 0, 0, 0),
            SIMD4<Float>(0, c * s, sn * s, 0),
            SIMD4<Float>(0, -sn * s, c * s, 0),
            SIMD4<Float>(offset.x, offset.y, offset.z, 1)
        )
        return WoodCut(transform: rotX, seed: seed, tilePeriod: tilePeriod)
    }

    /// Arbitrary object-space to log-space transform.
    public static func custom(
        transform: simd_float4x4,
        seed: UInt32 = 0x574F4F44,
        tilePeriod: SIMD3<Float> = .zero
    ) -> WoodCut {
        WoodCut(transform: transform, seed: seed, tilePeriod: tilePeriod)
    }
}

// MARK: - Wood Finish

/// Surface coating, pore filler, and wood stain layered over the raw wood substrate.
@frozen
public struct WoodFinish: Sendable, Hashable {
    public var clearcoat: Float
    public var clearcoatRoughness: Float
    public var clearcoatIOR: Float
    public var clearcoatTint: SIMD3<Float>
    public var clearcoatThickness: Float
    /// `0` = open-pore raw relief, `1` = grain-filled mirror smooth surface.
    public var poreFill: Float
    public var stainColor: SIMD3<Float>
    public var stainStrength: Float

    public init(
        clearcoat: Float = 0.0,
        clearcoatRoughness: Float = 0.5,
        clearcoatIOR: Float = 1.52,
        clearcoatTint: SIMD3<Float> = .one,
        clearcoatThickness: Float = 0.0,
        poreFill: Float = 0.0,
        stainColor: SIMD3<Float> = .one,
        stainStrength: Float = 0.0
    ) {
        self.clearcoat = clearcoat
        self.clearcoatRoughness = clearcoatRoughness
        self.clearcoatIOR = clearcoatIOR
        self.clearcoatTint = clearcoatTint
        self.clearcoatThickness = clearcoatThickness
        self.poreFill = poreFill
        self.stainColor = stainColor
        self.stainStrength = stainStrength
    }

    /// Unfinished raw sanded wood.
    public static let raw = WoodFinish(
        clearcoat: 0.0,
        clearcoatRoughness: 0.60,
        clearcoatIOR: 1.50,
        clearcoatTint: .one,
        clearcoatThickness: 0.0,
        poreFill: 0.0,
        stainColor: .one,
        stainStrength: 0.0
    )

    /// Hand-rubbed penetrating oil / wax with gentle warm amber sheen and open pores.
    public static let satinOil = WoodFinish(
        clearcoat: 0.28,
        clearcoatRoughness: 0.28,
        clearcoatIOR: 1.48,
        clearcoatTint: SIMD3(1.0, 0.96, 0.88),
        clearcoatThickness: 0.00004,
        poreFill: 0.35,
        stainColor: SIMD3(0.92, 0.82, 0.68),
        stainStrength: 0.14
    )

    /// Traditional shellac French polish: warm amber gloss with depth and subtle open-grain character.
    public static let frenchPolish = WoodFinish(
        clearcoat: 0.86,
        clearcoatRoughness: 0.08,
        clearcoatIOR: 1.52,
        clearcoatTint: SIMD3(1.0, 0.92, 0.78),
        clearcoatThickness: 0.00018,
        poreFill: 0.80,
        stainColor: SIMD3(0.96, 0.86, 0.68),
        stainStrength: 0.10
    )

    /// High-build clear gloss polyester / nitrocellulose lacquer.
    public static let glossLacquer = WoodFinish(
        clearcoat: 1.0,
        clearcoatRoughness: 0.03,
        clearcoatIOR: 1.54,
        clearcoatTint: SIMD3(1.0, 0.98, 0.95),
        clearcoatThickness: 0.00040,
        poreFill: 0.96,
        stainColor: .one,
        stainStrength: 0.0
    )

    /// Mirror-polished grand-piano ebony lacquer (deep jet pigment under thick clearcoat).
    public static let pianoBlack = WoodFinish(
        clearcoat: 1.0,
        clearcoatRoughness: 0.015,
        clearcoatIOR: 1.55,
        clearcoatTint: SIMD3(0.98, 0.98, 1.0),
        clearcoatThickness: 0.00060,
        poreFill: 1.0,
        stainColor: SIMD3(0.007, 0.007, 0.008),
        stainStrength: 0.96
    )
}

// MARK: - Optical Constants & Combined Parameters

/// Uniform dielectric and volumetric optical constants that remain constant across a baked `WoodTextureSet`.
@frozen
public struct WoodOpticalConstants: Sendable, Hashable {
    public var specularIOR: Float
    public var clearcoatIOR: Float
    public var clearcoatTint: SIMD3<Float>
    public var clearcoatThickness: Float
    public var subsurfaceColor: SIMD3<Float>
    public var subsurfaceRadius: Float
    public var grainRelief: Float

    public init(
        specularIOR: Float,
        clearcoatIOR: Float,
        clearcoatTint: SIMD3<Float>,
        clearcoatThickness: Float,
        subsurfaceColor: SIMD3<Float>,
        subsurfaceRadius: Float,
        grainRelief: Float
    ) {
        self.specularIOR = specularIOR
        self.clearcoatIOR = clearcoatIOR
        self.clearcoatTint = clearcoatTint
        self.clearcoatThickness = clearcoatThickness
        self.subsurfaceColor = subsurfaceColor
        self.subsurfaceRadius = subsurfaceRadius
        self.grainRelief = grainRelief
    }
}

/// Complete specification for procedural wood generation.
@frozen
public struct WoodParameters: Sendable, Hashable {
    public var species: WoodSpecies
    public var cut: WoodCut
    public var finish: WoodFinish

    public init(
        species: WoodSpecies = .spruce,
        cut: WoodCut = .quarterSawn(),
        finish: WoodFinish = .raw
    ) {
        self.species = species
        self.cut = cut
        self.finish = finish
    }

    public var opticalConstants: WoodOpticalConstants {
        WoodOpticalConstants(
            specularIOR: species.specularIOR,
            clearcoatIOR: finish.clearcoatIOR,
            clearcoatTint: finish.clearcoatTint,
            clearcoatThickness: finish.clearcoatThickness,
            subsurfaceColor: species.subsurfaceColor,
            subsurfaceRadius: species.subsurfaceRadius,
            grainRelief: species.grainRelief
        )
    }

    public func uniforms(
        physicalExtent: SIMD3<Float>,
        previewChannel: UInt32 = 0,
        previewTime: Float = 0
    ) -> WoodUniforms {
        WoodUniforms(
            parameters: self,
            physicalExtent: physicalExtent,
            previewChannel: previewChannel,
            previewTime: previewTime
        )
    }
}

// MARK: - Byte-Exact Metal 4 Uniform Layout

/// Byte-exact GPU uniform block matching `struct WoodUniforms` in `Wood.metal`.
///
/// Every field is 16-byte aligned (`simd_float4x4`, `SIMD4<Float>`, `SIMD4<UInt32>`),
/// yielding an exact 416-byte size and stride on both Swift and Metal.
@frozen
public struct WoodUniforms: Sendable {
    public static let expectedByteStride: Int = 416

    public var cutTransform: simd_float4x4
    public var cutInverseLinear: simd_float4x4
    public var physicalExtentAndTime: SIMD4<Float>
    public var tilePeriodAndPad: SIMD4<Float>
    public var ringParams0: SIMD4<Float>
    public var ringParams1: SIMD4<Float>
    public var poreParams0: SIMD4<Float>
    public var poreRayParams: SIMD4<Float>
    public var figureParams0: SIMD4<Float>
    public var figureParams1: SIMD4<Float>
    public var earlywoodColorRough: SIMD4<Float>
    public var latewoodColorRough: SIMD4<Float>
    public var poreColorRough: SIMD4<Float>
    public var rayColorAniso: SIMD4<Float>
    public var streakColorSSS: SIMD4<Float>
    public var finishParams0: SIMD4<Float>
    public var finishTintThick: SIMD4<Float>
    public var stainColorStrength: SIMD4<Float>
    public var opticalParams: SIMD4<Float>
    public var flags: SIMD4<UInt32>

    public init(
        parameters: WoodParameters,
        physicalExtent: SIMD3<Float>,
        previewChannel: UInt32 = 0,
        previewTime: Float = 0
    ) {
        let s = parameters.species
        let c = parameters.cut
        let f = parameters.finish

        let lin = simd_float3x3(
            SIMD3<Float>(c.transform.columns.0.x, c.transform.columns.0.y, c.transform.columns.0.z),
            SIMD3<Float>(c.transform.columns.1.x, c.transform.columns.1.y, c.transform.columns.1.z),
            SIMD3<Float>(c.transform.columns.2.x, c.transform.columns.2.y, c.transform.columns.2.z)
        )
        let invLin: simd_float3x3 = abs(simd_determinant(lin)) > 1e-12 ? lin.inverse : matrix_identity_float3x3
        let invMat = simd_float4x4(
            SIMD4<Float>(invLin.columns.0, 0),
            SIMD4<Float>(invLin.columns.1, 0),
            SIMD4<Float>(invLin.columns.2, 0),
            SIMD4<Float>(0, 0, 0, 1)
        )

        self.cutTransform = c.transform
        self.cutInverseLinear = invMat
        self.physicalExtentAndTime = SIMD4<Float>(
            max(1e-4, physicalExtent.x),
            max(1e-4, physicalExtent.y),
            max(1e-4, physicalExtent.z),
            previewTime
        )
        self.tilePeriodAndPad = SIMD4<Float>(
            max(0, c.tilePeriod.x),
            max(0, c.tilePeriod.y),
            max(0, c.tilePeriod.z),
            0
        )
        self.ringParams0 = SIMD4<Float>(
            max(1e-2, s.ringDensity),
            min(max(s.ringWidthVariation, 0), 1),
            min(max(s.latewoodRatio, 0.02), 0.95),
            max(0.5, s.latewoodSharpness)
        )
        self.ringParams1 = SIMD4<Float>(
            max(0, s.ringWobbleAmplitude),
            max(0, s.ringWobbleFrequency),
            max(0, s.pithWanderAmplitude),
            max(0, s.pithWanderFrequency)
        )
        self.poreParams0 = SIMD4<Float>(
            max(0, s.poreDensity),
            min(max(s.poreSize, 0), 1),
            min(max(s.poreDepth, 0), 1),
            max(1.0, s.poreElongation)
        )
        self.poreRayParams = SIMD4<Float>(
            min(max(s.ringPorosity, 0), 1),
            min(max(s.rayStrength, 0), 1),
            max(0, s.rayFrequency),
            max(0, s.rayHeight)
        )
        self.figureParams0 = SIMD4<Float>(
            min(max(s.curlAmplitude, 0), 1.35),
            max(0, s.curlFrequency),
            min(max(s.curlWarp, 0), 2),
            min(max(s.birdseyeStrength, 0), 1)
        )
        self.figureParams1 = SIMD4<Float>(
            max(0, s.birdseyeDensity),
            min(max(s.streakStrength, 0), 1),
            max(0, s.streakFrequency),
            max(0, s.grainRelief)
        )
        self.earlywoodColorRough = SIMD4<Float>(s.earlywoodColor, min(max(s.earlywoodRoughness, 0.04), 1))
        self.latewoodColorRough = SIMD4<Float>(s.latewoodColor, min(max(s.latewoodRoughness, 0.04), 1))
        self.poreColorRough = SIMD4<Float>(s.poreColor, min(max(s.poreRoughness, 0.04), 1))
        self.rayColorAniso = SIMD4<Float>(s.rayColor, min(max(s.anisotropy, 0), 1))
        self.streakColorSSS = SIMD4<Float>(s.streakColor, min(max(s.subsurfaceWeight, 0), 1))
        self.finishParams0 = SIMD4<Float>(
            min(max(f.clearcoat, 0), 1),
            min(max(f.clearcoatRoughness, 0.01), 1),
            max(1.0, f.clearcoatIOR),
            min(max(f.poreFill, 0), 1)
        )
        self.finishTintThick = SIMD4<Float>(f.clearcoatTint, max(0, f.clearcoatThickness))
        self.stainColorStrength = SIMD4<Float>(f.stainColor, min(max(f.stainStrength, 0), 1))
        self.opticalParams = SIMD4<Float>(s.subsurfaceColor, max(1.0, s.specularIOR))
        self.flags = SIMD4<UInt32>(c.seed, previewChannel, 0, 0)
    }
}
