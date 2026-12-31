//
//  Protocol.swift
//  MUGE
//
//  Created by Kota on 12/9/25.
//
import Artwork
import CIArtwork
import CoreGraphics

public protocol CGArtwork: CIArtwork {
    func cgImage(at: CFTimeInterval) -> Optional<CGImage>
}

extension CGArtwork {
    @inlinable
    public func ciImage(at timeline: CFTimeInterval) -> Optional<CIImage> {
        cgImage(at: timeline).map(CIImage.init(cgImage:))
    }
}
