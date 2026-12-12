//
//  FigureTestCases.swift
//  MUGE
//
//  Created by Kota on 7/28/26.
//

import Testing
@testable import Figure

@Suite
struct FigureTestCases {
    @Test
    func pickIDZeroIsReserved() {
        #expect(PickID.none.rawValue == 0)
        #expect(PickID.none.isNone)
        #expect(!PickID(rawValue: 1).isNone)
    }

    @Test
    func pickTargetsDistinguishShapesAndHandles() {
        let shape = ShapeID(rawValue: 42)
        let handle = HandleID(rawValue: 3)

        #expect(PickTarget.shape(shape) != PickTarget.handle(shape: shape, handle: handle))
    }
}
