import DisplayCore
import SwiftUI

/// «Arrangement» tab (docs/phases/07 §7.4): the canvas draws scaled display
/// rectangles; all drag math — snapping, overlap push-out, projections — lives in
/// `ArrangementEditor` (DisplayCore, tested). Apply goes through the profile
/// applier, so the Keep/Revert confirmation is the shared one.
struct ArrangementTab: View {
    @Environment(AppModel.self) private var model
    /// nil = showing the live snapshot; dragging or editing sets the draft.
    @State private var draft: [CGDirectDisplayID: CGRect]?
    @State private var mainID: CGDirectDisplayID?
    @State private var dragging: [CGDirectDisplayID: CGPoint] = [:]  // CG origin at drag start
    @State private var statusText: String?
    @State private var showSaveSheet = false
    @State private var saveName = ""
    @State private var saveAutoApply = false
    @State private var applying = false

    private var displays: [DisplayState] {
        model.snapshot.displays.filter { $0.cablePresent != false }
    }

    /// Only non-slaves are movable; mirror slaves ride with their source.
    private var movable: [DisplayState] { displays.filter { $0.mirrorOf == nil } }

    private var frames: [CGDirectDisplayID: CGRect] {
        if let draft { return draft }
        return Dictionary(uniqueKeysWithValues: movable.map { ($0.id, $0.bounds) })
    }

    private var main: CGDirectDisplayID? {
        mainID ?? displays.first(where: { $0.isMain })?.id
    }

    private var isDirty: Bool {
        guard let draft, let mainID, let currentMain = displays.first(where: { $0.isMain })?.id
        else { return false }
        if mainID != currentMain { return true }
        return movable.contains { draft[$0.id] != $0.bounds }
    }

    var body: some View {
        VStack(spacing: 0) {
            canvas
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
                .padding([.horizontal, .top], 16)

            HStack(spacing: 10) {
                Button("Reset Arrangement") { reload() }
                Button("Save as Profile…") {
                    saveName = defaultName()
                    showSaveSheet = true
                }
                .disabled(!isDirty)
                Picker("Main display", selection: mainBinding) {
                    ForEach(movable) { display in
                        Text(model.displayName(for: display)).tag(Optional(display.id))
                    }
                }
                .fixedSize()
                Spacer()
                if let statusText {
                    Text(statusText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Button(applying
                       ? NSLocalizedString("Applying…", comment: "arrangement apply in flight")
                       : NSLocalizedString("Apply", comment: "arrangement tab")) {
                    applyArrangement()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!isDirty || applying)
            }
            .padding(16)
        }
        .onAppear { if draft == nil { reload() } }
        .sheet(isPresented: $showSaveSheet) { saveSheet }
    }

    private var canvas: some View {
        GeometryReader { proxy in
            let (scale, offset) = ArrangementEditor.projection(
                of: Array(frames.values), into: proxy.size)
            ZStack(alignment: .topLeading) {
                Color(NSColor.windowBackgroundColor)
                ForEach(displays) { display in
                    let rect = canvasRect(for: display.id, scale: scale, offset: offset,
                                          frames: frames)
                    DisplayBlock(display: display, rect: rect, isMain: display.id == main,
                                 movable: display.mirrorOf == nil)
                        .gesture(drag(for: display, scale: scale))
                }
            }
            .contentShape(Rectangle())
        }
    }

    private var mainBinding: Binding<CGDirectDisplayID?> {
        Binding(
            get: { main },
            set: { if let id = $0 { makeMain(id) } }
        )
    }

    // MARK: - Geometry

    private func canvasRect(for id: CGDirectDisplayID, scale: CGFloat, offset: CGSize,
                            frames: [CGDirectDisplayID: CGRect]) -> CGRect {
        var frame = frames[id]
        if frame == nil,
           let state = displays.first(where: { $0.id == id }),
           let sourceID = state.mirrorOf,
           let sourceFrame = frames[sourceID] {
            frame = sourceFrame  // a slave is drawn over its source
        }
        guard let frame else { return .zero }
        let origin = ArrangementEditor.toCanvas(frame.origin, scale: scale, offset: offset)
        return CGRect(origin: origin, size: CGSize(width: frame.width * scale,
                                                   height: frame.height * scale))
    }

    private func drag(for display: DisplayState, scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                guard display.mirrorOf == nil else { return }
                let current = frames[display.id] ?? display.bounds
                let startOrigin = dragging[display.id] ?? current.origin
                if dragging[display.id] == nil { dragging[display.id] = current.origin }
                let proposed = CGPoint(x: startOrigin.x + value.translation.width / scale,
                                       y: startOrigin.y + value.translation.height / scale)
                let others = frames.filter { $0.key != display.id }.values.map { $0 }
                let threshold = ArrangementEditor.snapThreshold / max(scale, 0.01)
                let snapped = ArrangementEditor.snapped(origin: proposed, size: current.size,
                                                        near: Array(others), threshold: threshold)
                var moved = CGRect(origin: snapped, size: current.size)
                moved = ArrangementEditor.pushedOut(dragged: moved, from: Array(others))
                var newDraft = frames
                newDraft[display.id] = moved
                draft = newDraft
            }
            .onEnded { _ in dragging[display.id] = nil }
    }

    // MARK: - Actions

    private func reload() {
        draft = nil
        mainID = nil
        statusText = nil
    }

    private func defaultName() -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        return String(format: NSLocalizedString("Arrangement %@", comment: "default name"),
                      formatter.string(from: .now))
    }

    private func applyArrangement() {
        guard let main, let draft else { return }
        applying = true
        statusText = nil
        Task {
            defer { applying = false }
            do {
                try await model.applyArrangement(name: NSLocalizedString("Arrangement",
                                                                         comment: "temp profile name"),
                                                 frames: draft, main: main)
                reload()
            } catch {
                statusText = String(describing: error)
            }
        }
    }

    private func makeMain(_ id: CGDirectDisplayID) {
        var newDraft = frames
        newDraft[id] = frames[id]
        mainID = id
        draft = newDraft
    }

    private var saveSheet: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Save Arrangement as Profile")
                .font(.headline)
            TextField("Name", text: $saveName)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            Toggle("Auto-apply this profile", isOn: $saveAutoApply)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { showSaveSheet = false }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saveName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private func save() {
        guard let main, let draft else { return }
        if model.saveArrangement(name: saveName.trimmingCharacters(in: .whitespaces),
                                 autoApply: saveAutoApply, frames: draft, main: main) {
            showSaveSheet = false
            statusText = NSLocalizedString("Saved", comment: "arrangement saved")
        } else {
            statusText = NSLocalizedString("Could not save the profile",
                                           comment: "arrangement save error")
        }
    }
}

/// One rectangle on the canvas with a menu-bar strip on the main display.
private struct DisplayBlock: View {
    @Environment(AppModel.self) private var model
    let display: DisplayState
    let rect: CGRect
    let isMain: Bool
    let movable: Bool

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(isMain ? Color.accentColor.opacity(0.28) : Color.accentColor.opacity(0.14))
                .frame(height: 5)
            ZStack {
                Rectangle()
                    .fill(isMain ? Color.accentColor.opacity(0.20) : Color.secondary.opacity(0.12))
                VStack(spacing: 3) {
                    Text(model.displayName(for: display))
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                    Text("\(Int(display.bounds.width)) × \(Int(display.bounds.height))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if !movable {
                        Text("Mirroring")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(.separator))
        }
        .frame(width: max(rect.width, 60), height: max(rect.height, 40))
        .offset(x: rect.minX, y: rect.minY)
        .help(movable
              ? NSLocalizedString("Drag to arrange", comment: "canvas tooltip")
              : NSLocalizedString("A mirror follows its source", comment: "canvas tooltip"))
    }
}
