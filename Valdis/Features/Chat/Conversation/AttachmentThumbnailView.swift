@preconcurrency import QuickLookThumbnailing
import ImageIO
import SwiftUI

struct AttachmentThumbnailView: View {
    let url: URL
    let kind: AttachmentKind
    let size: CGSize
    var contentMode: ContentMode = .fill

    @Environment(\.displayScale) private var displayScale
    @State private var phase: Phase = .loading

    var body: some View {
        content
            .task(id: taskID) {
                await loadThumbnail()
            }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .success(let cgImage):
            Image(decorative: cgImage, scale: displayScale)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: contentMode)
                .clipped()
        case .failure:
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.secondary.opacity(0.14))
                Image(systemName: "doc")
                    .foregroundStyle(.secondary)
            }
        case .loading:
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.secondary.opacity(0.14))
        }
    }

    private var taskID: String {
        "\(url.path)|\(kind.rawValue)|\(Int(size.width))x\(Int(size.height))|\(displayScale)"
    }

    private func loadThumbnail() async {
        await MainActor.run {
            phase = .loading
        }
        // For `.fill`, request a larger thumbnail to avoid visible softening after crop.
        let fillOversampleMultiplier: CGFloat = contentMode == .fill ? 2 : 1
        let maxPixelSize = max(size.width, size.height) * displayScale * fillOversampleMultiplier

        let primaryDownsampled: CGImage? = if kind == .image {
            await Task(priority: .userInitiated) {
                Self.downsampleImage(at: url, maxPixelSize: maxPixelSize)
            }.value
        } else {
            nil
        }
        if let downsampled = primaryDownsampled {
            guard Task.isCancelled == false else { return }
            await MainActor.run {
                phase = .success(downsampled)
            }
            return
        }

        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: size,
            scale: displayScale,
            representationTypes: .all
        )

        do {
            let representation = try await bestRepresentation(for: request)
            guard Task.isCancelled == false else { return }
            await MainActor.run {
                phase = .success(representation.cgImage)
            }
        } catch {
            let fallbackDownsampled: CGImage? = if kind == .image {
                await Task(priority: .userInitiated) {
                    Self.downsampleImage(at: url, maxPixelSize: maxPixelSize)
                }.value
            } else {
                nil
            }
            if let fallback = fallbackDownsampled {
                guard Task.isCancelled == false else { return }
                await MainActor.run {
                    phase = .success(fallback)
                }
                return
            }
            guard Task.isCancelled == false else { return }
            await MainActor.run {
                phase = .failure
            }
        }
    }

    private func bestRepresentation(
        for request: QLThumbnailGenerator.Request
    ) async throws -> QLThumbnailRepresentation {
        try await withCheckedThrowingContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, error in
                if let representation {
                    continuation.resume(returning: representation)
                } else {
                    continuation.resume(throwing: error ?? URLError(.cannotDecodeContentData))
                }
            }
        }
    }

    private enum Phase {
        case loading
        case success(CGImage)
        case failure
    }

    nonisolated private static func downsampleImage(at url: URL, maxPixelSize: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(maxPixelSize.rounded(.up)))
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
