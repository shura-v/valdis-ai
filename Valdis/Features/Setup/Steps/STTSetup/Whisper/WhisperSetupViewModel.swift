//
//  WhisperSetupViewModel.swift
//  Valdis
//
//  Created by Alexander Vlasov on 15. 8. 2025..
//@EnvironmentObject var selection: SelectionContext
import SwiftUI
import WhisperKit

@MainActor
final class WhisperSetupViewModel: ObservableObject {
    @Published var isDownloading = false
    @Published var fraction: Double? = nil        // nil → indeterminate ProgressView
    @Published var percentText = "0%"
    @Published var statusText = "Idle"
    @Published var errorMessage: String? = nil

    private var currentProgress: Progress?
    
    func start(deps: AppDependencies, variant: String) async -> Bool {
        guard !isDownloading else { return false }
        isDownloading = true

        defer {
            isDownloading = false
            currentProgress = nil
            fraction = nil
        }

        statusText = "Starting…"

        do {
            let whisper = deps.makeSTTFacade(kind: .whisper)
            let localPath = try await whisper.download(
                variant: variant,
                useBackgroundSession: false,
                onProgress: { [weak self] progress in
                    guard let self else { return }

                    self.currentProgress = progress
                    if progress.totalUnitCount > 0 {
                        let frac = progress.fractionCompleted
                        self.fraction = frac
                        self.percentText = "\(Int(frac * 100))%"
                        self.statusText = "Downloading… \(self.percentText)"
                    } else {
                        self.fraction = nil
                        self.statusText = "Downloading…"
                    }
                }
            )
            await deps.installables.edit(capability: .stt, kind: .whisper, resourceID: variant, localPath: localPath)
            statusText = "Done"
            errorMessage = nil
            return true
        } catch is CancellationError {
            statusText = "Cancelled"
            errorMessage = nil
            return false
        } catch {
            statusText = "Failed"
            errorMessage = error.localizedDescription
            return false
        }
    }
}
