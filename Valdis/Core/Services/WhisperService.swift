//
//  WhisperService.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//


import Foundation
import WhisperKit
import AVFoundation

@MainActor
final class WhisperService: ObservableObject {
    public func recommendedModelName() async -> String {
        let models = await WhisperKit.recommendedRemoteModels()
        return models.default
    }
}
