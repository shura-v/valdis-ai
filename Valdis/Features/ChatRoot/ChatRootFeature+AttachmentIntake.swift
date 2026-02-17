import ComposableArchitecture
import Foundation

extension ChatRootFeature {
    @Reducer
    struct AttachmentIntakeFeature {
        @ObservableState
        struct State: Equatable {
            var isGalleryPickerPresented = false
            var isFileImporterPresented = false
            var isCameraPickerPresented = false
            var isAttachmentIntakeInFlight = false
        }

        @CasePathable
        enum Action: Equatable {
            case cameraButtonTapped
            case galleryButtonTapped
            case attachFileButtonTapped
            case setCameraPickerPresented(Bool)
            case setGalleryPickerPresented(Bool)
            case setFileImporterPresented(Bool)
            case ingestGalleryItems([ChatConversationFeature.State.IntakeImageData], skippedCount: Int)
            case ingestCameraCapture(ChatConversationFeature.State.IntakeImageData)
            case ingestFileURLs([URL])
            case intakeCompleted
            case delegate(DelegateAction)
        }

        enum DelegateAction: Equatable {
            case ingestGalleryItems([ChatConversationFeature.State.IntakeImageData], skippedCount: Int)
            case ingestCameraCapture(ChatConversationFeature.State.IntakeImageData)
            case ingestFileURLs([URL])
        }

        var body: some ReducerOf<Self> {
            Reduce { state, action in
                switch action {
                case .cameraButtonTapped:
                    guard state.isCameraPickerPresented == false,
                          state.isGalleryPickerPresented == false,
                          state.isFileImporterPresented == false,
                          state.isAttachmentIntakeInFlight == false else { return .none }
                    state.isCameraPickerPresented = true
                    return .none

                case .galleryButtonTapped:
                    guard state.isGalleryPickerPresented == false,
                          state.isCameraPickerPresented == false,
                          state.isFileImporterPresented == false,
                          state.isAttachmentIntakeInFlight == false else { return .none }
                    state.isGalleryPickerPresented = true
                    return .none

                case .attachFileButtonTapped:
                    guard state.isFileImporterPresented == false,
                          state.isGalleryPickerPresented == false,
                          state.isCameraPickerPresented == false,
                          state.isAttachmentIntakeInFlight == false else { return .none }
                    state.isFileImporterPresented = true
                    return .none

                case let .setCameraPickerPresented(isPresented):
                    if isPresented {
                        state.isGalleryPickerPresented = false
                        state.isFileImporterPresented = false
                    }
                    state.isCameraPickerPresented = isPresented
                    return .none

                case let .setGalleryPickerPresented(isPresented):
                    if isPresented {
                        state.isCameraPickerPresented = false
                        state.isFileImporterPresented = false
                    }
                    state.isGalleryPickerPresented = isPresented
                    return .none

                case let .setFileImporterPresented(isPresented):
                    if isPresented {
                        state.isCameraPickerPresented = false
                        state.isGalleryPickerPresented = false
                    }
                    state.isFileImporterPresented = isPresented
                    return .none

                case let .ingestGalleryItems(items, skippedCount):
                    guard state.isAttachmentIntakeInFlight == false else { return .none }
                    if items.isEmpty == false {
                        state.isAttachmentIntakeInFlight = true
                    }
                    return .send(.delegate(.ingestGalleryItems(items, skippedCount: skippedCount)))

                case let .ingestCameraCapture(item):
                    guard state.isAttachmentIntakeInFlight == false else { return .none }
                    state.isAttachmentIntakeInFlight = true
                    return .send(.delegate(.ingestCameraCapture(item)))

                case let .ingestFileURLs(urls):
                    guard state.isAttachmentIntakeInFlight == false else { return .none }
                    state.isAttachmentIntakeInFlight = true
                    return .send(.delegate(.ingestFileURLs(urls)))

                case .intakeCompleted:
                    state.isAttachmentIntakeInFlight = false
                    return .none

                case .delegate:
                    return .none
                }
            }
        }
    }
}
