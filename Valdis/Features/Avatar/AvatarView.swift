//
//  AvatarView.swift
//  Valdis
//
//  Created by super on 19.12.2025.
//

import Logging
import SwiftUI

#if SWIFTPM
    struct AvatarView: View {
        private let logger = Logger(label: "Avatar.AvatarView")

        init(
            gender: AvatarGender? = nil,
            avatarName: String? = nil,
            speakLevel: Float = 0,
            control: AvatarControl = AvatarControl(),
            lightIntensityMultiplier: Float = 1.5
        ) {
            _ = gender
            _ = avatarName
            _ = speakLevel
            _ = control
            _ = lightIntensityMultiplier
            logger.debug("AvatarView stub used (ValdisRealityContent unavailable)")
        }

        var body: some View {
            Color.clear
        }
    }
#else
    import RealityKit
    import ValdisRealityContent

    struct AvatarView: View {
        private let fallbackAvatarName: String
        private let logger: Logger
        private let speakLevel: Float
        private let lightIntensityMultiplier: Float
        @StateObject private var control: AvatarControl

        private enum Constants {
            /// Camera height along the avatar (0 = feet, 1 = top of head).
            /// This is where the camera is placed (eye level-ish).
            static let cameraHeightFactor: Float = 0.9

            /// Aim height along the avatar (0 = feet, 1 = top of head).
            /// Lower than the camera height so the head sits higher in frame while the avatar still "looks" at the camera position.
            #if os(iOS)
                static let aimHeightFactor: Float = 0.60
            #else
                static let aimHeightFactor: Float = 0.7
            #endif

            /// Small safety margin to avoid clipping while still filling the viewport height.
            static let framingMarginFactor: Float = 0.02
            /// Virtual camera field of view.
            static let cameraFovDegrees: Float = 42
            /// Extra distance multiplier so the avatar comfortably fits in frame (keep >= 1 to avoid clipping).
            #if os(iOS)
                static let cameraDistanceMultiplier: Float = 0.68
            #else
                static let cameraDistanceMultiplier: Float = 0.42
            #endif
            static let initialAnimation: AvatarAnimation = .idle

            /// Minimal: keep mouth slightly open (0...1). Works because idle export no longer writes blendshape channels.
            static let defaultMouthOpenWeight: Float = 0.05
            static let lightIntensity: Float = 1_000
            static let lightPosition: SIMD3<Float> = [0, 0.5, 2]
        }

        init(
            gender: AvatarGender? = nil,
            avatarName: String? = nil,
            speakLevel: Float = Constants.defaultMouthOpenWeight,
            control: AvatarControl = AvatarControl(),
            lightIntensityMultiplier: Float = 1.5
        ) {
            let logger = Logger(label: "Avatar.AvatarView")
            self.logger = logger
            self.fallbackAvatarName = AvatarControl.resolveAvatar(
                gender: gender,
                avatarName: avatarName,
                logger: logger
            )
            self.speakLevel = speakLevel
            self.lightIntensityMultiplier = lightIntensityMultiplier
            _control = StateObject(wrappedValue: control)
        }

        @State private var loadError: String?
        @State private var bundleEntries: [String] = []
        @State private var loadRetryNonce = 0
        @State private var isLoading = true

        var body: some View {
            let activeAvatarName = control.avatarName ?? fallbackAvatarName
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
                            let entity = try await Entity(
                                named: "\(activeAvatarName)/main",
                                in: valdisRealityContentBundle
                            )

                            let anchor = makeWorldAnchor(with: entity)
                            let root = entity.children.first(where: { $0.name == "root" }) ?? entity

                            await MainActor.run {
                                control.configure(with: root, profile: .default)
                                control.applyDefaults(for: activeAvatarName)
                                control.setSpeak(level: speakLevel)
                                control.playAnimation(Constants.initialAnimation)
                                isLoading = false
                            }

                            let light = makeDefaultDirectionalLight(relativeTo: anchor)
                            anchor.addChild(light)

                            let camera = makeVirtualCamera(for: entity, relativeTo: anchor)
                            anchor.addChild(camera)

                            content.add(anchor)
                        } catch is CancellationError {
                            logger.debug(
                                "Avatar load cancelled",
                                metadata: ["asset": "\(activeAvatarName)"]
                            )
                            await MainActor.run {
                                guard loadRetryNonce < 3 else { return }
                                loadRetryNonce += 1
                            }
                        } catch {
                            await MainActor.run {
                                logger.error(
                                    "Failed to load avatar entity",
                                    metadata: ["error": "\(error)", "asset": "\(activeAvatarName)"]
                                )
                                loadError = error.localizedDescription
                                isLoading = false
                            }
                        }
                    }
                }
            }
            .id("\(activeAvatarName)-\(loadRetryNonce)")
            .frame(maxHeight: .infinity)
            .overlay {
                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .onChange(of: activeAvatarName) { _, _ in
                loadError = nil
                bundleEntries = []
                loadRetryNonce = 0
                isLoading = true
            }
            .onChange(of: speakLevel) { _, newValue in
                control.setSpeak(level: newValue)
            }
        }

        // MARK: - RealityKit helpers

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
            light.light.intensity = Constants.lightIntensity * lightIntensityMultiplier
            light.position = Constants.lightPosition
            light.look(at: .zero, from: light.position, relativeTo: reference)
            return light
        }
    }

    #Preview {
        AvatarView(gender: .female)
    }
#endif
