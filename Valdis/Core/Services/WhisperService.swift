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
    @Published var modelName: String = ""

    public func loadRecommendedModelName() async {
        let models = await WhisperKit.recommendedRemoteModels()
        self.modelName = models.default
    }
}
