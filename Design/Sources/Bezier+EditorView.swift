//
//  Bezier+EditorView.swift
//  MUGE
//
//  Created by Kota on 5/28/26.
//

@preconcurrency import Artwork
import Foundation
@preconcurrency import Metal
import Signal
import SwiftUI
import Viewport
import simd

extension Bezier {
    public struct Editor: View {
        @State private var editor: EditorState
        @State private var splitCount = 2
        @Environment(\.undoManager) private var undoManager
        private let style: Style
        private let pointStyle: Point.Style

        public init(
            curves: [Bezier] = [.preview],
            points: [Point] = [],
            maximumCurveCount: Int = 256,
            maximumPointCount: Int = 256,
            style: Style = .editorDefault,
            pointStyle: Point.Style = .editorDefault
        ) {
            self.style = style
            self.pointStyle = pointStyle
            _editor = .init(wrappedValue: .init(
                curves: curves,
                points: points,
                maximumCurveCount: maximumCurveCount,
                maximumPointCount: maximumPointCount
            ))
        }

        public init(document: Document, style: Style = .editorDefault, pointStyle: Point.Style = .editorDefault) {
            self.style = style
            self.pointStyle = pointStyle
            _editor = .init(wrappedValue: .init(document: document))
        }

        public var body: some View {
            let snapshot = editor.snapshot()
            VStack(spacing: 0) {
                controls(snapshot: snapshot)
                Divider()
                canvas
            }
            .onAppear {
                editor.setUndoManager(undoManager)
            }
            .onChange(of: undoManager.map(ObjectIdentifier.init)) { _, _ in
                editor.setUndoManager(undoManager)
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

                coordinateControls(
                    title: curveTitle(snapshot: snapshot),
                    x: curveCoordinateBinding(axis: 0),
                    y: curveCoordinateBinding(axis: 1),
                    disabled: snapshot.selection == nil
                )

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

                coordinateControls(
                    title: pointTitle(snapshot: snapshot),
                    x: pointCoordinateBinding(axis: 0),
                    y: pointCoordinateBinding(axis: 1),
                    disabled: snapshot.selectedPointIndex == nil
                )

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
                Stepper("Segments", value: splitCountBinding, in: 2 ... 64)
                    .labelsHidden()
                    .frame(width: 48)
                    .accessibilityLabel("Segment Count")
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
                    .accessibilityLabel("\(title) Coordinate")
            }
        }

        private func curveCoordinateBinding(axis: Int) -> Binding<Double> {
            Binding {
                guard let point = editor.selectedCurveHandlePosition() else { return 0 }
                return Double(axis == 0 ? point.x : point.y)
            } set: { value in
                editor.setSelectedCurveHandleCoordinate(value, axis: axis)
            }
        }

        private func pointCoordinateBinding(axis: Int) -> Binding<Double> {
            Binding {
                guard let point = editor.selectedPointPosition() else { return 0 }
                return Double(axis == 0 ? point.x : point.y)
            } set: { value in
                editor.setSelectedPointCoordinate(value, axis: axis)
            }
        }

        private func curveTitle(snapshot: EditorState.Snapshot) -> String {
            guard let selection = snapshot.selection else { return "-" }
            return "\(selection.curveIndex).\(handleTitle(selection.handle))"
        }

        private func pointTitle(snapshot: EditorState.Snapshot) -> String {
            guard let pointIndex = snapshot.selectedPointIndex else { return "-" }
            return "point.\(pointIndex)"
        }

        private func handleTitle(_ handle: EditorHandle) -> String {
            switch handle {
            case .start: "start"
            case .control0: "ctrl0"
            case .control1: "ctrl1"
            case .end: "end"
            }
        }

        private func iconButton(_ systemName: String, help: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Image(systemName: systemName)
                    .frame(minWidth: 32, minHeight: 32)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(disabled)
            .help(help)
            .accessibilityLabel(help)
        }
    }

    @MainActor
    public static func editor(
        curves: [Bezier] = [.preview],
        points: [Point] = [],
        maximumCurveCount: Int = 256,
        maximumPointCount: Int = 256,
        style: Style = .editorDefault,
        pointStyle: Point.Style = .editorDefault
    ) -> some View {
        Editor(
            curves: curves,
            points: points,
            maximumCurveCount: maximumCurveCount,
            maximumPointCount: maximumPointCount,
            style: style,
            pointStyle: pointStyle
        )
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
        @usableFromInline let updateViewport: @Sendable (SIMD2<Float64>) -> Void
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
            updateViewport = { [editor] size in
                editor.updateViewportSize(size)
            }
            receiveInput = { [editor] point, input in
                Task { @MainActor in
                    editor.receive(point: point, input: input)
                }
            }
        }

        public func callAsFunction(
            as format: Format,
            on queue: any MTL4CommandQueue,
            using compiler: any MTL4Compiler,
            with events: some Signal<(SIMD2<Float64>, GestureEvent)>
        ) throws -> @Sendable (Cursor, any MTL4CommandBuffer, any MTLTexture) -> Void {
            let device = queue.device
            let slotCount = max(1, format.slot)
            let library = try device.makeDefaultLibrary(bundle: .module)

            let curvePipeline = try Self.pipeline(named: "bezierEditorCurveMesh", fragment: "bezierEditorFragment", format: format.output, compiler: compiler, library: library)
            let controlPipeline = try Self.pipeline(named: "bezierEditorControlMesh", fragment: "bezierEditorFragment", format: format.output, compiler: compiler, library: library)
            let handlePipeline = try Self.pipeline(named: "bezierEditorHandleMesh", fragment: "bezierEditorFragment", format: format.output, compiler: compiler, library: library)
            let pointPipeline = try Self.pipeline(named: "pointEditorMesh", fragment: "pointEditorFragment", format: format.output, compiler: compiler, library: library)

            let maxCurves = max(1, maximumCurveCount)
            let maxPoints = max(1, maximumPointCount)
            let curveSlotStride = Metal4Context.align256(MemoryLayout<EditorCurveUniform>.stride * maxCurves)
            let pointSlotStride = Metal4Context.align256(MemoryLayout<Point.EditorUniform>.stride * maxPoints)
            let sceneSlotStride = Metal4Context.align256(MemoryLayout<EditorSceneUniform>.stride)

            guard let curveBuffer = device.makeBuffer(length: curveSlotStride * slotCount, options: .storageModeShared),
                  let pointBuffer = device.makeBuffer(length: pointSlotStride * slotCount, options: .storageModeShared),
                  let sceneBuffer = device.makeBuffer(length: sceneSlotStride * slotCount, options: .storageModeShared) else {
                throw Bézier.Error.noBufferAllocated
            }

            var builtTables: [any MTL4ArgumentTable] = []
            builtTables.reserveCapacity(slotCount)
            for slot in 0..<slotCount {
                let tableDescriptor = MTL4ArgumentTableDescriptor()
                tableDescriptor.maxBufferBindCount = 3
                let table = try device.makeArgumentTable(descriptor: tableDescriptor)
                table.setAddress(curveBuffer.gpuAddress + UInt64(slot * curveSlotStride), index: 0)
                table.setAddress(sceneBuffer.gpuAddress + UInt64(slot * sceneSlotStride), index: 1)
                table.setAddress(pointBuffer.gpuAddress + UInt64(slot * pointSlotStride), index: 2)
                builtTables.append(table)
            }

            let residency = try device.makeResidencySet(descriptor: .init())
            residency.addAllocations([curveBuffer, pointBuffer, sceneBuffer])
            residency.commit()
            queue.addResidencySet(residency)

            let receive = receiveInput
            let subscription = events.sink { point, gesture in
                guard let input = Self.input(from: gesture) else { return }
                receive(point, input)
            }

            let snapshotFn = renderingSnapshot
            let viewportFn = updateViewport
            let curveStyle = style
            let ptStyle = pointStyle
            let curvePSO = curvePipeline
            let controlPSO = controlPipeline
            let handlePSO = handlePipeline
            let pointPSO = pointPipeline
            nonisolated(unsafe) let retainedCurveBuffer = curveBuffer
            nonisolated(unsafe) let retainedPointBuffer = pointBuffer
            nonisolated(unsafe) let retainedSceneBuffer = sceneBuffer
            nonisolated(unsafe) let retainedResidency = residency
            nonisolated(unsafe) let tables = builtTables

            return { [subscription] cursor, commandBuffer, target in
                _ = (subscription, retainedResidency)
                let slot = ((cursor.slot % slotCount) + slotCount) % slotCount
                viewportFn(SIMD2<Float64>(Float64(target.width), Float64(target.height)))

                let snapshot = snapshotFn()
                let curveCount = min(snapshot.curves.count, maxCurves)
                let pointCount = min(snapshot.points.count, maxPoints)
                let viewportSize = SIMD2<Float32>(Float32(target.width), Float32(target.height))
                let selectedCurve = snapshot.selection.map { UInt32($0.curveIndex) } ?? UInt32.max
                let selectedHandle = snapshot.selection.map { $0.handle.rawValue } ?? UInt32.max
                let selectedPoint = snapshot.selectedPointIndex.map(UInt32.init) ?? UInt32.max
                let scene = EditorSceneUniform(
                    viewportSize: viewportSize,
                    curveCount: UInt32(curveCount),
                    pointCount: UInt32(pointCount),
                    selectedCurve: selectedCurve,
                    selectedHandle: selectedHandle,
                    selectedPoint: selectedPoint
                )
                retainedSceneBuffer.contents().storeBytes(
                    of: scene,
                    toByteOffset: slot * sceneSlotStride,
                    as: EditorSceneUniform.self
                )

                if 0 < curveCount {
                    let uniforms = snapshot.curves.prefix(curveCount).map { EditorCurveUniform(bezier: $0, style: curveStyle) }
                    uniforms.withUnsafeBytes { bytes in
                        if let baseAddress = bytes.baseAddress {
                            retainedCurveBuffer.contents()
                                .advanced(by: slot * curveSlotStride)
                                .copyMemory(from: baseAddress, byteCount: bytes.count)
                        }
                    }
                }

                if 0 < pointCount {
                    let uniforms = snapshot.points.prefix(pointCount).map { Point.EditorUniform(point: $0, style: ptStyle) }
                    uniforms.withUnsafeBytes { bytes in
                        if let baseAddress = bytes.baseAddress {
                            retainedPointBuffer.contents()
                                .advanced(by: slot * pointSlotStride)
                                .copyMemory(from: baseAddress, byteCount: bytes.count)
                        }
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
                encoder.setArgumentTable(tables[slot], stages: [.mesh, .fragment])

                if 0 < curveCount {
                    let threadgroups = MTLSize(width: curveCount, height: 1, depth: 1)
                    encoder.setRenderPipelineState(controlPSO)
                    encoder.drawMeshThreadgroups(
                        threadgroupsPerGrid: threadgroups,
                        threadsPerObjectThreadgroup: objectThreads,
                        threadsPerMeshThreadgroup: meshThreads
                    )
                    encoder.setRenderPipelineState(curvePSO)
                    encoder.drawMeshThreadgroups(
                        threadgroupsPerGrid: threadgroups,
                        threadsPerObjectThreadgroup: objectThreads,
                        threadsPerMeshThreadgroup: meshThreads
                    )
                    encoder.setRenderPipelineState(handlePSO)
                    encoder.drawMeshThreadgroups(
                        threadgroupsPerGrid: threadgroups,
                        threadsPerObjectThreadgroup: objectThreads,
                        threadsPerMeshThreadgroup: meshThreads
                    )
                }

                if 0 < pointCount {
                    encoder.setRenderPipelineState(pointPSO)
                    encoder.drawMeshThreadgroups(
                        threadgroupsPerGrid: .init(width: pointCount, height: 1, depth: 1),
                        threadsPerObjectThreadgroup: objectThreads,
                        threadsPerMeshThreadgroup: meshThreads
                    )
                }

                encoder.endEncoding()
            }
        }

        private static func input(from gesture: GestureEvent) -> EditorState.Input? {
            switch gesture {
            case .drag(.began): .dragBegan
            case .drag(.changed): .dragChanged
            case .drag(.ended): .dragEnded
            case .drag(.cancelled): .dragCancelled
            case .tap: .tap
            case .longPress: .longPress
            default: .none
            }
        }

        private static func pipeline(
            named meshName: String,
            fragment fragmentName: String,
            format: MTLPixelFormat,
            compiler: any MTL4Compiler,
            library: any MTLLibrary
        ) throws -> any MTLRenderPipelineState {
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
