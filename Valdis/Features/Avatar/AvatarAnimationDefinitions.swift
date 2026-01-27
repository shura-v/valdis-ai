import Foundation
import RealityKit

enum AvatarAnimation: String {
    case idle
}

enum LibraryAnimation: Hashable, Sendable {
    case mixamoStandingIdle
    case mixamoBreathingIdle

    var clipName: String {
        switch self {
        case .mixamoStandingIdle:
            return "MixamoStandingIdle"
        case .mixamoBreathingIdle:
            return "MixamoBreathingIdle"
        }
    }

    /// Degrees in RealityKit coordinates: X = pitch (nod), Y = yaw (turn left/right), Z = roll (Da Vinci tilt).
    var baseRotationDegrees: SIMD3<Float> {
        switch self {
        case .mixamoStandingIdle:
            return SIMD3(1, -1, 0)
        case .mixamoBreathingIdle:
            return SIMD3(-5, 6, 0)
        }
    }

    /// Base translation in meters (RealityKit coordinates).
    var baseTranslation: SIMD3<Float> {
        switch self {
        case .mixamoStandingIdle:
            return .zero
        case .mixamoBreathingIdle:
            return SIMD3(0.02, 0.03, 0)
        }
    }

    /// Base scale (RealityKit coordinates).
    var baseScale: SIMD3<Float> {
        switch self {
        case .mixamoStandingIdle:
            return SIMD3<Float>(repeating: 1)
        case .mixamoBreathingIdle:
            return SIMD3<Float>(repeating: 1)
        }
    }
}

struct AvatarDefaults: Sendable {
    let name: String
    let smileIdle: Float
    let smileSpeaking: Float
    let animations: [AvatarAnimation: LibraryAnimation]
}

enum AvatarDefaultsCatalog {
    nonisolated static let avatarsByGender: [AvatarGender: [AvatarDefaults]] = [
        .female: [
//             AvatarDefaults(
//                 name: "f-asian-dress",
//                 smileIdle: 0.2,
//                 smileSpeaking: 0.3,
//                 animations: [
//                     .idle: .mixamoStandingIdle
//                 ]
//             ),
            AvatarDefaults(
                name: "f-pink-hair",
                smileIdle: 0.2,
                smileSpeaking: 0.3,
                animations: [
                    .idle: .mixamoStandingIdle
                ]
            )
        ],
        .male: [
            AvatarDefaults(
                name: "m-jacket",
                smileIdle: 0.2,
                smileSpeaking: 0.3,
                animations: [
                    .idle: .mixamoBreathingIdle
                ]
            )
        ],
        .unknown: [
            AvatarDefaults(
                name: "n-bear",
                smileIdle: 0.2,
                smileSpeaking: 0.3,
                animations: [
                    .idle: .mixamoStandingIdle
                ]
            )
        ]
    ]
}
