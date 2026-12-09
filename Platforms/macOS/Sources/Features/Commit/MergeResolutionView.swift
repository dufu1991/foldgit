import AppKit
import FoldGitCore
import SwiftUI

struct MergeResolutionSheet: View {
    let directory: URL
    @Environment(\.dismiss) private var dismiss
    @State private var isBusy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            MergeResolutionContent(directory: directory, onFinished: { dismiss() }, onAborted: { dismiss() }, onBusyChanged: { isBusy = $0 })
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).disabled(isBusy)
            }
        }
        .padding(24).frame(width: 760).interactiveDismissDisabled(isBusy)
    }
}

struct MergeResolutionContent: View {
    let directory: URL
    let onFinished: () -> Void
    let onAborted: () -> Void
    let onBusyChanged: (Bool) -> Void
    @State private var model: MergeResolutionModel
    @State private var selectedPath: String?
    @State private var pendingResolution: FileResolutionRequest?
    @State private var showingAbort = false
    @State private var targetPreview = ""
    @State private var incomingPreview = ""
    @State private var workingTreeText = ""
    @State private var isWorkingTreeEditable = false
    @State private var resolutionMode = ConflictResolutionMode.inline
    @State private var conflictChoices: [Int: ConflictChoice] = [:]
    @State private var previewError: String?
    @State private var isLoadingPreview = false

    private enum ConflictResolutionMode: String, CaseIterable {
        case inline, editor, compare

        var title: LocalizedStringKey {
            switch self {
            case .inline: "Inline Resolver"
            case .editor: "Manual Editor"
            case .compare: "Compare Versions"
            }
        }
    }

    init(directory: URL, onFinished: @escaping () -> Void, onAborted: @escaping () -> Void,
         onBusyChanged: @escaping (Bool) -> Void = { _ in }) {
        self.directory = directory
        self.onFinished = onFinished
        self.onAborted = onAborted
        self.onBusyChanged = onBusyChanged
        _model = State(initialValue: MergeResolutionModel(directory: directory))
    }

    private var conflict: GitMergeConflict? { model.state?.conflicts.first { $0.path == selectedPath } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Resolve Merge", systemImage: "arrow.trianglehead.merge").font(.headline)
                Spacer()
                if model.isBusy { ProgressView().controlSize(.small) }
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                    .labelStyle(.iconOnly).disabled(model.isBusy)
            }
            Text(directory.path).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                .truncationMode(.middle).textSelection(.enabled)
            if model.state?.isMerging == true {
                if model.state?.conflicts.isEmpty == false {
                    Text("Choose a file to compare both versions. Edit it externally or keep one version, then continue the merge.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    List(selection: $selectedPath) {
                        ForEach(model.state?.conflicts ?? []) { item in
                            Label(item.path, systemImage: "exclamationmark.triangle")
                                .lineLimit(1).truncationMode(.middle).help(item.path).tag(item.path)
                        }
                    }
                    .listStyle(.inset).frame(height: 110).disabled(model.isBusy)
                    if let conflict {
                        if isWorkingTreeEditable {
                            Picker("Resolution View", selection: $resolutionMode) {
                                ForEach(ConflictResolutionMode.allCases, id: \.self) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                        }

                        if isWorkingTreeEditable && resolutionMode == .inline {
                            inlineConflictResolver(conflict)
                                .frame(height: 220)
                        } else if isWorkingTreeEditable && resolutionMode == .editor {
                            MultilineTextEditor(
                                text: $workingTreeText,
                                bordered: true,
                                accessibilityLabel: String(localized: "Resolved File Content")
                            )
                            .frame(height: 220)
                        } else {
                            HStack(alignment: .top, spacing: 12) {
                                preview(title: "Target Branch Version", text: targetPreview)
                                preview(title: "Incoming Branch Version", text: incomingPreview)
                            }
                            .frame(height: 220)
                        }
                        if isLoadingPreview { ProgressView().controlSize(.small) }
                        if let previewError { Text(previewError).font(.caption).foregroundStyle(.red).lineLimit(3) }
                        ViewThatFits(in: .horizontal) {
                            HStack { resolutionActions(conflict) }
                            VStack(alignment: .leading, spacing: 8) { resolutionActions(conflict) }
                        }
                        .disabled(model.isBusy)
                    }
                } else {
                    Label("All Conflicts Resolved", systemImage: "checkmark.circle").foregroundStyle(.green)
                    if model.state?.hasUnstagedChanges == true {
                        Text("Stage remaining changes in Git View before continuing.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Continue to create the merge commit, including when the resolved result has no file changes.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack {
                    Button("Abort Merge", role: .destructive) { showingAbort = true }
                    Spacer()
                    Button("Continue Merge") {
                        Task { if await model.continueMerge() { onFinished() } }
                    }
                    .buttonStyle(.borderedProminent).disabled(model.state?.canContinue != true || model.isBusy)
                }
                .disabled(model.isBusy)
            } else if model.state != nil {
                Label("No Merge in Progress", systemImage: "checkmark.circle")
                Button("Return to Workflow", action: onFinished)
            }
            if let error = model.errorMessage {
                Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { await model.refresh() }
        .onChange(of: model.isBusy, initial: true) { onBusyChanged(model.isBusy) }
        .onDisappear { onBusyChanged(false) }
        .onChange(of: model.state?.conflicts, initial: true) {
            if !(model.state?.conflicts.contains { $0.path == selectedPath } ?? false) {
                selectedPath = model.state?.conflicts.first?.path
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refresh() }
        }
        .task(id: selectedPath) { await loadPreview() }
        .confirmationDialog("Replace File Resolution?", isPresented: Binding(
            get: { pendingResolution != nil }, set: { if !$0 { pendingResolution = nil } }
        ), presenting: pendingResolution) { request in
            Button("Apply Resolution", role: .destructive) {
                Task { await model.resolve(request.path, choosing: request.resolution) }
            }
        } message: { request in
            Text("This replaces your current edits for \(request.path) with the selected version, or deletes the file if that version removed it.")
        }
        .confirmationDialog("Abort Merge?", isPresented: $showingAbort) {
            Button("Abort Merge", role: .destructive) {
                Task { if await model.abort() { onAborted() } }
            }
        } message: {
            Text("Git will return this worktree to its pre-merge state. Conflict-resolution edits will be discarded. Source branch commits are kept.")
        }
    }

    @ViewBuilder
    private func resolutionActions(_ conflict: GitMergeConflict) -> some View {
        Button("Open File", systemImage: "arrow.up.forward.app") {
            let file = directory.appendingPathComponent(conflict.path)
            if let failure = FileOpening.open(file, using: NSWorkspace.shared.open) {
                model.errorMessage = failure.localizedDescription
            }
        }
        if isWorkingTreeEditable {
            let hasMarkers = ConflictMarkerParser.hasConflicts(workingTreeText)
            Button("Save & Mark Resolved", systemImage: "checkmark.circle.fill") {
                saveAndResolve(conflict.path)
            }
            .buttonStyle(.borderedProminent)
            .disabled(hasMarkers)
        } else {
            Button("Mark Resolved", systemImage: "checkmark") {
                Task { await model.resolve(conflict.path, choosing: .edited) }
            }
        }
        Menu("Keep Version") {
            Button("Use Target Version") { pendingResolution = FileResolutionRequest(path: conflict.path, resolution: .target) }
            Button("Use Incoming Version") { pendingResolution = FileResolutionRequest(path: conflict.path, resolution: .incoming) }
            Divider()
            Button("Delete File", role: .destructive) { pendingResolution = FileResolutionRequest(path: conflict.path, resolution: .delete) }
        }
    }

    @ViewBuilder
    private func inlineConflictResolver(_ conflict: GitMergeConflict) -> some View {
        let segments = ConflictMarkerParser.parse(workingTreeText)
        let unresolvedCount = segments.filter {
            if case .conflict = $0 { return true }
            return false
        }.count
        VStack(alignment: .leading, spacing: 6) {
            if unresolvedCount > 0 {
                Text("\(unresolvedCount) Unresolved Conflicts")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                Label("No conflict markers remain. Save & Mark Resolved to stage.", systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(segments) { segment in
                        switch segment {
                        case let .common(_, text):
                            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text(verbatim: text)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(6)
                                    .background(Color(nsColor: .textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                            }
                        case let .conflict(id, oursLabel, ours, _, theirsLabel, theirs):
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Text("Conflict Block")
                                        .font(.caption)
                                        .fontWeight(.semibold)
                                    Spacer()
                                    Button("Accept Target") { applyChoice(.ours, id: id, in: segments) }
                                    Button("Accept Incoming") { applyChoice(.theirs, id: id, in: segments) }
                                    Button("Accept Both") { applyChoice(.both, id: id, in: segments) }
                                }
                                .controlSize(.small)
                                .buttonStyle(.bordered)

                                HStack(alignment: .top, spacing: 8) {
                                    conflictBlockPreview(
                                        title: oursLabel.isEmpty ? String(localized: "Target") : oursLabel,
                                        text: ours,
                                        tint: Color(nsColor: .systemBlue).opacity(0.1)
                                    )
                                    conflictBlockPreview(
                                        title: theirsLabel.isEmpty ? String(localized: "Incoming") : theirsLabel,
                                        text: theirs,
                                        tint: Color(nsColor: .systemGreen).opacity(0.1)
                                    )
                                }
                            }
                            .padding(8)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                            .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color.orange.opacity(0.4)) }
                        }
                    }
                }
            }
        }
    }

    private func conflictBlockPreview(title: String, text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(verbatim: text.isEmpty ? " " : text)
                .font(.system(.caption, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
                .background(tint, in: RoundedRectangle(cornerRadius: 4))
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func applyChoice(_ choice: ConflictChoice, id: Int, in segments: [ConflictSegment]) {
        conflictChoices[id] = choice
        workingTreeText = ConflictMarkerParser.resolve(segments, choices: [id: choice])
    }

    private func saveAndResolve(_ path: String) {
        let file = directory.appendingPathComponent(path)
        do {
            try workingTreeText.write(to: file, atomically: true, encoding: .utf8)
            Task { await model.resolve(path, choosing: .edited) }
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }

    private func preview(title: LocalizedStringKey, text: String) -> some View {
        GroupBox(title) {
            ScrollView([.horizontal, .vertical]) {
                Text(verbatim: text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func loadPreview() async {
        guard let conflict else { return }
        let path = conflict.path
        isLoadingPreview = true
        targetPreview = ""
        incomingPreview = ""
        workingTreeText = ""
        isWorkingTreeEditable = false
        conflictChoices = [:]
        previewError = nil
        defer { isLoadingPreview = false }
        do {
            let target = try await readVersion(path: path, exists: conflict.targetExists, stage: 2)
            let incoming = try await readVersion(path: path, exists: conflict.incomingExists, stage: 3)
            let localFile = directory.appendingPathComponent(path)
            let localText = (try? Data(contentsOf: localFile)).flatMap { data -> String? in
                guard !data.contains(0) else { return nil }
                return String(data: data, encoding: .utf8)
            }
            guard !Task.isCancelled, selectedPath == path else { return }
            targetPreview = target
            incomingPreview = incoming
            if let localText {
                workingTreeText = localText
                isWorkingTreeEditable = true
                resolutionMode = ConflictMarkerParser.hasConflicts(localText) ? .inline : .compare
            } else {
                isWorkingTreeEditable = false
                resolutionMode = .compare
            }
        } catch {
            guard !Task.isCancelled else { return }
            previewError = OperationFailure("Load Conflict Preview", error).localizedDescription
        }
    }

    private func readVersion(path: String, exists: Bool, stage: Int) async throws -> String {
        guard exists else { return String(localized: "File Deleted in This Version") }
        guard let data = try await GitFileContent.read(at: directory, path: path, version: .blob(":\(stage):\(path)")) else { return "" }
        guard let text = String(data: data, encoding: .utf8), !data.contains(0) else { return String(localized: "Binary File — Open Externally") }
        return text.count > 32_000 ? String(text.prefix(32_000)) + "\n…" : text
    }
}

private struct FileResolutionRequest {
    let path: String
    let resolution: MergeResolution
}
