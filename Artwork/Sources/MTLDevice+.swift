//
//  MTLDevice+.swift
//  MUGE
//
//  Created by Kota on 6/2/26.
//
@preconcurrency import Metal
@preconcurrency import simd
import typealias Synchronization.Mutex
@usableFromInline
let library: Mutex<Dictionary<DeviceResource<String>, MTLLibrary>> = .init(.init())
@usableFromInline
struct DeviceResource<Secondary: Hashable>: Hashable {
    @usableFromInline let primary: ObjectIdentifier
    @usableFromInline let secondary: Secondary
}
extension MTLDevice {
    /// Creates a transient `MTL4Compiler` honoring `descriptor` without retaining it globally.
    /// Prefer reusing a single scoped compiler across an initialization pass via
    /// `Metal4Context.withCompiler(for:descriptor:_:)` and `Artwork.callAsFunction(as:on:using:with:)`.
    @available(*, deprecated, message: "Create a transient compiler per initialization scope (e.g. Metal4Context.withCompiler) and pass it via `using:` instead of relying on defaultCompiler().")
    public func defaultCompiler(descriptor: MTL4CompilerDescriptor = .init()) throws -> MTL4Compiler {
        try makeCompiler(descriptor: descriptor)
    }
    public func defaultLibrary(package bundle: Bundle = .main) throws -> MTLLibrary {
        try library.withLock {
            if case.some(let library) = $0[.init(primary: .init(self), secondary: bundle.bundleIdentifier ?? bundle.bundlePath)] {
                return library
            } else {
                let library = try makeDefaultLibrary(bundle: bundle)
                $0.updateValue(library, forKey: .init(primary: .init(self), secondary: bundle.bundleIdentifier ?? bundle.bundlePath))
                return library
            }
        }
    }
}
