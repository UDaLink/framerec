import SwiftUI
import AppKit
import Observation
import FrameRecCore
import FrameRecEngine
import FrameRecDesignSystem

@Observable
public final class HistoryModel {
    public private(set) var artifacts: [RecordingArtifact] = []
    public private(set) var thumbnails: [UUID: CGImage] = [:]
    public private(set) var isRefreshing = false

    private let library: RecordingLibrary
    private let root: URL
    private let thumbnailLoader: (URL) async -> CGImage?
    private var loadedThumbnails: Set<UUID> = []

    public init(
        root: URL,
        library: RecordingLibrary = RecordingLibrary(),
        thumbnailLoader: @escaping (URL) async -> CGImage?
    ) {
        self.root = root
        self.library = library
        self.thumbnailLoader = thumbnailLoader
    }

    public func refresh() {
        isRefreshing = true
        artifacts = library.artifacts(in: root)
        isRefreshing = false
        loadMissingThumbnails()
    }

    public func delete(_ artifact: RecordingArtifact) {
        try? library.delete(artifact)
        artifacts.removeAll { $0.sessionID == artifact.sessionID }
        thumbnails[artifact.sessionID] = nil
    }

    private func loadMissingThumbnails() {
        for artifact in artifacts where !loadedThumbnails.contains(artifact.sessionID) {
            loadedThumbnails.insert(artifact.sessionID)
            Task { [weak self] in
                guard let self else { return }
                let image = await self.thumbnailLoader(artifact.shareableURL)
                if let image {
                    await MainActor.run { self.thumbnails[artifact.sessionID] = image }
                }
            }
        }
    }
}

public struct HistoryView: View {
    @Bindable private var model: HistoryModel
    private let onExportGIF: (RecordingArtifact) -> Void
    private let onCompose: (RecordingArtifact) -> Void

    public init(
        model: HistoryModel,
        onExportGIF: @escaping (RecordingArtifact) -> Void,
        onCompose: @escaping (RecordingArtifact) -> Void
    ) {
        self.model = model
        self.onExportGIF = onExportGIF
        self.onCompose = onCompose
    }

    public var body: some View {
        Group {
            if model.artifacts.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: Theme.Spacing.s) {
                        ForEach(model.artifacts, id: \.sessionID) { artifact in
                            RecordingRow(
                                artifact: artifact,
                                thumbnail: model.thumbnails[artifact.sessionID],
                                onReveal: { NSWorkspace.shared.activateFileViewerSelecting([artifact.shareableURL]) },
                                onOpen: { NSWorkspace.shared.open(artifact.shareableURL) },
                                onCopyPath: {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(artifact.shareableURL.path, forType: .string)
                                },
                                onCompose: { onCompose(artifact) },
                                onExportGIF: { onExportGIF(artifact) },
                                onDelete: { model.delete(artifact) }
                            )
                        }
                    }
                    .padding(Theme.Spacing.m)
                }
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .onAppear { model.refresh() }
    }

    private var emptyState: some View {
        VStack(spacing: Theme.Spacing.s) {
            Image(systemName: "rectangle.stack.badge.play")
                .font(.system(size: 38, weight: .thin))
                .foregroundStyle(Theme.tertiaryText)
            Text("No recordings yet")
                .font(Theme.Typography.title)
                .foregroundStyle(Theme.secondaryText)
            Text("Press ⌘⇧R to record your screen.")
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.tertiaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct RecordingRow: View {
    let artifact: RecordingArtifact
    let thumbnail: CGImage?
    let onReveal: () -> Void
    let onOpen: () -> Void
    let onCopyPath: () -> Void
    let onCompose: () -> Void
    let onExportGIF: () -> Void
    let onDelete: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.m) {
            thumbnailView
                .frame(width: 104, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous)
                        .strokeBorder(Theme.separator, lineWidth: 1)
                )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(artifact.rawVideoURL.lastPathComponent)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if artifact.composedVideoURL == nil, artifact.cursorTrackURL != nil {
                        StatusPill("raw", color: Theme.secondaryText)
                    }
                    if isRecovered {
                        StatusPill("recovered", color: Color.orange)
                    }
                }
                Text(metadataLine)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: Theme.Spacing.s)

            if isHovering {
                HStack(spacing: 4) {
                    iconButton("play.rectangle", help: "Open") { onOpen() }
                    iconButton("folder", help: "Reveal in Finder") { onReveal() }
                    iconButton("film", help: "Compose cursor") { onCompose() }
                    iconButton("square.grid.2x2", help: "Export GIF") { onExportGIF() }
                    iconButton("doc.on.doc", help: "Copy path") { onCopyPath() }
                    iconButton("trash", help: "Delete") { onDelete() }
                }
            }
        }
        .padding(Theme.Spacing.s)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous)
                .fill(isHovering ? Theme.elevated : Theme.elevated.opacity(0.55))
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture(count: 2) { onOpen() }
    }

    private var isRecovered: Bool {
        guard let manifest = try? SessionStore().read(from: artifact.manifestURL) else { return false }
        return manifest.status == .interrupted
    }

    private var metadataLine: String {
        var parts: [String] = []
        parts.append(artifact.duration.clockString)
        parts.append(ByteFormatting.string(artifact.byteSize))
        if artifact.pixelSize.width > 0 {
            parts.append(artifact.pixelSize.description)
        }
        parts.append(artifact.sourceSummary)
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var thumbnailView: some View {
        if let thumbnail {
            Image(decorative: thumbnail, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                Theme.elevated
                Image(systemName: "film")
                    .foregroundStyle(Theme.tertiaryText)
            }
        }
    }

    private func iconButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.secondaryText)
        .help(help)
    }
}
