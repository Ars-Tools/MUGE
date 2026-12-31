//
//  Bezier+Editor.swift
//  MUGE
//
//  Created by Kota on 5/28/26.
//

import Foundation
import Observation
import Synchronization
import simd

extension Bezier {
    public final class Document: @unchecked Sendable {
        public let maximumCurveCount: Int
        public let maximumPointCount: Int

        private let curveStorage: Mutex<[Bezier]>
        private let pointStorage: Mutex<[Point]>

        public init(
            curves: [Bezier] = [.preview],
            points: [Point] = [],
            maximumCurveCount: Int = 256,
            maximumPointCount: Int = 256
        ) {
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
            curveStorage.withLock { $0 }
        }

        public func pointSnapshot() -> [Point] {
            pointStorage.withLock { $0 }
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
                guard curves.count < maximumCurveCount else { return false }
                curves.append(curve)
                return true
            }
        }

        @discardableResult
        public func append(_ point: Point) -> Bool {
            pointStorage.withLock { points in
                guard points.count < maximumPointCount else { return false }
                points.append(point)
                return true
            }
        }

        public func removeAll() {
            curveStorage.withLock { $0.removeAll() }
            pointStorage.withLock { $0.removeAll() }
        }
    }
}

extension Bezier {
    @Observable
    @MainActor
    public final class EditorState: @unchecked Sendable {
        public let document: Document
        public let maximumCurveCount: Int
        public let maximumPointCount: Int

        private weak var undoManager: UndoManager?
        private var state: State
        nonisolated private let renderState: Mutex<Snapshot>
        nonisolated private let viewportAspectScale: Mutex<SIMD2<Float64>>

        public init(document: Document) {
            self.document = document
            maximumCurveCount = document.maximumCurveCount
            maximumPointCount = document.maximumPointCount
            let curves = document.snapshot()
            let points = document.pointSnapshot()
            let state = State(curves: curves, points: points)
            self.state = state
            renderState = Mutex(Self.makeSnapshot(
                curves: state.curves,
                points: state.points,
                selection: state.selection,
                selectedPointIndex: state.selectedPointIndex,
                maximumCurveCount: document.maximumCurveCount,
                maximumPointCount: document.maximumPointCount,
                canUndo: false,
                canRedo: false
            ))
            viewportAspectScale = Mutex(SIMD2<Float64>(1.0, 1.0))
        }

        public convenience init(
            curves: [Bezier] = [.preview],
            points: [Point] = [],
            maximumCurveCount: Int = 256,
            maximumPointCount: Int = 256
        ) {
            self.init(document: .init(
                curves: curves,
                points: points,
                maximumCurveCount: maximumCurveCount,
                maximumPointCount: maximumPointCount
            ))
        }

        nonisolated func updateViewportSize(_ size: SIMD2<Float64>) {
            let w = max(1.0, size.x)
            let h = max(1.0, size.y)
            let ref = min(w, h)
            let scale = SIMD2<Float64>(w / ref, h / ref)
            viewportAspectScale.withLock { $0 = scale }
        }

        private var hitMetricScale: SIMD2<Float64> {
            viewportAspectScale.withLock { $0 }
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
                guard state.curves.count < maximumCurveCount else { return }
                recordUndo(in: &state)
                state.curves.append(curve)
                state.selection = .init(curveIndex: state.curves.count - 1, handle: .end)
                state.selectedPointIndex = .none
            }
        }

        public func append(_ point: Point) {
            write { state in
                guard state.points.count < maximumPointCount else { return }
                recordUndo(in: &state)
                state.points.append(point)
                state.selection = .none
                state.selectedPointIndex = state.points.count - 1
            }
        }

        public func addCurve(centeredAt point: SIMD2<Float64> = .init(0.5, 0.5)) {
            write { state in
                guard state.curves.count < maximumCurveCount else { return }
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
                guard pieces.count == count else { return }
                state.curves.replaceSubrange(index ... index, with: pieces)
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
            guard let index = selectedPointIndex(in: state) else { return .none }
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
                    guard state.points[index].position != point else { return }
                    recordUndo(in: &state)
                    state.points[index].position = point
                    state.selection = .none
                    state.selectedPointIndex = index
                }
            }
        }

        public func setSelectedCurveHandleCoordinate(_ value: Float64, axis: Int) {
            guard var point = selectedCurveHandlePosition() else { return }
            if axis == 0 { point.x = value } else { point.y = value }
            setSelectedHandlePosition(point)
        }

        public func setSelectedPointCoordinate(_ value: Float64, axis: Int) {
            guard var point = selectedPointPosition() else { return }
            if axis == 0 { point.x = value } else { point.y = value }
            setSelectedHandlePosition(point)
        }

        public func setSelectedHandleCoordinate(_ value: Float64, axis: Int) {
            guard var point = selectedHandlePosition() else { return }
            if axis == 0 { point.x = value } else { point.y = value }
            setSelectedHandlePosition(point)
        }

        public func removeAll() {
            write { state in
                guard !state.curves.isEmpty || !state.points.isEmpty else { return }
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
            write { state in commitPendingDrag(in: &state) }
            undoManager?.undo()
        }

        public func redo() {
            write { state in commitPendingDrag(in: &state) }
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
        Self.makeSnapshot(
            curves: state.curves,
            points: state.points,
            selection: state.selection,
            selectedPointIndex: state.selectedPointIndex,
            maximumCurveCount: maximumCurveCount,
            maximumPointCount: maximumPointCount,
            canUndo: undoManager?.canUndo ?? false,
            canRedo: undoManager?.canRedo ?? false
        )
    }

    nonisolated func renderingSnapshot() -> Snapshot {
        renderState.withLock { $0 }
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
        let metric = hitMetricScale
        write { state in
            let point = clippedPoint(point)
            if state.activeDrag == nil {
                beginDragIfNeeded(from: point, metric: metric, in: &state)
            }
            applyDrag(at: point, in: &state)
        }
    }

    @usableFromInline
    func dragChanged(from start: SIMD2<Float64>, to point: SIMD2<Float64>) {
        let metric = hitMetricScale
        write { state in
            beginDragIfNeeded(from: clippedPoint(start), metric: metric, in: &state)
            applyDrag(at: clippedPoint(point), in: &state)
        }
    }

    @usableFromInline
    func endDrag(at point: SIMD2<Float64>) {
        write { state in
            guard state.activeDrag != nil else { return }
            applyDrag(at: clippedPoint(point), in: &state)
            commitPendingDrag(in: &state)
        }
    }

    @usableFromInline
    func dragEnded(from start: SIMD2<Float64>, to point: SIMD2<Float64>) {
        let metric = hitMetricScale
        write { state in
            beginDragIfNeeded(from: clippedPoint(start), metric: metric, in: &state)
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

    private func beginDragIfNeeded(from point: SIMD2<Float64>, metric: SIMD2<Float64>, in state: inout State) {
        guard state.activeDrag == nil else { return }
        if let pointIndex = nearestPoint(to: point, in: state.points, metric: metric) {
            state.selection = .none
            state.selectedPointIndex = pointIndex
            state.activeDrag = .point(pointIndex)
        } else if let hit = nearestHandle(to: point, in: state.curves, metric: metric) {
            state.selection = hit
            state.selectedPointIndex = .none
            state.activeDrag = .handle(hit)
        } else if let curveIndex = nearestCurve(to: point, in: state.curves, threshold: 0.035, metric: metric) {
            state.selection = nearestHandle(on: curveIndex, to: point, in: state.curves, metric: metric)
            state.selectedPointIndex = .none
            state.activeDrag = .curve(curveIndex: curveIndex, origin: point)
        }
        if state.activeDrag != nil {
            state.dragBaseline = history(from: state)
        }
    }

    private func applyDrag(at point: SIMD2<Float64>, in state: inout State) {
        guard let activeDrag = state.activeDrag else { return }
        switch activeDrag {
        case .handle(let selection):
            move(selection, to: point, in: &state.curves)
            state.selection = selection
            state.selectedPointIndex = .none
        case .curve(let curveIndex, let origin):
            guard state.curves.indices.contains(curveIndex) else { return }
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
            guard state.points.indices.contains(pointIndex) else { return }
            state.points[pointIndex].position = clippedPoint(point)
            state.selection = .none
            state.selectedPointIndex = pointIndex
        }
    }

    @usableFromInline
    func tap(at point: SIMD2<Float64>) {
        let metric = hitMetricScale
        write { state in
            let point = clippedPoint(point)
            commitPendingDrag(in: &state)
            if let pointIndex = nearestPoint(to: point, in: state.points, metric: metric) {
                state.selection = .none
                state.selectedPointIndex = pointIndex
            } else if let hit = nearestHandle(to: point, in: state.curves, metric: metric) {
                state.selection = hit
                state.selectedPointIndex = .none
            } else if let curveIndex = nearestCurve(to: point, in: state.curves, threshold: 0.035, metric: metric) {
                state.selection = nearestHandle(on: curveIndex, to: point, in: state.curves, metric: metric)
                state.selectedPointIndex = .none
            } else {
                state.selection = .none
                state.selectedPointIndex = .none
            }
        }
    }

    private func deleteOrDeselect(at point: SIMD2<Float64>) {
        let metric = hitMetricScale
        write { state in
            let point = clippedPoint(point)
            commitPendingDrag(in: &state)
            if let pointIndex = nearestPoint(to: point, in: state.points, threshold: 0.045, metric: metric),
               state.points.indices.contains(pointIndex) {
                recordUndo(in: &state)
                removePoint(at: pointIndex, in: &state)
                return
            }

            let curveIndex = nearestHandle(to: point, in: state.curves, metric: metric)?.curveIndex
                ?? nearestCurve(to: point, in: state.curves, threshold: 0.045, metric: metric)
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
    }

    private func publishRenderSnapshot() {
        let snapshot = Self.makeSnapshot(
            curves: state.curves,
            points: state.points,
            selection: state.selection,
            selectedPointIndex: state.selectedPointIndex,
            maximumCurveCount: maximumCurveCount,
            maximumPointCount: maximumPointCount,
            canUndo: false,
            canRedo: false
        )
        renderState.withLock { $0 = snapshot }
    }

    private static func makeSnapshot(
        curves: [Bezier],
        points: [Point],
        selection: Bezier.EditorSelection?,
        selectedPointIndex: Int?,
        maximumCurveCount: Int,
        maximumPointCount: Int,
        canUndo: Bool,
        canRedo: Bool
    ) -> Snapshot {
        let curveSelected = selection.map { curves.indices.contains($0.curveIndex) } ?? false
        let pointSelected = selectedPointIndex.map { points.indices.contains($0) } ?? false
        return .init(
            curves: curves,
            points: points,
            selection: curveSelected ? selection : .none,
            selectedPointIndex: pointSelected ? selectedPointIndex : .none,
            canUndo: canUndo,
            canRedo: canRedo,
            canAdd: curves.count < maximumCurveCount,
            canAddPoint: points.count < maximumPointCount,
            canDelete: curveSelected || pointSelected,
            canDuplicate: (curveSelected && curves.count < maximumCurveCount) || (pointSelected && points.count < maximumPointCount),
            canTranslate: curveSelected || pointSelected
        )
    }

    private func defaultCurve(centeredAt point: SIMD2<Float64>) -> Bezier {
        let span = SIMD2<Float64>(0.18, 0)
        let lift = SIMD2<Float64>(0, 0.16)
        return Bezier(
            start: clippedPoint(point - span),
            control0: clippedPoint(point - span * 0.35 + lift),
            control1: clippedPoint(point + span * 0.35 - lift),
            end: clippedPoint(point + span)
        )
    }

    private func selectedCurveIndex(in state: State) -> Int? {
        guard let index = state.selection?.curveIndex, state.curves.indices.contains(index) else { return .none }
        return index
    }

    private func selectedPointIndex(in state: State) -> Int? {
        guard let index = state.selectedPointIndex, state.points.indices.contains(index) else { return .none }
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
        .init(
            curves: state.curves,
            points: state.points,
            selection: state.selection,
            selectedPointIndex: state.selectedPointIndex
        )
    }

    private func recordUndo(in state: inout State) {
        commitPendingDrag(in: &state)
        registerUndo(history(from: state))
    }

    @discardableResult
    private func commitPendingDrag(in state: inout State) -> Bool {
        guard state.activeDrag != nil || state.dragBaseline != nil else { return false }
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

@usableFromInline
func clippedPoint(_ point: SIMD2<Float64>) -> SIMD2<Float64> {
    .init(min(max(point.x, 0), 1), min(max(point.y, 0), 1))
}

@usableFromInline
func handlePosition(_ handle: Bezier.EditorHandle, in curve: Bezier) -> SIMD2<Float64> {
    switch handle {
    case .start: curve.start
    case .control0: curve.control0
    case .control1: curve.control1
    case .end: curve.end
    }
}

private func move(_ selection: Bezier.EditorSelection, to point: SIMD2<Float64>, in curves: inout [Bezier]) {
    guard curves.indices.contains(selection.curveIndex) else { return }
    switch selection.handle {
    case .start: curves[selection.curveIndex].start = point
    case .control0: curves[selection.curveIndex].control0 = point
    case .control1: curves[selection.curveIndex].control1 = point
    case .end: curves[selection.curveIndex].end = point
    }
}

private func translated(_ curve: Bezier, by offset: SIMD2<Float64>) -> Bezier {
    Bezier(
        start: clippedPoint(curve.start + offset),
        control0: clippedPoint(curve.control0 + offset),
        control1: clippedPoint(curve.control1 + offset),
        end: clippedPoint(curve.end + offset)
    )
}

private func translated(_ point: Point, by offset: SIMD2<Float64>) -> Point {
    Point(clippedPoint(point.position + offset))
}

private func aspectDistance(_ a: SIMD2<Float64>, _ b: SIMD2<Float64>, metric: SIMD2<Float64>) -> Float64 {
    simd_length((a - b) * metric)
}

private func nearestPoint(
    to point: SIMD2<Float64>,
    in points: [Point],
    threshold: Float64 = 0.035,
    metric: SIMD2<Float64>
) -> Int? {
    var result: Int?
    var bestDistance = threshold
    for index in points.indices {
        let distance = aspectDistance(point, points[index].position, metric: metric)
        if distance < bestDistance {
            bestDistance = distance
            result = index
        }
    }
    return result
}

private func nearestHandle(
    to point: SIMD2<Float64>,
    in curves: [Bezier],
    threshold: Float64 = 0.035,
    metric: SIMD2<Float64>
) -> Bezier.EditorSelection? {
    var result: Bezier.EditorSelection?
    var bestDistance = threshold
    for curveIndex in curves.indices {
        for handle in Bezier.EditorHandle.all {
            let distance = aspectDistance(point, handlePosition(handle, in: curves[curveIndex]), metric: metric)
            if distance < bestDistance {
                bestDistance = distance
                result = .init(curveIndex: curveIndex, handle: handle)
            }
        }
    }
    return result
}

private func nearestHandle(
    on curveIndex: Int,
    to point: SIMD2<Float64>,
    in curves: [Bezier],
    metric: SIMD2<Float64>
) -> Bezier.EditorSelection {
    var result = Bezier.EditorSelection(curveIndex: curveIndex, handle: .start)
    var bestDistance = Float64.greatestFiniteMagnitude
    for handle in Bezier.EditorHandle.all {
        let distance = aspectDistance(point, handlePosition(handle, in: curves[curveIndex]), metric: metric)
        if distance < bestDistance {
            bestDistance = distance
            result = .init(curveIndex: curveIndex, handle: handle)
        }
    }
    return result
}

private func nearestCurve(
    to point: SIMD2<Float64>,
    in curves: [Bezier],
    threshold: Float64,
    metric: SIMD2<Float64>
) -> Int? {
    var result: Int?
    var bestDistance = threshold
    for index in curves.indices {
        for sample in 0 ... 48 {
            let t = Float64(sample) / 48
            let distance = aspectDistance(point, curves[index].point(at: t), metric: metric)
            if distance < bestDistance {
                bestDistance = distance
                result = index
            }
        }
    }
    return result
}
