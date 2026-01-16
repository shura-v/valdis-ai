import Combine
import Logging
import RealityKit
import Foundation


@MainActor
protocol AvatarControlling: AnyObject, Sendable {
    func configure(with root: Entity, transformTarget: Entity, profile: AvatarBlendProfile)
    func playAnimation(_ animation: AvatarAnimation)
    func setSpeak(level: Float)
    func setSmile(level: Float)
}

@MainActor
final class AvatarControl: ObservableObject, AvatarControlling, @unchecked Sendable {
    private struct BlendShapeTarget {
        let entity: ModelEntity
        let weightSetIndex: Int
        let weightIndex: Int
        let name: String
    }

    private let logger = Logger(label: "Avatar.Control")

    @Published private(set) var avatarName: String?

    private var root: Entity?
    private var transformTarget: Entity?
    private var profile: AvatarBlendProfile = .default
    private var speakLevel: Float = 0
    private var defaultSmileLevel: Float = Constants.defaultSmileLevel
    private var speakingSmileLevel: Float = Constants.speakingSmileLevel
    private var smileLevel: Float = Constants.defaultSmileLevel
    private var animations: [AvatarAnimation: LibraryAnimation] = [:]
    private var blendShapeTargets: [BlendShapeTarget] = []
    private var availableAnimations: [AnimationResource] = []
    private var didLogMissingTargets = false
    private var lastLoggedSpeakLevel: Float = -1

    func configure(with root: Entity, transformTarget: Entity, profile: AvatarBlendProfile = .default) {
        self.root = root
        self.transformTarget = transformTarget
        self.profile = profile
        availableAnimations = root.availableAnimations
        logger.info("Discovered animations", metadata: ["animations": "\(availableAnimations)"])

        blendShapeTargets = discoverBlendShapeTargets(in: root)
        applyBlendShapes()
    }

    func playAnimation(_ animation: AvatarAnimation) {
        guard let root else {
            logger.warning("playAnimation called before configure")
            return
        }

        guard let timeline = animations[animation] else {
            logger.warning(
                "Requested animation missing from defaults",
                metadata: ["animation": "\(animation.rawValue)"]
            )
            return
        }

        let resource = availableAnimations.first(where: { $0.name == timeline.clipName })
        guard let resource else {
            logger.warning(
                "Requested animation not found",
                metadata: [
                    "animation": "\(animation.rawValue)",
                    "clip": "\(timeline.clipName)",
                    "available": "\(availableAnimations.map { $0.name })"
                ]
            )
            return
        }

        applyBaseTransform(for: timeline)
        root.stopAllAnimations()
        root.playAnimation(resource.repeat())
    }

    func setSpeak(level: Float) {
        let clamped = clamp(level)
        let targetSmileLevel: Float = clamped == 0
            ? defaultSmileLevel
            : speakingSmileLevel
        if clamped == 0 {
            guard speakLevel != 0 else { return }
            speakLevel = 0
            smileLevel = targetSmileLevel
            applyBlendShapes()
            logSpeakLevelIfNeeded(input: clamped, smoothed: speakLevel)
            return
        }
        let smoothed = smooth(current: speakLevel, target: clamped, factor: Constants.speakSmoothingFactor)
        guard smoothed != speakLevel else { return }
        speakLevel = smoothed
        smileLevel = targetSmileLevel
        applyBlendShapes()
        logSpeakLevelIfNeeded(input: clamped, smoothed: smoothed)
    }

    func setSmile(level: Float) {
        let clamped = clamp(level)
        guard clamped != smileLevel else { return }
        smileLevel = clamped
        applyBlendShapes()
    }

    func setRandomAvatar(for gender: AvatarGender) {
        let name = Self.randomAvatar(for: gender, logger: logger)
        guard name.isEmpty == false else { return }
        guard name != avatarName else { return }
        avatarName = name
        applyDefaults(for: name)
    }

    func applyDefaults(for avatarName: String) {
        guard let defaults = Self.defaults(for: avatarName) else { return }
        defaultSmileLevel = defaults.smileIdle
        speakingSmileLevel = defaults.smileSpeaking
        animations = defaults.animations
        smileLevel = speakLevel == 0 ? defaultSmileLevel : speakingSmileLevel
        applyBlendShapes()
    }

    private func discoverBlendShapeTargets(in root: Entity) -> [BlendShapeTarget] {
        let neededNames = profile.targetedNames
        guard !neededNames.isEmpty else { return [] }

        var results: [BlendShapeTarget] = []

        func visit(_ entity: Entity) {
            if let modelEntity = entity as? ModelEntity, let modelComponent = modelEntity.components[ModelComponent.self] {
                let mapping = BlendShapeWeightsMapping(meshResource: modelComponent.mesh)
                let component = BlendShapeWeightsComponent(weightsMapping: mapping)

                for (setIndex, set) in component.weightSet.enumerated() {
                    for (weightIndex, name) in set.weightNames.enumerated() {
                        if neededNames.contains(name) {
                            results.append(
                                BlendShapeTarget(
                                    entity: modelEntity,
                                    weightSetIndex: setIndex,
                                    weightIndex: weightIndex,
                                    name: name
                                )
                            )
                        }
                    }
                }
            }

            for child in entity.children {
                visit(child)
            }
        }

        visit(root)

        if results.isEmpty && !didLogMissingTargets {
            didLogMissingTargets = true
            logger.warning(
                "No blendshape targets matched profile",
                metadata: ["names": "\(Array(neededNames))"]
            )
        }

        return results
    }

    private func applyBlendShapes() {
        guard !blendShapeTargets.isEmpty else { return }

        let scaledSpeakLevel = clamp(speakLevel * Constants.speakLevelMultiplier)
        let adjustedMouthSpeakLevel = adjustMouthSpeakLevel(scaledSpeakLevel)
        let baseSmileLevel = clamp(smileLevel)
        let grouped = Dictionary(grouping: blendShapeTargets, by: { ObjectIdentifier($0.entity) })

        for group in grouped.values {
            guard let entity = group.first?.entity else { continue }
            guard let modelComponent = entity.components[ModelComponent.self] else { continue }

            let mapping = BlendShapeWeightsMapping(meshResource: modelComponent.mesh)
            var component = BlendShapeWeightsComponent(weightsMapping: mapping)

            let sets = Dictionary(grouping: group, by: { $0.weightSetIndex })
            for (setIndex, targets) in sets {
                guard setIndex < component.weightSet.count else { continue }

                var weights = component.weightSet[setIndex].weights
                for target in targets where target.weightIndex < weights.count {
                    let isTeeth = Constants.teethBlendShapeNames.contains(target.name)
                    let isMouthOpen = Constants.mouthOpenBlendShapeNames.contains(target.name)
                    let effectiveSpeakLevel = isTeeth
                        ? clamp(scaledSpeakLevel * Constants.teethLevelMultiplier)
                        : (isMouthOpen ? adjustedMouthSpeakLevel : scaledSpeakLevel)
                    let effectiveSmileLevel = isTeeth
                        ? clamp(baseSmileLevel * Constants.teethLevelMultiplier)
                        : baseSmileLevel
                    weights[target.weightIndex] = profile.finalWeight(
                        for: target.name,
                        speakLevel: effectiveSpeakLevel,
                        smileLevel: effectiveSmileLevel
                    )
                }

                component.weightSet[setIndex].weights = weights
            }

            entity.components.set(component)
        }
    }

    private func clamp(_ value: Float) -> Float {
        Swift.max(0, Swift.min(1, value))
    }

    private func smooth(current: Float, target: Float, factor: Float) -> Float {
        let clampedFactor = clamp(factor)
        return current + (target - current) * (1 - clampedFactor)
    }

    private func logSpeakLevelIfNeeded(input: Float, smoothed: Float) {
        let delta = abs(smoothed - lastLoggedSpeakLevel)
        if lastLoggedSpeakLevel < 0 || delta >= Constants.speakLogThreshold {
            lastLoggedSpeakLevel = smoothed
            let scaled = clamp(smoothed * Constants.speakLevelMultiplier)
            let mouthAdjusted = adjustMouthSpeakLevel(scaled)
            logger.debug(
                "Avatar speak level updated",
                metadata: [
                    "input": "\(input)",
                    "smoothed": "\(smoothed)",
                    "scaled": "\(scaled)",
                    "mouthAdjusted": "\(mouthAdjusted)"
                ]
            )
        }
    }

    private func adjustMouthSpeakLevel(_ level: Float) -> Float {
        let center = Constants.speakSensitivityCenter
        let delta = Constants.speakSensitivityReferenceDelta
        guard delta > 0 else { return level }
        let sensitivity = Swift.max(0, Swift.min(Constants.speakMouthSensitivity, center))
        let scale = (center - sensitivity) / delta
        let adjusted = center + (level - center) * scale
        return clamp(adjusted)
    }

    private func applyBaseTransform(for timeline: LibraryAnimation) {
        let target = transformTarget ?? root
        guard let target else { return }
        target.transform.translation = timeline.baseTranslation
        let degrees = timeline.baseRotationDegrees
        let radians = SIMD3<Float>(
            degrees.x * .pi / 180,
            degrees.y * .pi / 180,
            degrees.z * .pi / 180
        )
        let yaw = simd_quatf(angle: radians.y, axis: [0, 1, 0])
        let pitch = simd_quatf(angle: radians.x, axis: [1, 0, 0])
        let roll = simd_quatf(angle: radians.z, axis: [0, 0, 1])
        target.transform.rotation = yaw * pitch * roll
        target.transform.scale = timeline.baseScale
    }
}

extension AvatarControl {
    nonisolated static func defaults(for avatarName: String) -> AvatarDefaults? {
        for values in AvatarDefaultsCatalog.avatarsByGender.values {
            if let match = values.first(where: { $0.name == avatarName }) {
                return match
            }
        }
        return nil
    }

    nonisolated static func resolveAvatar(
        gender: AvatarGender?,
        avatarName: String?,
        logger: Logger
    ) -> String {
        if let avatarName {
            return avatarName
        }

        if let gender {
            return randomAvatar(for: gender, logger: logger)
        }

        return randomAvatar(for: .unknown, logger: logger)
    }

    nonisolated private static func randomAvatar(
        for gender: AvatarGender,
        logger: Logger
    ) -> String {
        if let entry = AvatarDefaultsCatalog.avatarsByGender[gender]?.randomElement() {
            return entry.name
        }

        logger.warning(
            "No avatars configured for gender; falling back to unknown pool",
            metadata: ["gender": "\(gender)"]
        )

        if let fallback = AvatarDefaultsCatalog.avatarsByGender[.unknown]?.randomElement() {
            return fallback.name
        }

        let anyAvatar = AvatarDefaultsCatalog.avatarsByGender.values.flatMap { $0 }.first?.name ?? ""
        logger.error("Avatar catalog is empty; returning first available if any")
        return anyAvatar
    }
}
