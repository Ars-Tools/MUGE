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
let compiler: Mutex<Dictionary<DeviceResource<MTL4CompilerDescriptor>, MTL4Compiler>> = .init(.init())
@usableFromInline
let library: Mutex<Dictionary<DeviceResource<String>, MTLLibrary>> = .init(.init())
@usableFromInline
struct DeviceResource<Secondary: Hashable>: Hashable {
    @usableFromInline let primary: ObjectIdentifier
    @usableFromInline let secondary: Secondary
}
extension MTLDevice {
    public func defaultCompiler(descriptor: MTL4CompilerDescriptor = .init()) throws -> MTL4Compiler {
        try compiler.withLock {
            if case.some(let compiler) = $0[.init(primary: .init(self), secondary: descriptor)] {
                return compiler
            } else {
                let compiler = try makeCompiler(descriptor: .init())
                $0.updateValue(compiler, forKey: .init(primary: .init(self), secondary: descriptor))
                return compiler
            }
        }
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
//    @inlinable
//    public var defaultLibrary: MTLLibrary {
//        get throws {
//            try library.withLock {
//                switch $0[.init(self)] {
//                case.some(let library):
//                    return library
//                case.none:
//                    let library = try makeDefaultLibrary(bundle: .module)
//                    $0.updateValue(library, forKey: .init(self))
//                    return library
//                }
//            }
//        }
//    }
}
extension Array: Sendable where Element: MTL4ArgumentTable {}
