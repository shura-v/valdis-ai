import Foundation

extension AvatarView {
    enum Constants {
        /// Camera height along the avatar (0 = feet, 1 = top of head).
        /// This is where the camera is placed (eye level-ish).
        static let cameraHeightFactor: Float = 0.9

        /// Aim height along the avatar (0 = feet, 1 = top of head).
        /// Lower than the camera height so the head sits higher in frame while the avatar still "looks" at the camera position.
        #if os(iOS)
            static let aimHeightFactor: Float = 0.66
        #else
            static let aimHeightFactor: Float = 0.74
        #endif

        /// Small safety margin to avoid clipping while still filling the viewport height.
        static let framingMarginFactor: Float = 0.02
        /// Virtual camera field of view.
        static let cameraFovDegrees: Float = 42
        /// Extra distance multiplier so the avatar comfortably fits in frame (keep >= 1 to avoid clipping).
        #if os(iOS)
            static let cameraDistanceMultiplier: Float = 0.71
        #else
            static let cameraDistanceMultiplier: Float = 0.42
        #endif

        static let lightIntensity: Float = 1_000
        static let lightPosition: SIMD3<Float> = [0, 0.5, 2]
    }
}
