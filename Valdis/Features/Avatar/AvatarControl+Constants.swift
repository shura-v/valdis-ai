//
//  AvatarControl+Constants.swift
//  Valdis
//
//  Created by super on 15.01.2026.
//

extension AvatarControl {
    internal enum Constants {
        static let speakSmoothingFactor: Float = 0.3
        static let speakLevelMultiplier: Float = 0.8
        static let speakMouthSensitivity: Float = 0.12
        static let speakSensitivityCenter: Float = 0.5
        static let teethLevelMultiplier: Float = 0.8
        static let speakSensitivityReferenceDelta: Float = 0.1
        static let mouthOpenBlendShapeNames: Set<String> = ["mouthOpen", "mouthOpen2", "mouthOpen3", "mouthOpen4"]
        static let teethBlendShapeNames: Set<String> = ["mouthOpen4", "mouthSmile4"]
        static let speakLogThreshold: Float = 0
        static let defaultSmileLevel: Float = 0.2
        static let speakingSmileLevel: Float = 0.3
    }
}
