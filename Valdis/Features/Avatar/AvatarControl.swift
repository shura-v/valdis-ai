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
        func normalize(_ dictionary: [String: Float]) -> [String: Float] {
            var normalized: [String: Float] = [:]
            for (name, weight) in dictionary {
                normalized[name.lowercased()] = weight
            }
            return normalized
        }

        self.speakWeights = normalize(speakWeights)
        self.smileWeights = normalize(smileWeights)
    }

    var targetedNames: Set<String> {
        Set(speakWeights.keys).union(smileWeights.keys)
    }

    func finalWeight(for name: String, speakLevel: Float, smileLevel: Float) -> Float {
        let lowercased = name.lowercased()
        let speak = weight(for: lowercased, level: speakLevel, mapping: speakWeights)
        let smile = weight(for: lowercased, level: smileLevel, mapping: smileWeights)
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
            "mouthopen": 1,
            "mouthopen2": 1,
            "mouthopen3": 1,
            "mouthopen4": 1,
            "viseme_aa": 1,
            "viseme_ih": 1,
            "viseme_oh": 1
        ],
        smileWeights: [
            "mouthsmile": 1,
            "mouthsmile2": 1,
            "mouthsmile3": 1,
            "mouthsmile4": 1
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
    private struct BlendShapeTarget {
        let entity: ModelEntity
        let weightSetIndex: Int
        let weightIndex: Int
        let name: String
    }

    private let logger = Logger(label: "Avatar.Control")

    private var root: Entity?
    private var profile: AvatarBlendProfile = .default
    private var speakLevel: Float = 0
    private var smileLevel: Float = 0
    private var blendShapeTargets: [BlendShapeTarget] = []
    private var availableAnimations: [AnimationResource] = []
    private var didLogMissingTargets = false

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
        guard clamped != speakLevel else { return }
        speakLevel = clamped
        applyBlendShapes()
    }

    func setSmile(level: Float) {
        let clamped = clamp(level)
        guard clamped != smileLevel else { return }
        smileLevel = clamped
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
                        if neededNames.contains(name.lowercased()) {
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
                    weights[target.weightIndex] = profile.finalWeight(
                        for: target.name,
                        speakLevel: speakLevel,
                        smileLevel: smileLevel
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
}
