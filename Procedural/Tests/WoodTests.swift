//
//  WoodTests.swift
//  MUGE
//
//  Tests for MUGE.Procedural Metal 4 wood texture & PBR material generation.
//
import Artwork
import Foundation
import Metal
import Signal
import Testing
import Viewport
import simd
@testable import Procedural

// MARK: - Float16 Texture Readback Helpers

private struct Half4 {
    var x: Float
    var y: Float
    var z: Float
    var w: Float
}

private func readTexture2D(_ texture: any MTLTexture) -> [Half4] {
    let w = texture.width
    let h = texture.height
    var raw = [Float16](repeating: 0, count: w * h * 4)
    raw.withUnsafeMutableBytes { ptr in
        texture.getBytes(
            ptr.baseAddress!,
            bytesPerRow: w * 4 * MemoryLayout<Float16>.stride,
            from: MTLRegionMake2D(0, 0, w, h),
            mipmapLevel: 0
        )
    }
    var out: [Half4] = []
    out.reserveCapacity(w * h)
    for i in 0..<(w * h) {
        let base = i * 4
        out.append(Half4(
            x: Float(raw[base]),
            y: Float(raw[base + 1]),
            z: Float(raw[base + 2]),
            w: Float(raw[base + 3])
        ))
    }
    return out
}

private func readTexture3D(_ texture: any MTLTexture) -> [Half4] {
    let w = texture.width
    let h = texture.height
    let d = texture.depth
    var raw = [Float16](repeating: 0, count: w * h * d * 4)
    let bytesPerRow = w * 4 * MemoryLayout<Float16>.stride
    let bytesPerImage = bytesPerRow * h
    raw.withUnsafeMutableBytes { ptr in
        texture.getBytes(
            ptr.baseAddress!,
            bytesPerRow: bytesPerRow,
            bytesPerImage: bytesPerImage,
            from: MTLRegionMake3D(0, 0, 0, w, h, d),
            mipmapLevel: 0,
            slice: 0
        )
    }
    var out: [Half4] = []
    out.reserveCapacity(w * h * d)
    for i in 0..<(w * h * d) {
        let base = i * 4
        out.append(Half4(
            x: Float(raw[base]),
            y: Float(raw[base + 1]),
            z: Float(raw[base + 2]),
            w: Float(raw[base + 3])
        ))
    }
    return out
}

private func luminance(_ c: Half4) -> Float {
    0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
}

private func variance(_ values: [Float]) -> Float {
    guard !values.isEmpty else { return 0 }
    let mean = values.reduce(0, +) / Float(values.count)
    var sumSq: Float = 0
    for v in values {
        let d = v - mean
        sumSq += d * d
    }
    return sumSq / Float(values.count)
}

@Suite
struct WoodTests {
    static let allSpecies: [(String, WoodSpecies)] = [
        ("spruce", .spruce),
        ("cedar", .cedar),
        ("hinoki", .hinoki),
        ("maple", .maple),
        ("flameMaple", .flameMaple),
        ("birdseyeMaple", .birdseyeMaple),
        ("mahogany", .mahogany),
        ("africanMahogany", .africanMahogany),
        ("acacia", .acacia),
        ("koa", .koa),
        ("walnut", .walnut),
        ("rosewood", .rosewood),
        ("ebony", .ebony),
        ("oak", .oak),
    ]

    static let allFinishes: [(String, WoodFinish)] = [
        ("raw", .raw),
        ("satinOil", .satinOil),
        ("frenchPolish", .frenchPolish),
        ("glossLacquer", .glossLacquer),
        ("pianoBlack", .pianoBlack),
    ]

    @Test
    func uniformLayoutAndPresetsSanity() {
        // Verify Swift WoodUniforms byte layout matches Wood.metal static_assert(sizeof == 416)
        #expect(MemoryLayout<WoodUniforms>.size == WoodUniforms.expectedByteStride)
        #expect(MemoryLayout<WoodUniforms>.stride == 416)
        #expect(MemoryLayout<WoodUniforms>.alignment == 16)
        #expect(WoodGenerator.uniformSlotStride == 512)
        #expect(MemoryLayout<WoodUniforms>.offset(of: \.cutTransform) == 0)
        #expect(MemoryLayout<WoodUniforms>.offset(of: \.cutInverseLinear) == 64)
        #expect(MemoryLayout<WoodUniforms>.offset(of: \.physicalExtentAndTime) == 128)
        #expect(MemoryLayout<WoodUniforms>.offset(of: \.flags) == 400)

        // All 12 species presets are distinct and within physical bounds
        let speciesSet = Set(Self.allSpecies.map(\.1))
        #expect(speciesSet.count == Self.allSpecies.count)
        for (_, sp) in Self.allSpecies {
            #expect(sp.ringDensity > 0)
            #expect(sp.specularIOR >= 1.3 && sp.specularIOR <= 1.8)
            #expect(sp.earlywoodRoughness >= 0.04 && sp.earlywoodRoughness <= 1.0)
            #expect(sp.latewoodRoughness >= 0.04 && sp.latewoodRoughness <= 1.0)
            #expect(sp.anisotropy >= 0.0 && sp.anisotropy <= 1.0)
            #expect(sp.subsurfaceWeight >= 0.0 && sp.subsurfaceWeight <= 1.0)
        }

        // All 5 finish presets are distinct and within physical bounds
        let finishSet = Set(Self.allFinishes.map(\.1))
        #expect(finishSet.count == 5)
        for (_, fin) in Self.allFinishes {
            #expect(fin.clearcoat >= 0.0 && fin.clearcoat <= 1.0)
            #expect(fin.clearcoatRoughness >= 0.01 && fin.clearcoatRoughness <= 1.0)
            #expect(fin.poreFill >= 0.0 && fin.poreFill <= 1.0)
            #expect(fin.stainStrength >= 0.0 && fin.stainStrength <= 1.0)
        }

        // Cut factories produce distinct transforms and valid Hashable behavior
        let cuts: [WoodCut] = [
            .quarterSawn(),
            .flatSawn(),
            .endGrain(),
            .custom(transform: matrix_identity_float4x4, seed: 42),
        ]
        #expect(Set(cuts).count == 4)
    }

    @Test
    func untiledPoresDoNotRepeatAtEveryCell() throws {
        guard let context = Metal4Context(slotCount: 1, label: "WoodTests.Pores") else { return }
        let generator = try WoodGenerator(context: context)
        var species = WoodSpecies.africanMahogany
        species.ringWobbleAmplitude = 0
        species.pithWanderAmplitude = 0
        species.poreDensity = 1000
        species.poreSize = 0.72
        species.ringPorosity = 0
        let wood = try generator.bake2D(
            parameters: WoodParameters(species: species, cut: .quarterSawn(tilt: 0), finish: .satinOil),
            width: 256, height: 128, physicalSize: SIMD2(0.064, 0.032), storageMode: .shared)
        // Clearcoat coverage isolates vessel openings from pigment and relief.
        // With a zero period, neighbors one cell (4 texels) apart must differ.
        let coat = readTexture2D(wood.surface).map(\.y)
        let changed = coat.indices.filter { i in
            i % 256 >= 4 && abs(coat[i] - coat[i - 4]) > 0.005
        }
        #expect(changed.count > coat.count / 40)
    }

    @Test
    func longitudinalFibersVaryWithoutAnnualColorBands() throws {
        guard let context = Metal4Context(slotCount: 1, label: "WoodTests.Fibers") else { return }
        let generator = try WoodGenerator(context: context)
        var species = WoodSpecies.africanMahogany
        species.latewoodColor = species.earlywoodColor
        species.rayStrength = 0
        species.poreDensity = 0
        species.curlAmplitude = 0
        species.streakStrength = 0
        let wood = try generator.bake2D(
            parameters: WoodParameters(species: species, cut: .quarterSawn(tilt: 0, seed: 274)),
            width: 256, height: 256, physicalSize: SIMD2(0.064, 0.064), storageMode: .shared)
        let pixels = readTexture2D(wood.albedoHeight).map(\.x)
        let across = (1..<pixels.count).map { abs(pixels[$0]-pixels[$0-1]) }
        let along = (256..<pixels.count).map { abs(pixels[$0]-pixels[$0-256]) }
        let meanAcross = across.reduce(0, +) / Float(across.count)
        let meanAlong = along.reduce(0, +) / Float(along.count)
        #expect(meanAcross > 0.002)
        #expect(meanAlong > 0.0001)
        #expect(meanAcross > 3 * meanAlong)
    }

    @Test
    func planarMipmapsAverageAllMaterialChannels() throws {
        guard let context = Metal4Context(slotCount: 1, label: "WoodTests.Mips") else { return }
        let generator = try WoodGenerator(context: context)
        let wood = try generator.bake2D(
            parameters: WoodParameters(species: .africanMahogany, finish: .satinOil),
            width: 64, height: 64, physicalSize: SIMD2(0.03, 0.03), mipmapped: true, storageMode: .shared)
        for texture in wood.textures {
            try #require(texture.mipmapLevelCount == 7)
            let mean = readTexture2D(texture).reduce(SIMD4<Float>.zero) {
                $0 + SIMD4($1.x, $1.y, $1.z, $1.w)
            } / 4096
            var last = SIMD4<Float16>.zero
            texture.getBytes(&last, bytesPerRow: 8, from: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 6)
            #expect(simd_distance(mean, SIMD4<Float>(last)) < 0.005)
        }
    }

    @Test
    func bake2DProducesValidPBRChannelsAndUnitVectors() throws {
        guard let context = Metal4Context(slotCount: 2, label: "WoodTests.Bake2D") else { return }
        let generator = try WoodGenerator(context: context)

        let params = WoodParameters(
            species: .oak,
            cut: .quarterSawn(seed: 1234),
            finish: .satinOil
        )
        let set = try generator.bake2D(
            parameters: params,
            width: 64,
            height: 64,
            physicalSize: SIMD2(0.30, 0.30),
            storageMode: .shared
        )
        #expect(set.dimension == .planar2D)
        #expect(set.textures.count == 4)
        #expect(set.albedoHeight.pixelFormat == .rgba16Float)

        let albedoHeight = readTexture2D(set.albedoHeight)
        let normalAO = readTexture2D(set.normalAO)
        let surface = readTexture2D(set.surface)
        let fiberSSS = readTexture2D(set.fiberSSS)

        var lumValues: [Float] = []
        var heightValues: [Float] = []
        lumValues.reserveCapacity(albedoHeight.count)
        heightValues.reserveCapacity(albedoHeight.count)

        for i in albedoHeight.indices {
            let ah = albedoHeight[i]
            let na = normalAO[i]
            let sf = surface[i]
            let fs = fiberSSS[i]

            // All values finite
            #expect(ah.x.isFinite && ah.y.isFinite && ah.z.isFinite && ah.w.isFinite)
            #expect(na.x.isFinite && na.y.isFinite && na.z.isFinite && na.w.isFinite)
            #expect(sf.x.isFinite && sf.y.isFinite && sf.z.isFinite && sf.w.isFinite)
            #expect(fs.x.isFinite && fs.y.isFinite && fs.z.isFinite && fs.w.isFinite)

            // Albedo in [0, 1]
            #expect(ah.x >= -1e-3 && ah.x <= 1.001)
            #expect(ah.y >= -1e-3 && ah.y <= 1.001)
            #expect(ah.z >= -1e-3 && ah.z <= 1.001)

            // Tangent-space normal unit length with nz > 0
            let nLen = sqrt(na.x * na.x + na.y * na.y + na.z * na.z)
            #expect(abs(nLen - 1.0) < 1.5e-2)
            #expect(na.z > 0.0)

            // AO, roughness, clearcoat, clearcoatRoughness, anisotropy, SSS in [0, 1]
            #expect(na.w >= 0.0 && na.w <= 1.001)
            #expect(sf.x >= 0.03 && sf.x <= 1.001)
            #expect(sf.y >= 0.0 && sf.y <= 1.001)
            #expect(sf.z >= 0.009 && sf.z <= 1.001)
            #expect(sf.w >= 0.0 && sf.w <= 1.001)
            #expect(fs.w >= 0.0 && fs.w <= 1.001)

            // 3D fiber direction unit length
            let fLen = sqrt(fs.x * fs.x + fs.y * fs.y + fs.z * fs.z)
            #expect(abs(fLen - 1.0) < 1.5e-2)

            lumValues.append(luminance(ah))
            heightValues.append(ah.w)
        }

        // Non-trivial spatial grain variance
        #expect(variance(lumValues) > 1e-4)
        #expect(variance(heightValues) > 1e-4)
    }

    @Test
    func bake3DProducesVolumetricVarianceAcrossAllAxes() throws {
        guard let context = Metal4Context(slotCount: 2, label: "WoodTests.Bake3D") else { return }
        let generator = try WoodGenerator(context: context)

        let params = WoodParameters(
            species: .walnut,
            cut: .flatSawn(seed: 777),
            finish: .frenchPolish
        )
        let w = 32, h = 32, d = 32
        let set = try generator.bake3D(
            parameters: params,
            width: w,
            height: h,
            depth: d,
            physicalSize: SIMD3(0.32, 0.32, 0.32),
            storageMode: .shared
        )
        #expect(set.dimension == .volumetric3D)
        #expect(set.albedoHeight.textureType == .type3D)

        let albedoHeight = readTexture3D(set.albedoHeight)
        let gradAO = readTexture3D(set.normalAO)
        let surface = readTexture3D(set.surface)
        let fiberSSS = readTexture3D(set.fiberSSS)

        var maxGradMag: Float = 0
        for i in albedoHeight.indices {
            let ah = albedoHeight[i]
            let ga = gradAO[i]
            let sf = surface[i]
            let fs = fiberSSS[i]
            #expect(ah.x.isFinite && ah.y.isFinite && ah.z.isFinite && ah.w.isFinite)
            #expect(ga.x.isFinite && ga.y.isFinite && ga.z.isFinite && ga.w.isFinite)
            #expect(sf.x.isFinite && sf.y.isFinite && sf.z.isFinite && sf.w.isFinite)
            #expect(fs.x.isFinite && fs.y.isFinite && fs.z.isFinite && fs.w.isFinite)

            let fLen = sqrt(fs.x * fs.x + fs.y * fs.y + fs.z * fs.z)
            #expect(abs(fLen - 1.0) < 1.5e-2)

            let gMag = sqrt(ga.x * ga.x + ga.y * ga.y + ga.z * ga.z)
            if gMag > maxGradMag { maxGradMag = gMag }
        }
        #expect(maxGradMag > 1e-4)

        // Verify non-trivial variance along X, Y, and Z slices through center
        let mid = 16
        let lineX = (0..<w).map { x in luminance(albedoHeight[mid * w * h + mid * w + x]) }
        let lineY = (0..<h).map { y in luminance(albedoHeight[mid * w * h + y * w + mid]) }
        let lineZ = (0..<d).map { z in luminance(albedoHeight[z * w * h + mid * w + mid]) }

        #expect(variance(lineX) > 1e-5)
        #expect(variance(lineY) > 1e-5)
        #expect(variance(lineZ) > 1e-5)
    }

    @Test
    func determinismAcrossSeeds() throws {
        guard let context = Metal4Context(slotCount: 2, label: "WoodTests.Determinism") else { return }
        let generator = try WoodGenerator(context: context)

        let pA1 = WoodParameters(species: .rosewood, cut: .flatSawn(seed: 9001), finish: .raw)
        let pA2 = WoodParameters(species: .rosewood, cut: .flatSawn(seed: 9001), finish: .raw)
        let pB = WoodParameters(species: .rosewood, cut: .flatSawn(seed: 9002), finish: .raw)

        let sA1 = try generator.bake2D(parameters: pA1, width: 32, height: 32, storageMode: .shared)
        let sA2 = try generator.bake2D(parameters: pA2, width: 32, height: 32, storageMode: .shared)
        let sB = try generator.bake2D(parameters: pB, width: 32, height: 32, storageMode: .shared)

        let pxA1 = readTexture2D(sA1.albedoHeight)
        let pxA2 = readTexture2D(sA2.albedoHeight)
        let pxB = readTexture2D(sB.albedoHeight)

        var maxSameDiff: Float = 0
        var sumOtherDiff: Float = 0
        for i in pxA1.indices {
            maxSameDiff = max(maxSameDiff, abs(pxA1[i].x - pxA2[i].x) + abs(pxA1[i].w - pxA2[i].w))
            sumOtherDiff += abs(pxA1[i].x - pxB[i].x) + abs(pxA1[i].y - pxB[i].y) + abs(pxA1[i].w - pxB[i].w)
        }
        #expect(maxSameDiff == 0.0)
        #expect(sumOtherDiff / Float(pxA1.count) > 0.01)
    }

    @Test
    func physicalDifferentiationAcrossSpeciesAndFinishes() throws {
        guard let context = Metal4Context(slotCount: 2, label: "WoodTests.Differentiation") else { return }
        let generator = try WoodGenerator(context: context)

        // 1. Ebony much darker than Spruce
        let spruceSet = try generator.bake2D(
            parameters: WoodParameters(species: .spruce, cut: .quarterSawn(), finish: .raw),
            width: 48, height: 48, storageMode: .shared
        )
        let ebonySet = try generator.bake2D(
            parameters: WoodParameters(species: .ebony, cut: .quarterSawn(), finish: .raw),
            width: 48, height: 48, storageMode: .shared
        )
        let spruceLum = readTexture2D(spruceSet.albedoHeight).map(luminance).reduce(0, +) / Float(48 * 48)
        let ebonyLum = readTexture2D(ebonySet.albedoHeight).map(luminance).reduce(0, +) / Float(48 * 48)
        #expect(spruceLum > 0.40)
        #expect(ebonyLum < 0.05)
        #expect(spruceLum > ebonyLum * 10.0)

        // 2. Flame Maple has dramatically stronger fiber dive angle |fz| variance than plain Maple
        let plainMaple = try generator.bake2D(
            parameters: WoodParameters(species: .maple, cut: .quarterSawn(tilt: 0), finish: .frenchPolish),
            width: 64, height: 64, storageMode: .shared
        )
        let flameMaple = try generator.bake2D(
            parameters: WoodParameters(species: .flameMaple, cut: .quarterSawn(tilt: 0), finish: .frenchPolish),
            width: 64, height: 64, storageMode: .shared
        )
        let plainFz = readTexture2D(plainMaple.fiberSSS).map(\.z)
        let flameFz = readTexture2D(flameMaple.fiberSSS).map(\.z)
        #expect(variance(flameFz) > variance(plainFz) * 20.0)
        #expect(flameFz.map(abs).max() ?? 0 > 0.25)

        // 3. Gloss Lacquer vs Raw finish clearcoat and pore relief leveling
        let rawOak = try generator.bake2D(
            parameters: WoodParameters(species: .oak, cut: .quarterSawn(), finish: .raw),
            width: 48, height: 48, storageMode: .shared
        )
        let glossOak = try generator.bake2D(
            parameters: WoodParameters(species: .oak, cut: .quarterSawn(), finish: .glossLacquer),
            width: 48, height: 48, storageMode: .shared
        )
        let rawCoat = readTexture2D(rawOak.surface).map(\.y).reduce(0, +) / Float(48 * 48)
        let glossCoat = readTexture2D(glossOak.surface).map(\.y).reduce(0, +) / Float(48 * 48)
        let rawHeightVar = variance(readTexture2D(rawOak.albedoHeight).map(\.w))
        let glossHeightVar = variance(readTexture2D(glossOak.albedoHeight).map(\.w))
        #expect(rawCoat < 0.01)
        #expect(glossCoat > 0.95)
        #expect(glossHeightVar < rawHeightVar * 0.15)

        // 4. Piano Black lacquer produces deep jet albedo + mirror clearcoat
        let pianoSet = try generator.bake2D(
            parameters: WoodParameters(species: .spruce, cut: .quarterSawn(), finish: .pianoBlack),
            width: 32, height: 32, storageMode: .shared
        )
        let pianoLum = readTexture2D(pianoSet.albedoHeight).map(luminance).reduce(0, +) / Float(32 * 32)
        let pianoSurf = readTexture2D(pianoSet.surface)
        let pianoCoat = pianoSurf.map(\.y).reduce(0, +) / Float(32 * 32)
        let pianoCoatRough = pianoSurf.map(\.z).reduce(0, +) / Float(32 * 32)
        #expect(pianoLum < 0.04)
        #expect(pianoCoat > 0.98)
        #expect(pianoCoatRough < 0.03)

        // 5. All 12 presets bake cleanly with finite pixels
        for (_, sp) in Self.allSpecies {
            let s = try generator.bake2D(
                parameters: WoodParameters(species: sp, cut: .flatSawn(), finish: .satinOil),
                width: 24, height: 24, storageMode: .shared
            )
            for px in readTexture2D(s.albedoHeight) {
                #expect(px.x.isFinite && px.y.isFinite && px.z.isFinite && px.w.isFinite)
            }
        }
    }

    @Test
    func periodicSeamlessTiling2DAnd3D() throws {
        guard let context = Metal4Context(slotCount: 2, label: "WoodTests.Periodic") else { return }
        let generator = try WoodGenerator(context: context)

        let extent2D = SIMD2<Float>(0.36, 0.36)
        let period2D = SIMD3<Float>(0.36, 0.36, 0.0)
        let w = 64, h = 64

        for cut in [
            WoodCut.quarterSawn(tilt: 0.0, seed: 55, tilePeriod: period2D),
            WoodCut.flatSawn(tilt: 0.06, seed: 55, tilePeriod: period2D),
        ] {
            let set = try generator.bake2D(
                parameters: WoodParameters(species: .koa, cut: cut, finish: .satinOil),
                width: w, height: h, physicalSize: extent2D, storageMode: .shared
            )
            let pixels = readTexture2D(set.albedoHeight)
            // Must contain genuine non-trivial wood grain, not a constant flat color
            #expect(variance(pixels.map(luminance)) > 1e-4)

            // Compare seam step (x = W-1 -> x = 0) against average interior horizontal step
            var seamDiffX: Float = 0
            var interiorDiffX: Float = 0
            for y in 0..<h {
                let left = pixels[y * w + 0]
                let right = pixels[y * w + (w - 1)]
                seamDiffX += abs(left.x - right.x) + abs(left.y - right.y) + abs(left.z - right.z)

                let midL = pixels[y * w + (w / 2)]
                let midR = pixels[y * w + (w / 2 + 1)]
                interiorDiffX += abs(midL.x - midR.x) + abs(midL.y - midR.y) + abs(midL.z - midR.z)
            }
            seamDiffX /= Float(h)
            interiorDiffX /= Float(h)

            // Compare seam step (y = H-1 -> y = 0) against interior vertical step
            var seamDiffY: Float = 0
            var interiorDiffY: Float = 0
            for x in 0..<w {
                let top = pixels[0 * w + x]
                let bot = pixels[(h - 1) * w + x]
                seamDiffY += abs(top.x - bot.x) + abs(top.y - bot.y) + abs(top.z - bot.z)

                let midT = pixels[(h / 2) * w + x]
                let midB = pixels[(h / 2 + 1) * w + x]
                interiorDiffY += abs(midT.x - midB.x) + abs(midT.y - midB.y) + abs(midT.z - midB.z)
            }
            seamDiffY /= Float(w)
            interiorDiffY /= Float(w)

            #expect(seamDiffX <= max(interiorDiffX * 2.5, 0.03))
            #expect(seamDiffY <= max(interiorDiffY * 2.5, 0.03))
        }

        // 3D periodic check
        let extent3D = SIMD3<Float>(0.32, 0.32, 0.32)
        let d = 24
        let set3D = try generator.bake3D(
            parameters: WoodParameters(
                species: .maple,
                cut: .quarterSawn(tilt: 0.0, seed: 88, tilePeriod: extent3D),
                finish: .raw
            ),
            width: d, height: d, depth: d, physicalSize: extent3D, storageMode: .shared
        )
        let vox = readTexture3D(set3D.albedoHeight)
        #expect(variance(vox.map(luminance)) > 1e-4)
        var seamZ: Float = 0
        var interiorZ: Float = 0
        for y in 0..<d {
            for x in 0..<d {
                let a = vox[0 * d * d + y * d + x]
                let b = vox[(d - 1) * d * d + y * d + x]
                seamZ += abs(a.x - b.x) + abs(a.y - b.y) + abs(a.z - b.z)

                let m0 = vox[(d / 2) * d * d + y * d + x]
                let m1 = vox[(d / 2 + 1) * d * d + y * d + x]
                interiorZ += abs(m0.x - m1.x) + abs(m0.y - m1.y) + abs(m0.z - m1.z)
            }
        }
        seamZ /= Float(d * d)
        interiorZ /= Float(d * d)
        #expect(seamZ <= max(interiorZ * 2.5, 0.03))
    }

    @Test
    func woodPreviewRendersOffscreenAndNonBlockingEncodeWorks() throws {
        guard let context = Metal4Context(slotCount: 2, label: "WoodTests.Preview") else { return }

        // Verify shader library exports direct RT callable + bake + preview entry points
        let lib = try WoodGenerator.shaderLibrary(on: context.device)
        let exported = Set(lib.functionNames)
        #expect(exported.contains("woodEvaluate2D"))
        #expect(exported.contains("woodEvaluate3D"))
        #expect(exported.contains("woodBake2D"))
        #expect(exported.contains("woodBake3D"))
        #expect(exported.contains("woodPreview2D"))

        // Test live WoodPreview (MTL.Texture -> Artwork) offscreen rendering across channels
        for channel in [WoodPreview.Channel.shaded, .albedo, .normal, .fiberDirection] {
            let preview = WoodPreview(
                parameters: WoodParameters(species: .flameMaple, cut: .quarterSawn(), finish: .glossLacquer),
                physicalSize: SIMD2(0.35, 0.35),
                channel: channel,
                resolution: SIMD2(48, 48),
                animateLight: true
            )
            let relay = Relay<(SIMD2<Double>, GestureEvent)>()
            let kernel = try context.withCompiler(label: "WoodTests.Preview.Init") { compiler in
                try preview(
                    as: Format(interval: 1.0 / 60.0, slot: context.slotCount, signal: context.gate.event, output: .bgra8Unorm),
                    on: context.queue,
                    using: compiler,
                    with: relay
                )
            }
            let rendered = try #require(context.renderOffscreen(width: 48, height: 48) { slot, cmdBuf, target in
                kernel(Cursor(timestamp: 1.25, slot: slot), cmdBuf, target)
                return true
            })
            var bgra = [UInt8](repeating: 0, count: 48 * 48 * 4)
            rendered.getBytes(&bgra, bytesPerRow: 48 * 4, from: MTLRegionMake2D(0, 0, 48, 48), mipmapLevel: 0)
            var nonZeroPixels = 0
            for i in stride(from: 0, to: bgra.count, by: 4) {
                if bgra[i] > 0 || bgra[i + 1] > 0 || bgra[i + 2] > 0 {
                    nonZeroPixels += 1
                }
            }
            #expect(nonZeroPixels == 48 * 48)
        }

        // Test non-blocking encodeBake2D on a caller-owned command buffer
        let generator = try WoodGenerator(context: context)
        let targetSet = try generator.makeTextureSet2D(
            width: 32, height: 32,
            physicalSize: SIMD2(0.3, 0.3),
            constants: WoodParameters(species: .cedar).opticalConstants,
            storageMode: .shared
        )
        let table = try generator.makeArgumentTable()
        let uniformBuf = try generator.makeUniformBuffer(slotCount: 1)
        context.addResidents(targetSet.textures + [uniformBuf])
        _ = try #require(context.renderOffscreen(width: 8, height: 8) { _, cmdBuf, _ in
            (try? generator.encodeBake2D(
                parameters: WoodParameters(species: .cedar, cut: .endGrain(), finish: .raw),
                into: targetSet,
                on: cmdBuf,
                argumentTable: table,
                uniformBuffer: uniformBuf
            )) != nil
        })
        let baked = readTexture2D(targetSet.albedoHeight)
        #expect(variance(baked.map(luminance)) > 1e-4)
    }
}
