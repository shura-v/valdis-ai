//
//  AvatarBlendProfile.swift
//  Valdis
//
//  Created by super on 15.01.2026.
//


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
