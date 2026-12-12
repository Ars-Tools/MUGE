//
//  Bézier+Editor.swift
//  MUGE
//
//  Created by Kota on 5/28/26.
//

@preconcurrency import Artwork
@preconcurrency import Combine
@preconcurrency import Metal
import Foundation
import SwiftUI
import Synchronization
import simd

extension Bezier {
    public final class Document: @unchecked Sendable {
        public let maximumCurveCount: Int
        public let maximumPointCount: Int

        private let curveStorage: Mutex<[Bezier]>
        private let pointStorage: Mutex<[Point]>

        public init(curves: [Bezier] = [.preview], points: [Point] = [], maximumCurveCount: Int = 256, maximumPointCount: Int = 256) {
            self.maximumCurveCount = max(1, maximumCurveCount)
            self.maximumPointCount = max(1, maximumPointCount)
            curveStorage = Mutex(Array(curves.prefix(self.maximumCurveCount)))
            pointStorage = Mutex(Array(points.prefix(self.maximumPointCount)))
        }

        public var curves: [Bezier] {
            get { snapshot() }
            set { replace(with: newValue) }
        }

        public var points: [Point] {
            get { pointSnapshot() }
            set { replace(points: newValue) }
        }

        public func snapshot() -> [Bezier] {
            curveStorage.withLock { curves in
                curves
            }
        }

        public func pointSnapshot() -> [Point] {
            pointStorage.withLock { points in
                points
            }
        }

        public func replace(with curves: [Bezier]) {
            curveStorage.withLock { storage in
                storage = Array(curves.prefix(maximumCurveCount))
            }
        }

        public func replace(points: [Point]) {
            pointStorage.withLock { storage in
                storage = Array(points.prefix(maximumPointCount))
            }
        }

        public func replace(curves: [Bezier], points: [Point]) {
            replace(with: curves)
            replace(points: points)
        }

        @discardableResult
        public func append(_ curve: Bezier) -> Bool {
            curveStorage.withLock { curves in
                guard curves.count < maximumCurveCount else {
                    return false
                }
                curves.append(curve)
                return true
            }
        }

        @discardableResult
        public func append(_ point: Point) -> Bool {
            pointStorage.withLock { points in
                guard points.count < maximumPointCount else {
                    return false
                }
                points.append(point)
                return true
            }
        }

        public func removeAll() {
            curveStorage.withLock { curves in
                curves.removeAll()
            }
            pointStorage.withLock { points in
                points.removeAll()
            }
        }
    }
}

extension Bezier {
    @MainActor
    public final class EditorState: ObservableObject, @unchecked Sendable {
        nonisolated public let objectWillChange = ObservableObjectPublisher()
        public let document: Document
        public let maximumCurveCount: Int
        public let maximumPointCount: Int

        private weak var undoManager: UndoManager?
        private var state: State
        nonisolated private let renderState: Mutex<Snapshot>

        public init(document: Document) {
            self.document = document
            maximumCurveCount = document.maximumCurveCount
            maximumPointCount = document.maximumPointCount
            let curves = document.snapshot()
            let points = document.pointSnapshot()
            let state = State(curves: curves, points: points)
            self.state = state
            renderState = Mutex(Self.makeSnapshot(curves: state.curves,
                                                  points: state.points,
                                                  selection: state.selection,
                                                  selectedPointIndex: state.selectedPointIndex,
                                                  maximumCurveCount: document.maximumCurveCount,
                                                  maximumPointCount: document.maximumPointCount,
                                                  canUndo: false,
                                                  canRedo: false))
        }

        public convenience init(curves: [Bezier] = [.preview], points: [Point] = [], maximumCurveCount: Int = 256, maximumPointCount: Int = 256) {
            self.init(document: .init(curves: curves, points: points, maximumCurveCount: maximumCurveCount, maximumPointCount: maximumPointCount))
        }

        public var curves: [Bezier] {
            get { state.curves }
            set {
                write { state in
                    state.curves = Array(newValue.prefix(maximumCurveCount))
                    state.selection = .none
                    state.selectedPointIndex = .none
                    state.activeDrag = .none
                    state.dragBaseline = .none
                }
            }
        }

        public var points: [Point] {
            get { state.points }
            set {
                write { state in
                    state.points = Array(newValue.prefix(maximumPointCount))
                    state.selection = .none
                    state.selectedPointIndex = .none
                    state.activeDrag = .none
                    state.dragBaseline = .none
                }
            }
        }

        public func append(_ curve: Bezier) {
            write { state in
                guard state.curves.count < maximumCurveCount else {
                    return
                }
                recordUndo(in: &state)
                state.curves.append(curve)
                state.selection = .init(curveIndex: state.curves.count - 1, handle: .end)
                state.selectedPointIndex = .none
            }
        }

        public func append(_ point: Point) {
            write { state in
                guard state.points.count < maximumPointCount else {
                    return
                }
                recordUndo(in: &state)
                state.points.append(point)
                state.selection = .none
                state.selectedPointIndex = state.points.count - 1
            }
        }

        public func addCurve(centeredAt point: SIMD2<Float64> = .init(0.5, 0.5)) {
            write { state in
                guard state.curves.count < maximumCurveCount else {
                    return
                }
                recordUndo(in: &state)
                state.curves.append(defaultCurve(centeredAt: clippedPoint(point)))
                state.selection = .init(curveIndex: state.curves.count - 1, handle: .end)
                state.selectedPointIndex = .none
            }
        }

        public func addPoint(at point: SIMD2<Float64> = .init(0.5, 0.5)) {
            append(Point(clippedPoint(point)))
        }

        public func deleteSelected() {
            write { state in
                if let index = selectedCurveIndex(in: state) {
                    recordUndo(in: &state)
                    removeCurve(at: index, in: &state)
                } else if let index = selectedPointIndex(in: state) {
                    recordUndo(in: &state)
                    removePoint(at: index, in: &state)
                }
            }
        }

        public func duplicateSelected(offset: SIMD2<Float64> = .zero) {
            write { state in
                if let index = selectedCurveIndex(in: state), state.curves.count < maximumCurveCount {
                    recordUndo(in: &state)
                    state.curves.insert(translated(state.curves[index], by: offset), at: index + 1)
                    state.selection = .init(curveIndex: index + 1, handle: state.selection?.handle ?? .end)
                    state.selectedPointIndex = .none
                } else if let index = selectedPointIndex(in: state), state.points.count < maximumPointCount {
                    recordUndo(in: &state)
                    state.points.insert(translated(state.points[index], by: offset), at: index + 1)
                    state.selection = .none
                    state.selectedPointIndex = index + 1
                }
            }
        }

        public func splitSelected(into count: Int) {
            write { state in
                let count = max(2, count)
                guard let index = selectedCurveIndex(in: state), state.curves.count + count - 1 <= maximumCurveCount else {
                    return
                }
                recordUndo(in: &state)
                let pieces = state.curves[index].splitByLength(into: count)
                guard pieces.count == count else {
                    return
                }
                state.curves.replaceSubrange(index...index, with: pieces)
                state.selection = .init(curveIndex: index, handle: .end)
                state.selectedPointIndex = .none
            }
        }

        public func canSplitSelected(into count: Int) -> Bool {
            let count = max(2, count)
            return selectedCurveIndex(in: state) != nil && state.curves.count + count - 1 <= maximumCurveCount
        }

        public func translateSelected(by offset: SIMD2<Float64>) {
            write { state in
                if let index = selectedCurveIndex(in: state) {
                    recordUndo(in: &state)
                    state.curves[index] = translated(state.curves[index], by: offset)
                } else if let index = selectedPointIndex(in: state) {
                    recordUndo(in: &state)
                    state.points[index] = translated(state.points[index], by: offset)
                }
            }
        }

        public func selectedCurveHandlePosition() -> SIMD2<Float64>? {
            guard let selection = state.selection, state.curves.indices.contains(selection.curveIndex) else {
                return .none
            }
            return handlePosition(selection.handle, in: state.curves[selection.curveIndex])
        }

        public func selectedPointPosition() -> SIMD2<Float64>? {
            guard let index = selectedPointIndex(in: state) else {
                return .none
            }
            return state.points[index].position
        }

        public func selectedHandlePosition() -> SIMD2<Float64>? {
            selectedCurveHandlePosition() ?? selectedPointPosition()
        }

        public func setSelectedHandlePosition(_ point: SIMD2<Float64>) {
            write { state in
                let point = clippedPoint(point)
                if let selection = state.selection, state.curves.indices.contains(selection.curveIndex) {
                    guard handlePosition(selection.handle, in: state.curves[selection.curveIndex]) != point else {
                        return
                    }
                    recordUndo(in: &state)
                    move(selection, to: point, in: &state.curves)
                    state.selection = selection
                    state.selectedPointIndex = .none
                } else if let index = selectedPointIndex(in: state) {
                    guard state.points[index].position != point else {
                        return
                    }
                    recordUndo(in: &state)
                    state.points[index].position = point
                    state.selection = .none
                    state.selectedPointIndex = index
                }
            }
        }

        public func setSelectedCurveHandleCoordinate(_ value: Float64, axis: Int) {
            guard var point = selectedCurveHandlePosition() else {
                return
            }
            if axis == 0 {
                point.x = value
            } else {
                point.y = value
            }
            setSelectedHandlePosition(point)
        }

        public func setSelectedPointCoordinate(_ value: Float64, axis: Int) {
            guard var point = selectedPointPosition() else {
                return
            }
            if axis == 0 {
                point.x = value
            } else {
                point.y = value
            }
            setSelectedHandlePosition(point)
        }

        public func setSelectedHandleCoordinate(_ value: Float64, axis: Int) {
            guard var point = selectedHandlePosition() else {
                return
            }
            if axis == 0 {
                point.x = value
            } else {
                point.y = value
            }
            setSelectedHandlePosition(point)
        }

        public func removeAll() {
            write { state in
                guard !state.curves.isEmpty || !state.points.isEmpty else {
                    return
                }
                recordUndo(in: &state)
                state.curves.removeAll()
                state.points.removeAll()
                state.selection = .none
                state.selectedPointIndex = .none
                state.activeDrag = .none
                state.dragBaseline = .none
            }
        }

        public func undo() {
            write { state in
                commitPendingDrag(in: &state)
            }
            undoManager?.undo()
        }

        public func redo() {
            write { state in
                commitPendingDrag(in: &state)
            }
            undoManager?.redo()
        }

        @usableFromInline
        func setUndoManager(_ undoManager: UndoManager?) {
            self.undoManager = undoManager
        }
    }
}

extension Bezier.EditorState {
    private struct State {
        var curves: [Bezier]
        var points: [Point]
        var selection: Bezier.EditorSelection?
        var selectedPointIndex: Int?
        var activeDrag: DragAction?
        var dragBaseline: History?

        init(curves: [Bezier], points: [Point]) {
            self.curves = curves
            self.points = points
            selection = curves.isEmpty ? .none : .init(curveIndex: 0, handle: .end)
            selectedPointIndex = curves.isEmpty && !points.isEmpty ? 0 : .none
            activeDrag = .none
            dragBaseline = .none
        }
    }

    private struct History: Equatable, Sendable {
        var curves: [Bezier]
        var points: [Point]
        var selection: Bezier.EditorSelection?
        var selectedPointIndex: Int?
    }

    private enum DragAction {
        case handle(Bezier.EditorSelection)
        case curve(curveIndex: Int, origin: SIMD2<Float64>)
        case point(Int)
    }

    @usableFromInline
    enum Input: Sendable {
        case dragBegan
        case dragChanged
        case dragEnded
        case dragCancelled
        case tap
        case longPress
    }

    @usableFromInline
    struct Snapshot: Sendable {
        @usableFromInline var curves: [Bezier]
        @usableFromInline var points: [Point]
        @usableFromInline var selection: Bezier.EditorSelection?
        @usableFromInline var selectedPointIndex: Int?
        @usableFromInline var canUndo: Bool
        @usableFromInline var canRedo: Bool
        @usableFromInline var canAdd: Bool
        @usableFromInline var canAddPoint: Bool
        @usableFromInline var canDelete: Bool
        @usableFromInline var canDuplicate: Bool
        @usableFromInline var canTranslate: Bool
    }

    @usableFromInline
    func snapshot() -> Snapshot {
        Self.makeSnapshot(curves: state.curves,
                          points: state.points,
                          selection: state.selection,
                          selectedPointIndex: state.selectedPointIndex,
                          maximumCurveCount: maximumCurveCount,
                          maximumPointCount: maximumPointCount,
                          canUndo: undoManager?.canUndo ?? false,
                          canRedo: undoManager?.canRedo ?? false)
    }

    nonisolated func renderingSnapshot() -> Snapshot {
        renderState.withLock { snapshot in
            snapshot
        }
    }

    @usableFromInline
    func receive(point: SIMD2<Float64>, input: Input) {
        let point = clippedPoint(point)
        switch input {
        case .dragBegan, .dragChanged:
            beginOrContinueDrag(at: point)
        case .dragEnded:
            endDrag(at: point)
        case .dragCancelled:
            cancelDrag()
        case .tap:
            tap(at: point)
        case .longPress:
            deleteOrDeselect(at: point)
        }
    }

    @usableFromInline
    func beginOrContinueDrag(at point: SIMD2<Float64>) {
        write { state in
            let point = clippedPoint(point)
            if state.activeDrag == nil {
                beginDragIfNeeded(from: point, in: &state)
            }

            applyDrag(at: point, in: &state)
        }
    }

    @usableFromInline
    func dragChanged(from start: SIMD2<Float64>, to point: SIMD2<Float64>) {
        write { state in
            beginDragIfNeeded(from: clippedPoint(start), in: &state)
            applyDrag(at: clippedPoint(point), in: &state)
        }
    }

    @usableFromInline
    func endDrag(at point: SIMD2<Float64>) {
        write { state in
            guard state.activeDrag != nil else {
                return
            }
            applyDrag(at: clippedPoint(point), in: &state)
            commitPendingDrag(in: &state)
        }
    }

    @usableFromInline
    func dragEnded(from start: SIMD2<Float64>, to point: SIMD2<Float64>) {
        write { state in
            beginDragIfNeeded(from: clippedPoint(start), in: &state)
            applyDrag(at: clippedPoint(point), in: &state)
            commitPendingDrag(in: &state)
        }
    }

    @usableFromInline
    func cancelDrag() {
        write { state in
            if let baseline = state.dragBaseline {
                restore(baseline, in: &state)
            }
            state.activeDrag = .none
            state.dragBaseline = .none
        }
    }

    private func beginDragIfNeeded(from point: SIMD2<Float64>, in state: inout State) {
        guard state.activeDrag == nil else {
            return
        }
        if let pointIndex = nearestPoint(to: point, in: state.points) {
            state.selection = .none
            state.selectedPointIndex = pointIndex
            state.activeDrag = .point(pointIndex)
        } else if let hit = nearestHandle(to: point, in: state.curves) {
            state.selection = hit
            state.selectedPointIndex = .none
            state.activeDrag = .handle(hit)
        } else if let curveIndex = nearestCurve(to: point, in: state.curves, threshold: 0.035) {
            state.selection = nearestHandle(on: curveIndex, to: point, in: state.curves)
            state.selectedPointIndex = .none
            state.activeDrag = .curve(curveIndex: curveIndex, origin: point)
        }
        if state.activeDrag != nil {
            state.dragBaseline = history(from: state)
        }
    }

    private func applyDrag(at point: SIMD2<Float64>, in state: inout State) {
        guard let activeDrag = state.activeDrag else {
            return
        }

        switch activeDrag {
        case .handle(let selection):
            move(selection, to: point, in: &state.curves)
            state.selection = selection
            state.selectedPointIndex = .none
        case .curve(let curveIndex, let origin):
            guard state.curves.indices.contains(curveIndex) else {
                return
            }
            let baselineCurve: Bezier
            if let baseline = state.dragBaseline, baseline.curves.indices.contains(curveIndex) {
                baselineCurve = baseline.curves[curveIndex]
            } else {
                baselineCurve = state.curves[curveIndex]
            }
            let handle = state.selection?.curveIndex == curveIndex ? state.selection?.handle ?? .end : .end
            state.curves[curveIndex] = translated(baselineCurve, by: point - origin)
            state.selection = .init(curveIndex: curveIndex, handle: handle)
            state.selectedPointIndex = .none
        case .point(let pointIndex):
            guard state.points.indices.contains(pointIndex) else {
                return
            }
            state.points[pointIndex].position = clippedPoint(point)
            state.selection = .none
            state.selectedPointIndex = pointIndex
        }
    }

    @usableFromInline
    func tap(at point: SIMD2<Float64>) {
        write { state in
            let point = clippedPoint(point)
            commitPendingDrag(in: &state)
            if let pointIndex = nearestPoint(to: point, in: state.points) {
                state.selection = .none
                state.selectedPointIndex = pointIndex
            } else if let hit = nearestHandle(to: point, in: state.curves) {
                state.selection = hit
                state.selectedPointIndex = .none
            } else if let curveIndex = nearestCurve(to: point, in: state.curves, threshold: 0.035) {
                state.selection = nearestHandle(on: curveIndex, to: point, in: state.curves)
                state.selectedPointIndex = .none
            } else {
                state.selection = .none
                state.selectedPointIndex = .none
            }
        }
    }

    private func deleteOrDeselect(at point: SIMD2<Float64>) {
        write { state in
            let point = clippedPoint(point)
            commitPendingDrag(in: &state)
            if let pointIndex = nearestPoint(to: point, in: state.points, threshold: 0.045), state.points.indices.contains(pointIndex) {
                recordUndo(in: &state)
                removePoint(at: pointIndex, in: &state)
                return
            }

            let curveIndex = nearestHandle(to: point, in: state.curves)?.curveIndex ?? nearestCurve(to: point, in: state.curves, threshold: 0.045)
            guard let curveIndex, state.curves.indices.contains(curveIndex) else {
                state.selection = .none
                state.selectedPointIndex = .none
                state.activeDrag = .none
                state.dragBaseline = .none
                return
            }

            recordUndo(in: &state)
            removeCurve(at: curveIndex, in: &state)
        }
    }

    private func write(_ body: (inout State) -> Void) {
        body(&state)
        document.replace(curves: state.curves, points: state.points)
        publishRenderSnapshot()
        objectWillChange.send()
    }

    private func publishRenderSnapshot() {
        let snapshot = Self.makeSnapshot(curves: state.curves,
                                         points: state.points,
                                         selection: state.selection,
                                         selectedPointIndex: state.selectedPointIndex,
                                         maximumCurveCount: maximumCurveCount,
                                         maximumPointCount: maximumPointCount,
                                         canUndo: false,
                                         canRedo: false)
        renderState.withLock { renderState in
            renderState = snapshot
        }
    }

    private static func makeSnapshot(curves: [Bezier], points: [Point], selection: Bezier.EditorSelection?, selectedPointIndex: Int?, maximumCurveCount: Int, maximumPointCount: Int, canUndo: Bool, canRedo: Bool) -> Snapshot {
        let curveSelected = selection.map { curves.indices.contains($0.curveIndex) } ?? false
        let pointSelected = selectedPointIndex.map { points.indices.contains($0) } ?? false
        return .init(curves: curves,
                     points: points,
                     selection: curveSelected ? selection : .none,
                     selectedPointIndex: pointSelected ? selectedPointIndex : .none,
                     canUndo: canUndo,
                     canRedo: canRedo,
                     canAdd: curves.count < maximumCurveCount,
                     canAddPoint: points.count < maximumPointCount,
                     canDelete: curveSelected || pointSelected,
                     canDuplicate: (curveSelected && curves.count < maximumCurveCount) || (pointSelected && points.count < maximumPointCount),
                     canTranslate: curveSelected || pointSelected)
    }

    private func defaultCurve(centeredAt point: SIMD2<Float64>) -> Bezier {
        let span = SIMD2<Float64>(0.18, 0)
        let lift = SIMD2<Float64>(0, 0.16)
        return Bezier(start: clippedPoint(point - span),
                      control0: clippedPoint(point - span * 0.35 + lift),
                      control1: clippedPoint(point + span * 0.35 - lift),
                      end: clippedPoint(point + span))
    }

    private func selectedCurveIndex(in state: State) -> Int? {
        guard let index = state.selection?.curveIndex, state.curves.indices.contains(index) else {
            return .none
        }
        return index
    }

    private func selectedPointIndex(in state: State) -> Int? {
        guard let index = state.selectedPointIndex, state.points.indices.contains(index) else {
            return .none
        }
        return index
    }

    private func removeCurve(at index: Int, in state: inout State) {
        state.curves.remove(at: index)
        state.selectedPointIndex = .none
        state.activeDrag = .none
        state.dragBaseline = .none
        if state.curves.isEmpty {
            state.selection = .none
        } else {
            state.selection = .init(curveIndex: min(index, state.curves.count - 1), handle: .end)
        }
    }

    private func removePoint(at index: Int, in state: inout State) {
        state.points.remove(at: index)
        state.selection = .none
        state.activeDrag = .none
        state.dragBaseline = .none
        if state.points.isEmpty {
            state.selectedPointIndex = .none
        } else {
            state.selectedPointIndex = min(index, state.points.count - 1)
        }
    }

    private func history(from state: State) -> History {
        .init(curves: state.curves, points: state.points, selection: state.selection, selectedPointIndex: state.selectedPointIndex)
    }

    private func recordUndo(in state: inout State) {
        commitPendingDrag(in: &state)
        registerUndo(history(from: state))
    }

    @discardableResult
    private func commitPendingDrag(in state: inout State) -> Bool {
        guard state.activeDrag != nil || state.dragBaseline != nil else {
            return false
        }
        if let baseline = state.dragBaseline, baseline != history(from: state) {
            registerUndo(baseline)
        }
        state.activeDrag = .none
        state.dragBaseline = .none
        return true
    }

    private func registerUndo(_ history: History) {
        undoManager?.registerUndo(withTarget: self) { editor in
            editor.restoreFromUndo(history)
        }
    }

    private func restoreFromUndo(_ target: History) {
        write { state in
            let current = history(from: state)
            restore(target, in: &state)
            registerUndo(current)
        }
    }

    private func restore(_ history: History, in state: inout State) {
        state.curves = history.curves
        state.points = history.points
        state.selection = history.selection.flatMap { selection in
            state.curves.indices.contains(selection.curveIndex) ? selection : .none
        }
        state.selectedPointIndex = history.selectedPointIndex.flatMap { index in
            state.points.indices.contains(index) ? index : .none
        }
        state.activeDrag = .none
        state.dragBaseline = .none
    }
}

extension Bezier {
    @usableFromInline
    enum EditorHandle: UInt32, Sendable {
        case start = 0
        case control0 = 1
        case control1 = 2
        case end = 3

        @usableFromInline
        static let all: [EditorHandle] = [.start, .control0, .control1, .end]
    }

    @usableFromInline
    struct EditorSelection: Equatable, Sendable {
        @usableFromInline var curveIndex: Int
        @usableFromInline var handle: EditorHandle
    }
}

extension Bezier {
    public struct Editor: View {
        @StateObject private var editor: EditorState
        @State private var splitCount = 2
        @Environment(\.undoManager) private var undoManager
        private let style: Style
        private let pointStyle: Point.Style

        public init(curves: [Bezier] = [.preview], points: [Point] = [], maximumCurveCount: Int = 256, maximumPointCount: Int = 256, style: Style = .editorDefault, pointStyle: Point.Style = .editorDefault) {
            self.style = style
            self.pointStyle = pointStyle
            _editor = .init(wrappedValue: .init(curves: curves, points: points, maximumCurveCount: maximumCurveCount, maximumPointCount: maximumPointCount))
        }

        public init(document: Document, style: Style = .editorDefault, pointStyle: Point.Style = .editorDefault) {
            self.style = style
            self.pointStyle = pointStyle
            _editor = .init(wrappedValue: .init(document: document))
        }

        public var body: some View {
            let _ = editor.setUndoManager(undoManager)
            let snapshot = editor.snapshot()
            VStack(spacing: 0) {
                controls(snapshot: snapshot)
                Divider()
                canvas
            }
        }

        private var canvas: some View {
            Exhibit(artwork: EditorArtwork(editor: editor, style: style, pointStyle: pointStyle))
        }

        private func controls(snapshot: EditorState.Snapshot) -> some View {
            TabView {
                bezierControls(snapshot: snapshot)
                    .tabItem { Text("Bezier") }
                pointControls(snapshot: snapshot)
                    .tabItem { Text("Point") }
            }
            .frame(height: 92)
        }

        private func bezierControls(snapshot: EditorState.Snapshot) -> some View {
            HStack(spacing: 6) {
                iconButton("plus", help: "Add Curve", disabled: !snapshot.canAdd) {
                    editor.addCurve()
                }
                iconButton("trash", help: "Delete Curve", disabled: snapshot.selection == nil) {
                    editor.deleteSelected()
                }
                iconButton("plus.square.on.square", help: "Duplicate Curve", disabled: snapshot.selection == nil || !snapshot.canAdd) {
                    editor.duplicateSelected()
                }

                Divider().frame(height: 24)

                splitControls

                Divider().frame(height: 24)

                historyControls(snapshot: snapshot)

                Divider().frame(height: 24)

                moveControls(disabled: snapshot.selection == nil)

                Divider().frame(height: 24)

                coordinateControls(title: curveTitle(snapshot: snapshot), x: curveCoordinateBinding(axis: 0), y: curveCoordinateBinding(axis: 1), disabled: snapshot.selection == nil)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }

        private func pointControls(snapshot: EditorState.Snapshot) -> some View {
            HStack(spacing: 6) {
                iconButton("circle.fill", help: "Add Point", disabled: !snapshot.canAddPoint) {
                    editor.addPoint()
                }
                iconButton("trash", help: "Delete Point", disabled: snapshot.selectedPointIndex == nil) {
                    editor.deleteSelected()
                }
                iconButton("plus.square.on.square", help: "Duplicate Point", disabled: snapshot.selectedPointIndex == nil || !snapshot.canAddPoint) {
                    editor.duplicateSelected()
                }

                Divider().frame(height: 24)

                historyControls(snapshot: snapshot)

                Divider().frame(height: 24)

                moveControls(disabled: snapshot.selectedPointIndex == nil)

                Divider().frame(height: 24)

                coordinateControls(title: pointTitle(snapshot: snapshot), x: pointCoordinateBinding(axis: 0), y: pointCoordinateBinding(axis: 1), disabled: snapshot.selectedPointIndex == nil)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }

        private var splitControls: some View {
            HStack(spacing: 4) {
                Text("\(splitCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                Stepper("Segments", value: splitCountBinding, in: 2...64)
                    .labelsHidden()
                    .frame(width: 48)
                iconButton("scissors", help: "Split by Length", disabled: !editor.canSplitSelected(into: splitCount)) {
                    editor.splitSelected(into: splitCount)
                }
            }
        }

        private var splitCountBinding: Binding<Int> {
            Binding {
                splitCount
            } set: { value in
                splitCount = min(max(value, 2), 64)
            }
        }

        private func historyControls(snapshot: EditorState.Snapshot) -> some View {
            HStack(spacing: 6) {
                iconButton("arrow.uturn.backward", help: "Undo", disabled: !snapshot.canUndo) {
                    editor.undo()
                }
                iconButton("arrow.uturn.forward", help: "Redo", disabled: !snapshot.canRedo) {
                    editor.redo()
                }
            }
        }

        private func moveControls(disabled: Bool) -> some View {
            HStack(spacing: 6) {
                iconButton("arrow.left", help: "Move Left", disabled: disabled) {
                    editor.translateSelected(by: .init(-0.025, 0))
                }
                iconButton("arrow.right", help: "Move Right", disabled: disabled) {
                    editor.translateSelected(by: .init(0.025, 0))
                }
                iconButton("arrow.up", help: "Move Up", disabled: disabled) {
                    editor.translateSelected(by: .init(0, 0.025))
                }
                iconButton("arrow.down", help: "Move Down", disabled: disabled) {
                    editor.translateSelected(by: .init(0, -0.025))
                }
            }
        }

        private func coordinateControls(title: String, x: Binding<Double>, y: Binding<Double>, disabled: Bool) -> some View {
            HStack(spacing: 6) {
                Text(title)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .frame(width: 72, alignment: .leading)
                coordinateField("X", value: x, disabled: disabled)
                coordinateField("Y", value: y, disabled: disabled)
            }
        }

        private func coordinateField(_ title: String, value: Binding<Double>, disabled: Bool) -> some View {
            HStack(spacing: 3) {
                Text(title)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                TextField(title, value: value, format: .number.precision(.fractionLength(4)))
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .frame(width: 76)
                    .disabled(disabled)
            }
        }

        private func curveCoordinateBinding(axis: Int) -> Binding<Double> {
            Binding {
                guard let point = editor.selectedCurveHandlePosition() else {
                    return 0
                }
                return Double(axis == 0 ? point.x : point.y)
            } set: { value in
                editor.setSelectedCurveHandleCoordinate(value, axis: axis)
            }
        }

        private func pointCoordinateBinding(axis: Int) -> Binding<Double> {
            Binding {
                guard let point = editor.selectedPointPosition() else {
                    return 0
                }
                return Double(axis == 0 ? point.x : point.y)
            } set: { value in
                editor.setSelectedPointCoordinate(value, axis: axis)
            }
        }

        private func curveTitle(snapshot: EditorState.Snapshot) -> String {
            guard let selection = snapshot.selection else {
                return "-"
            }
            return "\(selection.curveIndex).\(handleTitle(selection.handle))"
        }

        private func pointTitle(snapshot: EditorState.Snapshot) -> String {
            guard let pointIndex = snapshot.selectedPointIndex else {
                return "-"
            }
            return "point.\(pointIndex)"
        }

        private func handleTitle(_ handle: EditorHandle) -> String {
            switch handle {
            case .start:
                "start"
            case .control0:
                "ctrl0"
            case .control1:
                "ctrl1"
            case .end:
                "end"
            }
        }

        private func iconButton(_ systemName: String, help: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Image(systemName: systemName)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(disabled)
            .help(help)
        }

    }

    @MainActor
    public static func editor(curves: [Bezier] = [.preview], points: [Point] = [], maximumCurveCount: Int = 256, maximumPointCount: Int = 256, style: Style = .editorDefault, pointStyle: Point.Style = .editorDefault) -> some View {
        Editor(curves: curves, points: points, maximumCurveCount: maximumCurveCount, maximumPointCount: maximumPointCount, style: style, pointStyle: pointStyle)
    }
}

extension Bezier {
    @usableFromInline
    struct EditorArtwork: Artwork {
        @usableFromInline let maximumCurveCount: Int
        @usableFromInline let maximumPointCount: Int
        @usableFromInline let style: Style
        @usableFromInline let pointStyle: Point.Style
        @usableFromInline let renderingSnapshot: @Sendable () -> EditorState.Snapshot
        @usableFromInline let receiveInput: @Sendable (SIMD2<Float64>, EditorState.Input) -> Void

        @MainActor
        @usableFromInline
        init(editor: EditorState, style: Style, pointStyle: Point.Style) {
            maximumCurveCount = editor.maximumCurveCount
            maximumPointCount = editor.maximumPointCount
            self.style = style
            self.pointStyle = pointStyle
            renderingSnapshot = { [editor] in
                editor.renderingSnapshot()
            }
            receiveInput = { [editor] point, input in
                Task { @MainActor in
                    editor.receive(point: point, input: input)
                }
            }
        }

        public func callAsFunction(as format: Format, on queue: any MTL4CommandQueue, with events: some Publisher<(SIMD2<Float64>, any Gesture), Never>) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
            let device = queue.device
            let compiler = try device.makeCompiler(descriptor: .init())
            let library = try device.makeDefaultLibrary(bundle: .module)

            let curvePipeline = try Self.pipeline(named: "bezierEditorCurveMesh", fragment: "bezierEditorFragment", format: format.output, compiler: compiler, library: library)
            let controlPipeline = try Self.pipeline(named: "bezierEditorControlMesh", fragment: "bezierEditorFragment", format: format.output, compiler: compiler, library: library)
            let handlePipeline = try Self.pipeline(named: "bezierEditorHandleMesh", fragment: "bezierEditorFragment", format: format.output, compiler: compiler, library: library)
            let pointPipeline = try Self.pipeline(named: "pointEditorMesh", fragment: "pointEditorFragment", format: format.output, compiler: compiler, library: library)

            let maximumCurveCount = max(1, maximumCurveCount)
            let maximumPointCount = max(1, maximumPointCount)
            let curveBuffer = device.makeBuffer(length: MemoryLayout<EditorCurveUniform>.stride * maximumCurveCount, options: .storageModeShared).unsafelyUnwrapped
            let pointBuffer = device.makeBuffer(length: MemoryLayout<Point.EditorUniform>.stride * maximumPointCount, options: .storageModeShared).unsafelyUnwrapped
            let sceneBuffer = device.makeBuffer(length: MemoryLayout<EditorSceneUniform>.stride, options: .storageModeShared).unsafelyUnwrapped

            let tableDescriptor = MTL4ArgumentTableDescriptor()
            tableDescriptor.maxBufferBindCount = 3
            let table = try device.makeArgumentTable(descriptor: tableDescriptor)
            table.setAddress(curveBuffer.gpuAddress, index: 0)
            table.setAddress(sceneBuffer.gpuAddress, index: 1)
            table.setAddress(pointBuffer.gpuAddress, index: 2)

            let residency = try device.makeResidencySet(descriptor: .init())
            residency.addAllocations([curveBuffer, pointBuffer, sceneBuffer])
            residency.commit()
            queue.addResidencySet(residency)

            let subscription = events.sink { point, gesture in
                guard let input = Self.input(from: gesture) else {
                    return
                }
                receiveInput(point, input)
            }

            return { _, commandBuffer, target in
                let snapshot = renderingSnapshot()
                let curveCount = min(snapshot.curves.count, maximumCurveCount)
                let pointCount = min(snapshot.points.count, maximumPointCount)
                let viewportSize = SIMD2<Float32>(Float32(target.width), Float32(target.height))
                let selectedCurve = snapshot.selection.map { UInt32($0.curveIndex) } ?? UInt32.max
                let selectedHandle = snapshot.selection.map { $0.handle.rawValue } ?? UInt32.max
                let selectedPoint = snapshot.selectedPointIndex.map(UInt32.init) ?? UInt32.max
                let scene = EditorSceneUniform(viewportSize: viewportSize,
                                               curveCount: UInt32(curveCount),
                                               pointCount: UInt32(pointCount),
                                               selectedCurve: selectedCurve,
                                               selectedHandle: selectedHandle,
                                               selectedPoint: selectedPoint)
                sceneBuffer.contents().storeBytes(of: scene, as: EditorSceneUniform.self)

                if 0 < curveCount {
                    let uniforms = snapshot.curves.prefix(curveCount).map { EditorCurveUniform(bezier: $0, style: style) }
                    uniforms.withUnsafeBytes { bytes in
                        guard let baseAddress = bytes.baseAddress else {
                            return
                        }
                        curveBuffer.contents().copyMemory(from: baseAddress, byteCount: bytes.count)
                    }
                }

                if 0 < pointCount {
                    let uniforms = snapshot.points.prefix(pointCount).map { Point.EditorUniform(point: $0, style: pointStyle) }
                    uniforms.withUnsafeBytes { bytes in
                        guard let baseAddress = bytes.baseAddress else {
                            return
                        }
                        pointBuffer.contents().copyMemory(from: baseAddress, byteCount: bytes.count)
                    }
                }

                let descriptor = MTL4RenderPassDescriptor()
                descriptor.colorAttachments[0].texture = target
                descriptor.colorAttachments[0].clearColor = .init(red: 0.02, green: 0.02, blue: 0.025, alpha: 1)
                descriptor.colorAttachments[0].loadAction = .clear
                descriptor.colorAttachments[0].storeAction = .store

                guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
                    return
                }

                let objectThreads = MTLSize(width: 1, height: 1, depth: 1)
                let meshThreads = MTLSize(width: 64, height: 1, depth: 1)
                encoder.setArgumentTable(table, stages: [.mesh, .fragment])

                if 0 < curveCount {
                    let threadgroups = MTLSize(width: curveCount, height: 1, depth: 1)
                    encoder.setRenderPipelineState(controlPipeline)
                    encoder.drawMeshThreadgroups(threadgroupsPerGrid: threadgroups,
                                                 threadsPerObjectThreadgroup: objectThreads,
                                                 threadsPerMeshThreadgroup: meshThreads)
                    encoder.setRenderPipelineState(curvePipeline)
                    encoder.drawMeshThreadgroups(threadgroupsPerGrid: threadgroups,
                                                 threadsPerObjectThreadgroup: objectThreads,
                                                 threadsPerMeshThreadgroup: meshThreads)
                    encoder.setRenderPipelineState(handlePipeline)
                    encoder.drawMeshThreadgroups(threadgroupsPerGrid: threadgroups,
                                                 threadsPerObjectThreadgroup: objectThreads,
                                                 threadsPerMeshThreadgroup: meshThreads)
                }

                if 0 < pointCount {
                    encoder.setRenderPipelineState(pointPipeline)
                    encoder.drawMeshThreadgroups(threadgroupsPerGrid: .init(width: pointCount, height: 1, depth: 1),
                                                 threadsPerObjectThreadgroup: objectThreads,
                                                 threadsPerMeshThreadgroup: meshThreads)
                }

                encoder.endEncoding()
                withExtendedLifetime(subscription) {}
            }
        }

        private static func input(from gesture: any Gesture) -> EditorState.Input? {
            switch gesture {
            case let drag as ArtworkDragGesture:
                switch drag.phase {
                case .began:
                    .dragBegan
                case .changed:
                    .dragChanged
                case .ended:
                    .dragEnded
                case .cancelled:
                    .dragCancelled
                }
            case is DragGesture:
                .dragChanged
            case is TapGesture:
                .tap
            case is LongPressGesture:
                .longPress
            default:
                .none
            }
        }

        private static func pipeline(named meshName: String, fragment fragmentName: String, format: MTLPixelFormat, compiler: any MTL4Compiler, library: any MTLLibrary) throws -> any MTLRenderPipelineState {
            let descriptor = MTL4MeshRenderPipelineDescriptor()
            descriptor.colorAttachments[0].pixelFormat = format
            descriptor.colorAttachments[0].blendingState = .disabled
            descriptor.maxTotalThreadsPerMeshThreadgroup = 64
            descriptor.requiredThreadsPerMeshThreadgroup = .init(width: 64, height: 1, depth: 1)

            let mesh = MTL4LibraryFunctionDescriptor()
            mesh.library = library
            mesh.name = meshName
            descriptor.meshFunctionDescriptor = mesh

            let fragment = MTL4LibraryFunctionDescriptor()
            fragment.library = library
            fragment.name = fragmentName
            descriptor.fragmentFunctionDescriptor = fragment

            return try compiler.makeRenderPipelineState(descriptor: descriptor)
        }
    }
}

extension Bezier {
    @usableFromInline
    struct EditorCurveUniform {
        @usableFromInline var points01: SIMD4<Float32>
        @usableFromInline var points23: SIMD4<Float32>
        @usableFromInline var strokeColor: SIMD4<Float32>
        @usableFromInline var metrics: SIMD4<Float32>

        @usableFromInline
        init(bezier: Bezier, style: Style) {
            points01 = .init(Float32(bezier.start.x), Float32(bezier.start.y), Float32(bezier.control0.x), Float32(bezier.control0.y))
            points23 = .init(Float32(bezier.control1.x), Float32(bezier.control1.y), Float32(bezier.end.x), Float32(bezier.end.y))
            strokeColor = style.strokeColor
            metrics = .init(style.strokeWidth, 0, 0, 0)
        }
    }

    @usableFromInline
    struct EditorSceneUniform {
        @usableFromInline var metrics: SIMD4<Float32>
        @usableFromInline var selection: SIMD4<UInt32>
        @usableFromInline var points: SIMD4<UInt32>

        @usableFromInline
        init(viewportSize: SIMD2<Float32>, curveCount: UInt32, pointCount: UInt32, selectedCurve: UInt32, selectedHandle: UInt32, selectedPoint: UInt32) {
            metrics = .init(viewportSize.x, viewportSize.y, 7, 1)
            selection = .init(selectedCurve, selectedHandle, curveCount, 0)
            points = .init(selectedPoint, pointCount, 0, 0)
        }
    }
}

@usableFromInline
func clippedPoint(_ point: SIMD2<Float64>) -> SIMD2<Float64> {
    .init(min(max(point.x, 0), 1), min(max(point.y, 0), 1))
}

private func handlePosition(_ handle: Bezier.EditorHandle, in curve: Bezier) -> SIMD2<Float64> {
    switch handle {
    case .start:
        curve.start
    case .control0:
        curve.control0
    case .control1:
        curve.control1
    case .end:
        curve.end
    }
}

private func move(_ selection: Bezier.EditorSelection, to point: SIMD2<Float64>, in curves: inout [Bezier]) {
    guard curves.indices.contains(selection.curveIndex) else {
        return
    }

    switch selection.handle {
    case .start:
        curves[selection.curveIndex].start = point
    case .control0:
        curves[selection.curveIndex].control0 = point
    case .control1:
        curves[selection.curveIndex].control1 = point
    case .end:
        curves[selection.curveIndex].end = point
    }
}

private func translated(_ curve: Bezier, by offset: SIMD2<Float64>) -> Bezier {
    Bezier(start: clippedPoint(curve.start + offset),
           control0: clippedPoint(curve.control0 + offset),
           control1: clippedPoint(curve.control1 + offset),
           end: clippedPoint(curve.end + offset))
}

private func translated(_ point: Point, by offset: SIMD2<Float64>) -> Point {
    Point(clippedPoint(point.position + offset))
}

private func nearestPoint(to point: SIMD2<Float64>, in points: [Point], threshold: Float64 = 0.035) -> Int? {
    var result: Int?
    var bestDistance = threshold

    for index in points.indices {
        let distance = simd_distance(point, points[index].position)
        if distance < bestDistance {
            bestDistance = distance
            result = index
        }
    }

    return result
}

private func nearestHandle(to point: SIMD2<Float64>, in curves: [Bezier], threshold: Float64 = 0.035) -> Bezier.EditorSelection? {
    var result: Bezier.EditorSelection?
    var bestDistance = threshold

    for curveIndex in curves.indices {
        for handle in Bezier.EditorHandle.all {
            let distance = simd_distance(point, handlePosition(handle, in: curves[curveIndex]))
            if distance < bestDistance {
                bestDistance = distance
                result = .init(curveIndex: curveIndex, handle: handle)
            }
        }
    }

    return result
}

private func nearestHandle(on curveIndex: Int, to point: SIMD2<Float64>, in curves: [Bezier]) -> Bezier.EditorSelection {
    var result = Bezier.EditorSelection(curveIndex: curveIndex, handle: .start)
    var bestDistance = Float64.greatestFiniteMagnitude

    for handle in Bezier.EditorHandle.all {
        let distance = simd_distance(point, handlePosition(handle, in: curves[curveIndex]))
        if distance < bestDistance {
            bestDistance = distance
            result = .init(curveIndex: curveIndex, handle: handle)
        }
    }

    return result
}

private func nearestCurve(to point: SIMD2<Float64>, in curves: [Bezier], threshold: Float64) -> Int? {
    var result: Int?
    var bestDistance = threshold

    for index in curves.indices {
        for sample in 0...48 {
            let t = Float64(sample) / 48
            let distance = simd_distance(point, curves[index].point(at: t))
            if distance < bestDistance {
                bestDistance = distance
                result = index
            }
        }
    }

    return result
}
