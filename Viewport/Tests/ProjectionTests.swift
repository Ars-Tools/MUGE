import CoreGraphics
import Metal
import QuartzCore
import Testing
import simd
import Viewport

@Test func screenAndWorldAgree() throws {
    let camera = OrbitCamera.view(target: SIMD3(2,1,1), azimuth: 0.6, elevation: 0.9, distance: 6, aspect: 2)
    let p = ViewportProjection(size: CGSize(width: 800, height: 400), matrix: camera.projection)
    let source = SIMD3<Double>(1.2, 0.5, 0.9)
    let pixel = try #require(p.point(source))
    let world = try #require(p.horizontalPoint(at: pixel, height: source.z))
    #expect(simd_distance(world, source) < 0.0001)
    var mesh = LineMesh()
    mesh.box(minimum: .zero, maximum: SIMD3(1,2,3))
    #expect(mesh.vertices.count == 24)
}

@Test func perspectiveHeightDragTracksScreenAcrossDistances() throws {
    let target = SIMD3<Float>(1.0, -0.5, 1.2)
    let size = CGSize(width: 800, height: 500)
    let distances: [Float] = [3.0, 10.0, 25.0]
    let sample = SIMD3<Double>(1.25, -0.2, 1.4)
    let dragPixels: CGFloat = 24.0

    var deltas: [Double] = []
    for distance in distances {
        let cam = OrbitCamera.view(
            target: target,
            azimuth: 0.5,
            elevation: 0.45,
            distance: distance,
            aspect: Float(size.width / size.height),
            near: 0.08,
            far: max(64.0, distance * 3.0)
        )
        let vp = ViewportProjection(size: size, matrix: cam.projection)
        let p0 = try #require(vp.point(sample))
        let z1 = vp.height(from: sample, translation: dragPixels)
        let moved = SIMD3<Double>(sample.x, sample.y, z1)
        let p1 = try #require(vp.point(moved))
        #expect(abs((p1.y - p0.y) - dragPixels) < 1e-2)
        deltas.append(z1 - sample.z)

        // Verify C0 continuity across shallow -> top-down elevation sweep
        var prevZ = vp.height(from: sample, translation: dragPixels)
        for step in 1...20 {
            let elev = 0.45 + Float(step) * (1.10 / 20.0)
            let sweepCam = OrbitCamera.view(
                target: target,
                azimuth: 0.5,
                elevation: elev,
                distance: distance,
                aspect: Float(size.width / size.height),
                near: 0.08,
                far: max(64.0, distance * 3.0)
            )
            let sweepVP = ViewportProjection(size: size, matrix: sweepCam.projection)
            let nextZ = sweepVP.height(from: sample, translation: dragPixels)
            #expect(nextZ.isFinite)
            // No abrupt cliff jump between adjacent 0.055 rad elevation steps
            #expect(abs(nextZ - prevZ) < Double(distance) * 0.5)
            prevZ = nextZ
        }

        // Eye-plane point (origin.w == 0) must return finite unchanged z without NaN
        let eyeZ = vp.height(from: SIMD3<Double>(cam.eye), translation: dragPixels)
        #expect(eyeZ == Double(cam.eye.z))
    }

    // World delta must scale monotonically with camera distance (no 7.44m cliff!)
    #expect(abs(deltas[1]) > abs(deltas[0]) * 2.5)
    #expect(abs(deltas[2]) > abs(deltas[1]) * 2.0)
}

private func verifyDisplayLinkClock<Link: DisplayLink>(_ linkType: Link.Type, layer: CAMetalLayer) throws {
    let link = try Link(
        layer: layer,
        preferredFrameRateRange: .targetFPS(60),
        schedule: .main,
        handler: { _ in }
    )
    defer { link.invalidate() }

    let initialSign = link.sign
    let t0 = link.time
    let b0 = link.base
    #expect(initialSign.isNumeric)
    #expect(t0.isNumeric)
    #expect(b0.isNumeric)
    #expect(link.rate > 0.5)
    #expect(link.sign == initialSign)

    link.isPaused = true
    let pausedSign = link.sign
    let pausedTime = link.time
    #expect(link.isPaused)
    #expect(link.rate == 0.0)
    #expect(pausedSign != initialSign)
    #expect(link.time == pausedTime)

    link.isPaused = false
    #expect(!link.isPaused)
    #expect(link.rate > 0.5)
    #expect(link.sign != pausedSign)
}

@Test func displayLinkSynchroniseSourcesAndInFlightGate() throws {
    let range = CAFrameRateRange.targetFPS(60)
    #expect(range.preferred == 60)
    #expect(range.maximum == 60)
    #expect(range.minimum == 30)

    let layer = CAMetalLayer()
    try verifyDisplayLinkClock(MetalDisplayLink.self, layer: layer)
    #if os(macOS)
    try verifyDisplayLinkClock(CoreVideoDisplayLink.self, layer: layer)
    #endif

    guard let context = Metal4Context(slotCount: 2, label: "Viewport.Test.A"),
          let sibling = Metal4Context(device: context.device, slotCount: 3, label: "Viewport.Test.B") else {
        return
    }
    // Single shared MTL4CommandQueue across independent Metal4Context instances on the same device
    #expect((context.queue as AnyObject) === (sibling.queue as AnyObject))
    #expect((context.queue as AnyObject) === (Metal4Context.commandQueue(for: context.device) as AnyObject))
    let gate = context.gate
    let now = CMClock.hostTimeClock.time
    let t1 = try #require(gate.acquire(until: now))
    let t2 = try #require(gate.acquire(until: now))
    #expect(t1 == 1)
    #expect(t2 == 2)
    // Capacity saturated and deadline already reached -> non-blocking nil
    #expect(gate.acquire(until: now) == nil)
    // Out-of-order cancel(t2) while t1 is still in-flight MUST NOT advance signaledValue or unblock slot 0!
    gate.cancel(t2)
    #expect(gate.event.signaledValue == 0)
    #expect(gate.acquire(until: now) == nil)
    // Once t1 completes/cancels, both t1 and t2 drain contiguously to watermark 2
    gate.cancel(t1)
    #expect(gate.event.signaledValue == 2)
    let t3 = try #require(gate.acquire(until: CMClock.hostTimeClock.time + CMTime(value: 50, timescale: 1_000)))
    #expect(t3 == 3)
    gate.cancel(t3)
    #expect(gate.event.signaledValue == 3)

    let msl = """
    #include <metal_stdlib>
    using namespace metal;
    vertex float4 vs_fill(uint vid [[vertex_id]]) {
        float2 pos[3] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
        return float4(pos[vid], 0, 1);
    }
    fragment float4 fs_fill(constant float4 &color [[buffer(0)]]) {
        return color;
    }
    """
    weak var weakCompiler: AnyObject?
    let pso: any MTLRenderPipelineState = try autoreleasepool {
        try context.withCompiler(label: "Viewport.Test.Init") { compiler in
            weakCompiler = compiler
            let lib = try #require(context.makeLibrary(source: msl, compiler: compiler))
            return try #require(context.makeRenderPipeline(library: lib, vertex: "vs_fill", fragment: "fs_fill", compiler: compiler))
        }
    }
    #expect(weakCompiler == nil, "Transient MTL4Compiler must be released after withCompiler scope")
    let table = try #require(context.makeArgumentTable(maxBufferCount: 1))
    let colorBuf = try #require(context.device.makeBuffer(length: 256, options: .storageModeShared))
    colorBuf.contents().storeBytes(of: SIMD4<Float>(0.25, 0.5, 1.0, 1.0), as: SIMD4<Float>.self)
    context.addResident(colorBuf)

    let tex = try #require(context.renderOffscreen(width: 32, height: 32) { _, cmdBuf, target in
        let pass = MTL4RenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cmdBuf.makeRenderCommandEncoder(descriptor: pass) else { return false }
        table.setAddress(colorBuf.gpuAddress, index: 0)
        enc.setRenderPipelineState(pso)
        enc.setArgumentTable(table, stages: .fragment)
        enc.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        return true
    })
    var pixel = [UInt8](repeating: 0, count: 4)
    tex.getBytes(&pixel, bytesPerRow: 128, from: MTLRegionMake2D(16, 16, 1, 1), mipmapLevel: 0)
    // BGRA8: B = 255, G ~ 128, R ~ 64, A = 255
    #expect(pixel[0] == 255)
    #expect(abs(Int(pixel[1]) - 128) <= 2)
    #expect(abs(Int(pixel[2]) - 64) <= 2)
    #expect(pixel[3] == 255)

    // Verify swapResident inside encode closure across slot retirement cycle without re-entrancy
    let altBuf = try #require(context.device.makeBuffer(length: 256, options: .storageModeShared))
    altBuf.contents().storeBytes(of: SIMD4<Float>(1.0, 0.0, 0.0, 1.0), as: SIMD4<Float>.self)
    var swapped = false
    for _ in 0..<3 {
        let out = try #require(context.renderOffscreen(width: 16, height: 16) { slot, cmdBuf, target in
            if !swapped {
                context.swapResident(old: colorBuf, new: altBuf, retiringSlot: slot)
                swapped = true
            }
            let pass = MTL4RenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            guard let enc = cmdBuf.makeRenderCommandEncoder(descriptor: pass) else { return false }
            table.setAddress(altBuf.gpuAddress, index: 0)
            enc.setRenderPipelineState(pso)
            enc.setArgumentTable(table, stages: .fragment)
            enc.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
            return true
        })
        out.getBytes(&pixel, bytesPerRow: 64, from: MTLRegionMake2D(8, 8, 1, 1), mipmapLevel: 0)
        // BGRA8 for (1, 0, 0, 1): B = 0, G = 0, R = 255, A = 255
        #expect(pixel[0] == 0)
        #expect(pixel[1] == 0)
        #expect(pixel[2] == 255)
        #expect(pixel[3] == 255)
    }

    // Verify aborted encode (returning false) + sub-16px offscreen texture + outside-encode swapResident
    let aborted = context.renderOffscreen(width: 4, height: 4) { _, _, target in
        #expect(target.width == 4 && target.height == 4)
        return false
    }
    #expect(aborted == nil)
    let thirdBuf = try #require(context.device.makeBuffer(length: 256, options: .storageModeShared))
    thirdBuf.contents().storeBytes(of: SIMD4<Float>(0.0, 1.0, 0.0, 1.0), as: SIMD4<Float>.self)
    context.swapResident(old: altBuf, new: thirdBuf)
    let smallOut = try #require(context.renderOffscreen(width: 4, height: 4) { _, cmdBuf, target in
        #expect(target.width == 4 && target.height == 4)
        let pass = MTL4RenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cmdBuf.makeRenderCommandEncoder(descriptor: pass) else { return false }
        table.setAddress(thirdBuf.gpuAddress, index: 0)
        enc.setRenderPipelineState(pso)
        enc.setArgumentTable(table, stages: .fragment)
        enc.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        return true
    })
    smallOut.getBytes(&pixel, bytesPerRow: 16, from: MTLRegionMake2D(2, 2, 1, 1), mipmapLevel: 0)
    #expect(pixel[0] == 0 && pixel[1] == 255 && pixel[2] == 0 && pixel[3] == 255)
}
