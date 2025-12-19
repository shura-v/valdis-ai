//
//  AvatarView.swift
//  Valdis
//
//  Created by super on 19.12.2025.
//

import Logging
import RealityKit
import SwiftUI
import ValdisRealityContent

struct AvatarView: View {
    let avatarName: String

    private enum Constants {
        /// Camera height along the avatar (0 = feet, 1 = top of head).
        /// This is where the camera is placed (eye level-ish).
        static let cameraHeightFactor: Float = 0.80

        /// Aim height along the avatar (0 = feet, 1 = top of head).
        /// Lower than the camera height so the head sits higher in frame while the avatar still "looks" at the camera position.
        static let aimHeightFactor: Float = 0.5

        /// Small safety margin to avoid clipping while still filling the viewport height.
        static let framingMarginFactor: Float = 0.02
        /// Virtual camera field of view.
        static let cameraFovDegrees: Float = 45
        /// Extra distance multiplier so the avatar comfortably fits in frame.
        static let cameraDistanceMultiplier: Float = 1
        static let initialAnimationName: String = "happy"
        static let lightIntensity: Float = 1_000
        static let lightPosition: SIMD3<Float> = [0, 2, 2]
    }

    private let logger = Logger(label: "Avatar.AvatarView")

    @State private var loadError: String?
    @State private var bundleEntries: [String] = []

    var body: some View {
        VStack(spacing: 12) {
            Group {
                if let loadError {
                    Text(loadError)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    Divider()

                    Text(bundleEntries.joined(separator: ", "))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else {
                    RealityView { content in
                        do {
                            content.camera = .virtual
                            let root = try await loadAvatarEntity()
                            let anchor = makeWorldAnchor(with: root)

                            playInitialAnimationIfPossible(on: root)

                            let light = makeDefaultDirectionalLight(relativeTo: anchor)
                            anchor.addChild(light)

                            let camera = makeVirtualCamera(for: root, relativeTo: anchor)
                            anchor.addChild(camera)

                            content.add(anchor)
                            await MainActor.run {
                                logger.info("Avatar entity loaded", metadata: ["asset": "\(avatarName)"])
                            }
                        } catch {
                            await MainActor.run {
                                logger.error(
                                    "Failed to load avatar entity",
                                    metadata: ["error": "\(error)", "asset": "\(avatarName)"]
                                )
                                loadError = error.localizedDescription
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 360)
        }
        .padding()
        .onAppear {
            loadBundleInventoryIfNeeded()
        }
    }

    // MARK: - RealityKit helpers

    private func loadAvatarEntity() async throws -> Entity {
        // NOTE: Assets imported into Reality Composer Pro are compiled into a single
        // `ValdisRealityContent.reality` resource. You won't see individual .usdc files
        // in the bundle; load entities by name from the reality file instead.
        try await Entity(named: avatarName, in: valdisRealityContentBundle)
    }

    private func playInitialAnimationIfPossible(on avatarRoot: Entity) {
        guard let armature = avatarRoot.children.first(where: { $0.name == "Armature" })
            ?? avatarRoot.findEntity(named: "Armature")
        else {
            logger.warning("Armature not found; cannot play animation", metadata: ["asset": "\(avatarName)"])
            return
        }

        // Prefer animations attached to the armature.
        if let anim = armature.availableAnimations.first(where: { $0.name == Constants.initialAnimationName })
            ?? armature.availableAnimations.first
        {
            armature.playAnimation(anim.repeat())
        }
    }

    private func makeWorldAnchor(with root: Entity) -> AnchorEntity {
        let anchor = AnchorEntity(world: .zero)
        anchor.addChild(root)
        return anchor
    }

    private func makeVirtualCamera(for root: Entity, relativeTo reference: Entity) -> PerspectiveCamera {
        let camera = PerspectiveCamera()
        camera.camera.fieldOfViewInDegrees = Constants.cameraFovDegrees

        let bounds = root.visualBounds(relativeTo: reference)
        let minV = bounds.min
        let maxV = bounds.max
        let ext = bounds.extents

        let centerX = (minV.x + maxV.x) * 0.5
        let centerZ = (minV.z + maxV.z) * 0.5

        let cameraY = minV.y + ext.y * Constants.cameraHeightFactor
        let targetY = minV.y + ext.y * Constants.aimHeightFactor

        // Compute distance so the full avatar fits, accounting for the fact that we're aiming
        // below center (so the span to the top of the head is larger than the span to the feet).
        let fovRad = Constants.cameraFovDegrees * .pi / 180

        let above = Swift.max(maxV.y - targetY, 0.001)
        let below = Swift.max(targetY - minV.y, 0.001)

        // Fit the larger span (above or below the eye point) and add a tiny margin.
        let requiredHalfSpan = Swift.max(above, below) * (1 + Constants.framingMarginFactor)

        let baseDistance = requiredHalfSpan / tan(fovRad * 0.5)
        let distance = baseDistance * Constants.cameraDistanceMultiplier

        let target = SIMD3<Float>(centerX, targetY, centerZ)
        let from = SIMD3<Float>(centerX, cameraY, centerZ + distance)

        camera.look(at: target, from: from, relativeTo: reference)
        return camera
    }

    private func makeDefaultDirectionalLight(relativeTo reference: Entity) -> DirectionalLight {
        let light = DirectionalLight()
        light.light.intensity = Constants.lightIntensity
        light.position = Constants.lightPosition
        light.look(at: .zero, from: light.position, relativeTo: reference)
        return light
    }

    private func loadBundleInventoryIfNeeded() {
        let entries = bundleInventory()
        bundleEntries = entries

        logger.info(
            "Reality content bundle inventory loaded",
            metadata: [
                "count": "\(entries.count)",
                "entries": "\(entries.joined(separator: ", "))",
            ]
        )
    }

    private func bundleInventory() -> [String] {
        guard let rootURL = valdisRealityContentBundle.resourceURL else {
            return []
        }

        let rootPath = rootURL.path(percentEncoded: false)
        let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: nil
        )

        var entries: [String] = []
        while let url = enumerator?.nextObject() as? URL {
            let path = url.path(percentEncoded: false)
            guard path.hasPrefix(rootPath) else { continue }
            let relativePath = String(path.dropFirst(rootPath.count + 1))
            entries.append(relativePath)
        }

        return entries.sorted()
    }
}

#Preview {
    AvatarView(avatarName: "f asian nice dress animated")
}
