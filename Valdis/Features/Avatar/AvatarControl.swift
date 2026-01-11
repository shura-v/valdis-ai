import Combine
import Logging
import RealityKit
import Foundation

enum AvatarAnimation: String {
    case idle
    case standing
    case dwarf
    case happy
}

struct AvatarBlendProfile: Sendable {
    var speakWeights: [String: Float]
    var smileWeights: [String: Float]

    init(speakWeights: [String: Float], smileWeights: [String: Float]) {
        self.speakWeights = speakWeights
        self.smileWeights = smileWeights
    }

    var targetedNames: Set<String> {
        Set(speakWeights.keys).union(smileWeights.keys)
    }

    func finalWeight(for name: String, speakLevel: Float, smileLevel: Float) -> Float {
        let speak = weight(for: name, level: speakLevel, mapping: speakWeights)
        let smile = weight(for: name, level: smileLevel, mapping: smileWeights)
        return Swift.min(1, speak + smile)
    }

    private func weight(
        for name: String,
        level: Float,
        mapping: [String: Float]
    ) -> Float {
        guard let scale = mapping[name] else { return 0 }
        return clamp(level * scale)
    }

    private func clamp(_ value: Float) -> Float {
        Swift.max(0, Swift.min(1, value))
    }
}

extension AvatarBlendProfile {
    static let `default` = AvatarBlendProfile(
        speakWeights: [
            "mouthOpen": 1, // EyeLeft/EyeLeft-0
            "mouthOpen2": 1, // EyeRight/EyeRight-0
            "mouthOpen3": 1, // Wolf3D_Head/Wolf3D_Head-0
            "mouthOpen4": 0.7, // Wolf3D_Teeth/Wolf3D_Teeth-0
            "viseme_aa": 1,
            "viseme_ih": 1,
            "viseme_oh": 1,
        ],
        smileWeights: [
            "mouthSmile": 1, // EyeLeft/EyeLeft-0
            "mouthSmile2": 1, // EyeRight/EyeRight-0
            "mouthSmile3": 1, // Wolf3D_Head/Wolf3D_Head-0
            "mouthSmile4": 0.3, // Wolf3D_Teeth/Wolf3D_Teeth-0
        ]
    )
}

@MainActor
protocol AvatarControlling: AnyObject, Sendable {
    func configure(with root: Entity, profile: AvatarBlendProfile)
    func playAnimation(_ animation: AvatarAnimation)
    func setSpeak(level: Float)
    func setSmile(level: Float)
}

@MainActor
final class AvatarControl: ObservableObject, AvatarControlling, @unchecked Sendable {
    private enum Constants {
        static let speakSmoothingFactor: Float = 0.3
        static let speakLevelMultiplier: Float = 0.8
        static let speakMouthSensitivity: Float = 0.12
        static let speakSensitivityCenter: Float = 0.5
        static let teethLevelMultiplier: Float = 0.8
        static let speakSensitivityReferenceDelta: Float = 0.1
        static let mouthOpenBlendShapeNames: Set<String> = ["mouthOpen", "mouthOpen2", "mouthOpen3"]
        static let teethBlendShapeNames: Set<String> = ["mouthOpen4", "mouthSmile4"]
        static let speakLogThreshold: Float = 0
        static let speakSmileBoostFactor: Float = 0.15
    }

    private struct BlendShapeTarget {
        let entity: ModelEntity
        let weightSetIndex: Int
        let weightIndex: Int
        let name: String
    }

    nonisolated private static let avatarsByGender: [AvatarGender: [String]] = [
        .female: [
//            "f-asian-dress",
            "f-pink-hair"
        ],
        .male: [
//            "m-casual-glasses",
//            "m-valdis-black-jacket",
            "m-valdis-yellow-jacket",
        ],
        .unknown: ["n-bear"]
    ]

    private let logger = Logger(label: "Avatar.Control")

    @Published private(set) var avatarName: String?

    private var root: Entity?
    private var profile: AvatarBlendProfile = .default
    private var speakLevel: Float = 0
    private var smileLevel: Float = 0
    private var blendShapeTargets: [BlendShapeTarget] = []
    private var availableAnimations: [AnimationResource] = []
    private var didLogMissingTargets = false
    private var lastLoggedSpeakLevel: Float = -1

    func configure(with root: Entity, profile: AvatarBlendProfile = .default) {
        self.root = root
        self.profile = profile
        availableAnimations = root.availableAnimations
        logger.info("Discovered animations", metadata: ["count": "\(availableAnimations.count)"])

        blendShapeTargets = discoverBlendShapeTargets(in: root)
        applyBlendShapes()
    }

    func playAnimation(_ animation: AvatarAnimation) {
        guard let root else {
            logger.warning("playAnimation called before configure")
            return
        }

        guard let resource = availableAnimations.first(where: { $0.name == animation.rawValue }) else {
            logger.warning(
                "Requested animation not found",
                metadata: [
                    "animation": "\(animation.rawValue)",
                    "available": "\(availableAnimations.map { $0.name })"
                ]
            )
            return
        }

        root.stopAllAnimations()
        root.playAnimation(resource.repeat())
    }

    func setSpeak(level: Float) {
        let clamped = clamp(level)
        if clamped == 0 {
            guard speakLevel != 0 else { return }
            speakLevel = 0
            applyBlendShapes()
            logSpeakLevelIfNeeded(input: clamped, smoothed: speakLevel)
            return
        }
        let smoothed = smooth(current: speakLevel, target: clamped, factor: Constants.speakSmoothingFactor)
        guard smoothed != speakLevel else { return }
        speakLevel = smoothed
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
        let speakSmileBoost = clamp(adjustedMouthSpeakLevel * Constants.speakSmileBoostFactor)
        let baseSmileLevel = clamp(smileLevel + speakSmileBoost)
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
}

extension AvatarControl {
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
        if let name = avatarsByGender[gender]?.randomElement() {
            return name
        }

        logger.warning(
            "No avatars configured for gender; falling back to unknown pool",
            metadata: ["gender": "\(gender)"]
        )

        if let fallback = avatarsByGender[.unknown]?.randomElement() {
            return fallback
        }

        let anyAvatar = avatarsByGender.values.flatMap { $0 }.first ?? ""
        logger.error("Avatar catalog is empty; returning first available if any")
        return anyAvatar
    }
}
