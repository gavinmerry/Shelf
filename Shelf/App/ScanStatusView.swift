import AppKit
import SwiftUI

/// Toolbar readout while a scan runs: what it is doing, how far, and a way out of it.
struct ScanToolbarStatus: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: ShelfMetrics.Spacing.m) {
            if model.scan.isRunning {
                ProgressView(value: model.scan.fractionComplete ?? 0)
                    .progressViewStyle(.linear)
                    .frame(width: 110)
                    .opacity(model.scan.fractionComplete == nil ? 0.4 : 1)

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: ShelfMetrics.Spacing.xs) {
                        Text(model.scan.statusText)
                            .shelfFont(.small)
                            .foregroundStyle(ShelfColor.text2)
                        if let percent = model.scan.percentText {
                            Text(percent)
                                .shelfFont(.small)
                                .monospacedDigit()
                                .foregroundStyle(ShelfColor.muted)
                        }
                    }
                    if let detail = model.scan.detailText {
                        Text(detail)
                            .shelfFont(.microLabel)
                            .foregroundStyle(ShelfColor.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(minWidth: 150, alignment: .leading)

                Button("Stop", action: model.cancelScan)
                    .buttonStyle(.shelf(.secondary, height: ShelfMetrics.Height.tinyButton))
            } else if model.scan.updatingProjectCount > 0 {
                ProgressView()
                    .controlSize(.small)
                Text(model.scan.statusText)
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
            } else {
                Button(action: model.rescan) {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.shelf(.secondary))
                .disabled(!model.canScan)
                .help(model.canScan
                    ? "Read every library folder again"
                    : "Add a library folder first")
            }
        }
        .animation(.default, value: model.scan.isRunning)
    }
}

/// A hairline progress line under the toolbar. The mockup has no progress UI, but a cold scan
/// is 211 folders and 593 sets, so the window has to show that it is working.
struct ScanProgressBar: View {
    let scan: ScanState

    var body: some View {
        if scan.isRunning {
            ProgressView(value: scan.fractionComplete ?? 0)
                .progressViewStyle(.linear)
                .tint(ShelfColor.accent)
                .frame(height: 2)
                .opacity(scan.fractionComplete == nil ? 0.5 : 1)
                .transition(.opacity)
        }
    }
}

/// Indexing problems, surfaced instead of swallowed. A badge appears only when there is
/// something to say.
struct IndexingFailuresButton: View {
    @Environment(AppModel.self) private var model
    @State private var isShowingPopover = false

    var body: some View {
        if !model.failures.isEmpty {
            Button {
                isShowingPopover = true
            } label: {
                Label("\(model.failures.count)", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(ShelfColor.danger.foreground)
            }
            .buttonStyle(.shelf(.secondary))
            .help("Some files could not be read")
            .popover(isPresented: $isShowingPopover, arrowEdge: .bottom) {
                IndexingFailuresList(
                    failures: model.failures,
                    onDismiss: {
                        isShowingPopover = false
                        model.dismissFailures()
                    })
            }
        }
    }
}

struct IndexingFailuresList: View {
    let failures: [LibraryIndexFailure]
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.l) {
            ShelfSectionHeader(
                "Could not be read",
                subtitle: "The rest of the library was indexed normally.")

            ScrollView {
                VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.m) {
                    ForEach(failures) { failure in
                        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.xs) {
                            Text(failure.displayName)
                                .shelfFont(.bodyEmphasis)
                            Text(failure.message)
                                .shelfFont(.small)
                                .foregroundStyle(ShelfColor.muted)
                                .fixedSize(horizontal: false, vertical: true)
                            if let path = failure.path {
                                ShelfPathLabel(path)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(ShelfMetrics.Padding.inset)
                        .shelfSurface(.inset)
                    }
                }
            }
            .frame(maxHeight: 280)

            HStack {
                Button("Copy details", action: copyDetails)
                    .buttonStyle(.shelf(.secondary, height: ShelfMetrics.Height.tinyButton))
                Spacer()
                Button("Dismiss", action: onDismiss)
                    .buttonStyle(.shelf(.primary, height: ShelfMetrics.Height.tinyButton))
            }
        }
        .padding(ShelfMetrics.Padding.panel)
        .frame(width: 420)
        .background(ShelfColor.surface)
    }

    private func copyDetails() {
        let text = failures
            .map { [$0.path, $0.message].compactMap { $0 }.joined(separator: ": ") }
            .joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
