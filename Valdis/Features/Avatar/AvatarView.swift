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
    let avatarName: String = "asian-dress"

    private enum Constants {
        /// Camera height along the avatar (0 = feet, 1 = top of head).
        /// This is where the camera is placed (eye level-ish).
        static let cameraHeightFactor: Float = 0.80

        /// Aim height along the avatar (0 = feet, 1 = top of head).
        /// Lower than the camera height so the head sits higher in frame while the avatar still "looks" at the camera position.
        static let aimHeightFactor: Float = 0.8

        /// Small safety margin to avoid clipping while still filling the viewport height.
        static let framingMarginFactor: Float = 0.02
        /// Virtual camera field of view.
        static let cameraFovDegrees: Float = 45
        /// Extra distance multiplier so the avatar comfortably fits in frame.
        static let cameraDistanceMultiplier: Float = 0.3
        static let initialAnimationName: String = "happy"

        /// Minimal: keep mouth slightly open (0...1). Works because idle export no longer writes blendshape channels.
        static let defaultMouthOpenWeight: Float = 1.0
        static let lightIntensity: Float = 1_000
        static let lightPosition: SIMD3<Float> = [0, 2, 2]
    }

    private let logger = Logger(label: "Avatar.AvatarView")

    @State private var loadError: String?
    @State private var bundleEntries: [String] = []

    var body: some View {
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
                        let entity = try await Entity(named: avatarName, in: valdisRealityContentBundle)

                        let anchor = makeWorldAnchor(with: entity)

                        playInitialAnimationIfPossible(on: entity)

                        let root = entity.children.first(where: { $0.name == "root" }) ?? entity

                        applyStaticMouthOpen(in: root, value: Constants.defaultMouthOpenWeight)

                        let light = makeDefaultDirectionalLight(relativeTo: anchor)
                        anchor.addChild(light)

                        let camera = makeVirtualCamera(for: entity, relativeTo: anchor)
                        anchor.addChild(camera)

                        content.add(anchor)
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
        .frame(maxHeight: .infinity)
    }

    // MARK: - RealityKit helpers

    private func playInitialAnimationIfPossible(on loadedRoot: Entity) {
        let sceneRoot = loadedRoot.children.first(where: { $0.name == "root" })

        guard let root = sceneRoot else { return }
        logger.info("Root animations", metadata: ["count": "\(root.availableAnimations.count)"])

        if let sceneAnim = root.availableAnimations.first(where: {
            $0.name == Constants.initialAnimationName
        }) {
            root.playAnimation(sceneAnim.repeat())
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

    // MARK: - Minimal mouth pose

    private func applyStaticMouthOpen(in root: Entity, value: Float) {
        let foundTargets = findAllBlendShapeTargetsAndNames(in: root, prefixes: ["mouthOpen"])

        if foundTargets.isEmpty {
            logger.warning("No mouthOpen* blendshapes found in scene")
            return
        }

        logger.info(
            "Applying static mouthOpen* weights",
            metadata: ["count": "\(foundTargets.count)", "value": "\(value)"]
        )

        for found in foundTargets {
            setBlendShapeWeights(on: found.entity, names: found.weightNames, value: value)
        }
    }

    private func setBlendShapeWeights(on entity: ModelEntity, names: [String], value: Float) {
        guard let mc = entity.components[ModelComponent.self] else {
            logger.warning("Target has no ModelComponent", metadata: ["entity": "\(entity.name)"])
            return
        }

        let mapping = BlendShapeWeightsMapping(meshResource: mc.mesh)
        var component = BlendShapeWeightsComponent(weightsMapping: mapping)

        for i in component.weightSet.indices {
            let weightNames = component.weightSet[i].weightNames
            var weights = component.weightSet[i].weights

            for name in names {
                if let idx = weightNames.firstIndex(of: name) {
                    weights[idx] = value
                }
            }

            component.weightSet[i].weights = weights
        }

        entity.components.set(component)
    }

    // MARK: - Blendshape discovery

    private func findAllBlendShapeTargetsAndNames(
        in root: Entity,
        prefixes: [String]
    ) -> [(entity: ModelEntity, weightNames: [String])] {
        var result: [(entity: ModelEntity, weightNames: [String])] = []
        let loweredPrefixes = prefixes.map { $0.lowercased() }

        func visit(_ e: Entity) {
            if let me = e as? ModelEntity, let mc = me.components[ModelComponent.self] {
                let mapping = BlendShapeWeightsMapping(meshResource: mc.mesh)
                let component = BlendShapeWeightsComponent(weightsMapping: mapping)

                var names: [String] = []
                for set in component.weightSet {
                    for name in set.weightNames {
                        let lower = name.lowercased()
                        if loweredPrefixes.contains(where: { lower.hasPrefix($0) }) {
                            if !names.contains(name) {
                                names.append(name)
                            }
                        }
                    }
                }

                if !names.isEmpty {
                    result.append((me, names))
                }
            }

            for child in e.children {
                visit(child)
            }
        }

        visit(root)
        return result
    }
}

#Preview {
    AvatarView()
}
