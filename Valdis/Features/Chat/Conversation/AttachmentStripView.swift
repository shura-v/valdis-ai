import Foundation
import SwiftUI
#if os(macOS)
    import AppKit
#endif

struct AttachmentPreviewItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let url: URL
    let kind: AttachmentKind
}

struct AttachmentStripView: View {
    enum Layout: Equatable {
        case horizontal
        case wrapped
    }

    let items: [AttachmentPreviewItem]
    var layout: Layout = .horizontal
    var thumbnailSize: CGSize = CGSize(width: 128, height: 128)
    var spacing: CGFloat = 8
    var allowsRemoval: Bool = false
    var isRemovalEnabled: Bool = true
    var onRemove: (UUID) -> Void = { _ in }

    @State private var selectedPreviewItem: AttachmentPreviewSheetItem?

    var body: some View {
        content
            .sheet(item: $selectedPreviewItem) { item in
                AttachmentPreviewSheet(url: item.url)
            }
    }

    @ViewBuilder
    private var content: some View {
        switch layout {
        case .horizontal:
            ScrollView(.horizontal, showsIndicators: true) {
                HStack(spacing: spacing) {
                    itemsContent
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .wrapped:
            TrailingWrapLayout(spacing: spacing) {
                itemsContent
            }
        }
    }

    private var itemsContent: some View {
        ForEach(items) { item in
            ZStack(alignment: .topTrailing) {
                Button {
                    selectedPreviewItem = .init(id: item.id, url: item.url)
                } label: {
                    AttachmentThumbnailView(
                        url: item.url,
                        kind: item.kind,
                        size: thumbnailSize,
                        contentMode: .fill
                    )
                    .frame(width: thumbnailSize.width, height: thumbnailSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.primary.opacity(0.2), lineWidth: 0.5)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open attachment preview")
                .help("Open attachment preview")

                if allowsRemoval {
                    Button {
                        onRemove(item.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.55))
                            .padding(4)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(isRemovalEnabled == false)
                    .accessibilityLabel("Remove attachment")
                    .help("Remove attachment")
                }
            }
        }
    }
}

private struct TrailingWrapLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard subviews.isEmpty == false else { return .zero }
        let maxWidth = proposedMaxWidth(from: proposal)
        let rows = rowsLayout(subviews: subviews, maxWidth: maxWidth)
        let contentWidth = rows.map(\.width).max() ?? 0
        let contentHeight = rows.reduce(0) { partial, row in
            partial + row.height
        } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(
            width: proposal.width ?? contentWidth,
            height: contentHeight
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard subviews.isEmpty == false else { return }
        let rows = rowsLayout(subviews: subviews, maxWidth: bounds.width)
        var y = bounds.minY
        for row in rows {
            var x = bounds.maxX - row.width
            for index in row.indices {
                let subview = subviews[index]
                let size = subview.sizeThatFits(.unspecified)
                subview.place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: size.width, height: size.height)
                )
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func proposedMaxWidth(from proposal: ProposedViewSize) -> CGFloat {
        guard let width = proposal.width, width.isFinite, width > 0 else {
            return .greatestFiniteMagnitude
        }
        return width
    }

    private func rowsLayout(subviews: Subviews, maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var currentIndices: [Int] = []
        var currentWidth: CGFloat = 0
        var currentHeight: CGFloat = 0

        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let itemWidth = size.width
            let itemHeight = size.height
            let candidateWidth = currentIndices.isEmpty ? itemWidth : currentWidth + spacing + itemWidth

            if currentIndices.isEmpty == false, candidateWidth > maxWidth {
                rows.append(Row(indices: currentIndices, width: currentWidth, height: currentHeight))
                currentIndices = [index]
                currentWidth = itemWidth
                currentHeight = itemHeight
                continue
            }

            currentIndices.append(index)
            currentWidth = candidateWidth
            currentHeight = max(currentHeight, itemHeight)
        }

        if currentIndices.isEmpty == false {
            rows.append(Row(indices: currentIndices, width: currentWidth, height: currentHeight))
        }

        return rows
    }

    private struct Row {
        let indices: [Int]
        let width: CGFloat
        let height: CGFloat
    }
}

private struct AttachmentPreviewSheetItem: Identifiable {
    let id: UUID
    let url: URL
}

private struct AttachmentPreviewSheet: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            backgroundColor.ignoresSafeArea()
            VStack(spacing: 0) {
                #if os(macOS)
                    HStack {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.gray)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close preview")
                        .help("Close preview")

                        Spacer()

                        Button("Open in Preview") {
                            openInPreview()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                #endif

                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFit()
                    case .failure:
                        ContentUnavailableView("Failed to load image", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.gray)
                    default:
                        ProgressView()
                            .progressViewStyle(.circular)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(.white.opacity(0.14), lineWidth: 0.5)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            }
        }
        #if os(macOS)
            .frame(minWidth: 760, idealWidth: 980, minHeight: 560, idealHeight: 720)
        #endif
    }

    private var backgroundColor: Color {
        colorScheme == .dark ? .black : Color(white: 0.95)
    }

    #if os(macOS)
        private func openInPreview() {
            guard let previewAppURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview")
            else {
                NSWorkspace.shared.open(url)
                return
            }

            let configuration = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([url], withApplicationAt: previewAppURL, configuration: configuration)
        }
    #endif
}
