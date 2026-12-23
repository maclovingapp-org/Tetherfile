import AppKit
import SwiftUI
import TetherfileCore

/// The transfer queue, in the inspector beside the files: where from, where to, how far, how fast.
struct TransfersInspector: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let queue = model.queue
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Transfers")
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(summary(queue))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Menu {
                    Button("Pause All") { queue.pauseAll() }
                        .disabled(!queue.items.contains(where: \.canPause))
                    Button("Resume All") { queue.resumeAll() }
                        .disabled(!queue.items.contains(where: \.canResume))
                    Divider()
                    Button("Clear Finished") { queue.clearFinished() }
                        .disabled(!queue.items.contains { $0.state.isFinished })
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 15))
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Pause, resume or clear transfers")
                .accessibilityLabel("Transfer actions")
                Button {
                    model.showTransfers = false
                } label: {
                    Image(systemName: Glyph.close.symbolName)
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .help("Hide transfers (⌥⌘T)")
                .accessibilityLabel("Hide transfers")
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(queue.items) { item in
                        TransferRow(item: item)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
    }

    private func summary(_ queue: TransferQueue) -> String {
        let active = queue.items.filter { $0.state.isActive }
        let waiting = queue.items.filter { $0.state == .queued }.count
        var parts: [String] = []
        if !active.isEmpty {
            let speed = active.reduce(0) { $0 + $1.bytesPerSecond }
            parts.append("\(ByteFormat.count(active.count, "copying", "copying")) at \(ByteFormat.speed(speed))")
        }
        if waiting > 0 { parts.append("\(waiting.formatted()) waiting") }
        if parts.isEmpty { parts.append(ByteFormat.count(queue.items.count, "transfer")) }
        return parts.joined(separator: ", ")
    }
}

/// One transfer: direction, name and route, progress or the outcome, and its actions.
struct TransferRow: View {
    @Environment(AppModel.self) private var model
    let item: TransferItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                GlyphView(item.direction == .toMac ? .toMac : .toPhone, size: 16, color: iconColor)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    route
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                badge
            }
            if item.state == .needsDecision, let conflict = item.conflict {
                ConflictQuestion(item: item, conflict: conflict)
            } else {
                if showsProgress {
                    ProgressView(value: item.state == .preparing && item.totalBytes == 0 ? nil : item.fractionDone)
                        .progressViewStyle(.linear)
                        .tint(item.state == .paused ? Palette.warning : Palette.accent)
                        .accessibilityLabel("Progress")
                }
                HStack(spacing: 6) {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(item.state.isFailure ? AnyShapeStyle(Palette.danger) : AnyShapeStyle(.secondary))
                        .monospacedDigit()
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    actions
                }
            }
        }
        .padding(10)
        .background(Palette.container, in: RoundedRectangle(cornerRadius: Metrics.innerRadius(outer: Metrics.inspectorRadius, inset: 8), style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(item.title), \(item.direction == .toMac ? "to the Mac" : "to the phone"), \(stateText)")
    }

    private var route: some View {
        let from = item.direction == .toMac ? item.deviceName : "Mac"
        let to = item.direction == .toMac ? item.destinationLabel : "\(item.deviceName) › \(item.destinationLabel)"
        return Text("\(from) → \(to)")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private var showsProgress: Bool {
        item.totalBytes > 0 && (item.state.isActive || item.state == .paused || item.state == .queued) || item.state == .preparing
    }

    private var detail: String {
        switch item.state {
        case .queued: return "Waiting for the phone"
        case .preparing: return item.totalFiles > 0 ? "Listing \(ByteFormat.count(item.totalFiles, "file"))" : "Getting ready"
        case .running:
            var parts = ["\(ByteFormat.size(item.doneBytes)) of \(ByteFormat.size(item.totalBytes))"]
            if item.bytesPerSecond > 0 { parts.append(ByteFormat.speed(item.bytesPerSecond)) }
            if let seconds = item.secondsRemaining { parts.append(ByteFormat.remaining(seconds)) }
            if let name = item.currentFileName, item.totalFiles > 1 {
                return "\(item.doneFiles.formatted()) of \(ByteFormat.count(item.totalFiles, "file")), now \(name)"
            }
            return parts.joined(separator: ", ")
        case .paused: return item.summary ?? "Paused at \(ByteFormat.size(item.doneBytes)) of \(ByteFormat.size(item.totalBytes))"
        case .done: return item.summary ?? ByteFormat.size(item.totalBytes)
        case let .failed(message): return [message, item.summary].compactMap { $0 }.joined(separator: " ")
        case .cancelled: return item.summary ?? "Cancelled"
        case .needsDecision: return ""
        }
    }

    @ViewBuilder private var badge: some View {
        switch item.state {
        case .done: StatusBadge(text: "Done", tone: .ok)
        case .failed: StatusBadge(text: "Stopped", tone: .danger)
        case .cancelled: StatusBadge(text: "Cancelled")
        case .paused: StatusBadge(text: "Paused", tone: .warning)
        case .needsDecision: StatusBadge(text: "Needs you", tone: .warning)
        case .queued: StatusBadge(text: "Waiting")
        default: EmptyView()
        }
    }

    private var iconColor: Color {
        switch item.state {
        case .done: Palette.ok
        case .failed: Palette.danger
        case .paused, .needsDecision: Palette.warning
        case .cancelled, .queued: Palette.secondaryLabel
        default: Palette.accent
        }
    }

    @ViewBuilder private var actions: some View {
        let queue = model.queue
        HStack(spacing: 2) {
            if item.canResume {
                RowIconButton(glyph: .play, label: "Resume") { queue.resume(item) }
            } else if item.canPause, item.state != .needsDecision {
                RowIconButton(glyph: .pause, label: "Pause") { queue.pause(item) }
            }
            if item.canRetry {
                RowIconButton(glyph: .retry, label: "Retry") { queue.retry(item) }
            }
            if item.state == .done, let url = item.resultURL, item.direction == .toMac {
                RowIconButton(glyph: .reveal, label: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            if item.canCancel {
                RowIconButton(glyph: .close, label: "Cancel") { queue.cancel(item) }
            } else {
                RowIconButton(glyph: .close, label: "Remove from list") { queue.remove(item) }
            }
        }
    }

    private var stateText: String {
        switch item.state {
        case .queued: "waiting"
        case .preparing: "getting ready"
        case .running: "\(Int(item.fractionDone * 100)) percent, \(item.secondsRemaining.map { ByteFormat.remaining($0) } ?? "")"
        case .paused: "paused"
        case .needsDecision: "needs a decision"
        case .done: "done"
        case let .failed(message): "stopped: \(message)"
        case .cancelled: "cancelled"
        }
    }
}

/// A small borderless icon button for a row action, with tooltip and VoiceOver label.
struct RowIconButton: View {
    let glyph: Glyph
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: glyph.symbolName)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
    }
}

extension TransferItem.State {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}

/// "“Note 0001.txt” is already in Notes archive." with Replace, Keep Both, Skip and "For all".
struct ConflictQuestion: View {
    @Environment(AppModel.self) private var model
    let item: TransferItem
    let conflict: TransferConflict
    @State private var applyToAll = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("“\(conflict.name)” is already in \(conflict.place).")
                .font(.subheadline)
                .lineLimit(2)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Button("Replace") { model.queue.resolve(item, with: .replace, applyToAll: applyToAll) }
                Button("Skip") { model.queue.resolve(item, with: .skip, applyToAll: applyToAll) }
                Button("Keep Both") { model.queue.resolve(item, with: .keepBoth, applyToAll: applyToAll) }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
            if item.totalFiles > 1 {
                Toggle("Do this for every name clash in this copy", isOn: $applyToAll)
                    .toggleStyle(.checkbox)
                    .font(.subheadline)
            }
        }
    }
}
