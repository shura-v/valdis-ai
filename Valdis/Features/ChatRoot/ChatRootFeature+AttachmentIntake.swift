import ComposableArchitecture
import Foundation

extension ChatRootFeature {
    @Reducer
    struct AttachmentIntakeFeature {
        enum JobOwnerRef: Equatable, Sendable {
            case draft(ChatDraftKey)
            case sendWorkItem(UUID)
            case tempMessage(UUID)
        }

        struct IntakeJob: Equatable, Sendable {
            enum Phase: Equatable, Sendable {
                case running
                case completed
                case failed
            }

            var owner: JobOwnerRef
            var conversationIdAtStart: UUID?
            var phase: Phase
            var source: AttachmentIntakeReport.Source
            var error: String
        }

        @ObservableState
        struct State: Equatable {
            var isGalleryPickerPresented = false
            var isFileImporterPresented = false
            var isCameraPickerPresented = false
            var jobs: [UUID: IntakeJob] = [:]

            var isAttachmentIntakeInFlight: Bool {
                jobs.values.contains { $0.phase == .running }
            }
        }

        @CasePathable
        enum Action: Equatable {
            case cameraButtonTapped
            case galleryButtonTapped
            case attachFileButtonTapped
            case setCameraPickerPresented(Bool)
            case setGalleryPickerPresented(Bool)
            case setFileImporterPresented(Bool)
            case ingestGalleryItems([Data], skippedCount: Int)
            case ingestCameraCapture(Data)
            case ingestFileURLs([URL])
            case delegate(DelegateAction)
        }

        enum DelegateAction: Equatable {
            case ingestGalleryItems(UUID, [Data], skippedCount: Int)
            case ingestCameraCapture(UUID, Data)
            case ingestFileURLs(UUID, [URL])
        }

        @Dependency(\.uuid) var uuid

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
                    guard items.isEmpty == false else {
                        return .send(.delegate(.ingestGalleryItems(uuid.next(), items, skippedCount: skippedCount)))
                    }
                    let jobId = uuid.next()
                    state.jobs[jobId] = .init(
                        owner: .draft(.newConversation),
                        conversationIdAtStart: nil,
                        phase: .running,
                        source: .gallery,
                        error: ""
                    )
                    return .send(.delegate(.ingestGalleryItems(jobId, items, skippedCount: skippedCount)))

                case let .ingestCameraCapture(item):
                    guard state.isAttachmentIntakeInFlight == false else { return .none }
                    let jobId = uuid.next()
                    state.jobs[jobId] = .init(
                        owner: .draft(.newConversation),
                        conversationIdAtStart: nil,
                        phase: .running,
                        source: .camera,
                        error: ""
                    )
                    return .send(.delegate(.ingestCameraCapture(jobId, item)))

                case let .ingestFileURLs(urls):
                    guard state.isAttachmentIntakeInFlight == false else { return .none }
                    let jobId = uuid.next()
                    state.jobs[jobId] = .init(
                        owner: .draft(.newConversation),
                        conversationIdAtStart: nil,
                        phase: .running,
                        source: .fileImporter,
                        error: ""
                    )
                    return .send(.delegate(.ingestFileURLs(jobId, urls)))

                case .delegate:
                    return .none
                }
            }
        }
    }
}

extension ChatRootFeature.AttachmentIntakeFeature.State {
    func runningJobIDs(
        boundTo owner: ChatRootFeature.AttachmentIntakeFeature.JobOwnerRef
    ) -> [UUID] {
        jobs.compactMap { entry in
            let (jobID, job) = entry
            guard job.phase == .running, job.owner == owner else { return nil }
            return jobID
        }
    }

    mutating func bindJobOwner(
        _ jobId: UUID,
        owner: ChatRootFeature.AttachmentIntakeFeature.JobOwnerRef,
        conversationIdAtStart: UUID?
    ) {
        guard var job = jobs[jobId] else { return }
        job.owner = owner
        job.conversationIdAtStart = conversationIdAtStart
        jobs[jobId] = job
    }

    mutating func finishJob(_ jobId: UUID, error: String = "") -> ChatRootFeature.AttachmentIntakeFeature.IntakeJob? {
        guard var job = jobs[jobId] else { return nil }
        job.phase = error.isEmpty ? .completed : .failed
        job.error = error
        jobs.removeValue(forKey: jobId)
        return job
    }
}
