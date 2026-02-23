import ComposableArchitecture
import Foundation

extension ChatRootFeature {
    @Reducer
    struct AttachmentIntakeFeature {
        enum JobOwnerRef: Equatable, Sendable {
            case draft(ChatDraftKey)
            case sendOwner(UUID)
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
            struct IngestRequest: Equatable {
                enum Payload: Equatable {
                    case gallery([Data], skippedCount: Int)
                    case camera(Data)
                    case fileURLs([URL])
                    case paste([Data], skippedCount: Int)
                    case dragAndDrop([Data], skippedCount: Int)
                }

                var payload: Payload
                var availableSlots: Int
            }

            case cameraButtonTapped
            case galleryButtonTapped
            case attachFileButtonTapped
            case setCameraPickerPresented(Bool)
            case setGalleryPickerPresented(Bool)
            case setFileImporterPresented(Bool)
            case requestIngest(IngestRequest)
            case inputUnsupportedByModel
            case delegate(DelegateAction)
        }

        enum DelegateAction: Equatable {
            case limitExceeded
            case ingestGalleryItems(UUID, [Data], skippedCount: Int)
            case ingestCameraCapture(UUID, Data)
            case ingestFileURLs(UUID, [URL])
            case ingestPastedItems(UUID, [Data], skippedCount: Int)
            case ingestDroppedItems(UUID, [Data], skippedCount: Int)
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

                case let .requestIngest(request):
                    guard state.isAttachmentIntakeInFlight == false else { return .none }
                    let availableSlots = max(0, request.availableSlots)
                    switch request.payload {
                    case let .gallery(items, skippedCount):
                        let accepted = Array(items.prefix(availableSlots))
                        let dropped = max(0, items.count - accepted.count)
                        let limitEffect: Effect<Action> = dropped > 0 ? .send(.delegate(.limitExceeded)) : .none
                        guard accepted.isEmpty == false else {
                            let galleryEffect: Effect<Action> = .send(
                                .delegate(.ingestGalleryItems(uuid.next(), [], skippedCount: skippedCount))
                            )
                            return .merge(limitEffect, galleryEffect)
                        }
                        let jobId = uuid.next()
                        state.jobs[jobId] = .init(
                            owner: .draft(.newConversation),
                            conversationIdAtStart: nil,
                            phase: .running,
                            source: .gallery,
                            error: ""
                        )
                        let ingestEffect: Effect<Action> = .send(
                            .delegate(.ingestGalleryItems(jobId, accepted, skippedCount: skippedCount))
                        )
                        return .merge(limitEffect, ingestEffect)

                    case let .camera(item):
                        let hasCapacity = availableSlots > 0
                        guard hasCapacity else {
                            return .send(.delegate(.limitExceeded))
                        }
                        let jobId = uuid.next()
                        state.jobs[jobId] = .init(
                            owner: .draft(.newConversation),
                            conversationIdAtStart: nil,
                            phase: .running,
                            source: .camera,
                            error: ""
                        )
                        return .send(.delegate(.ingestCameraCapture(jobId, item)))

                    case let .fileURLs(urls):
                        let accepted = Array(urls.prefix(availableSlots))
                        let dropped = max(0, urls.count - accepted.count)
                        let limitEffect: Effect<Action> = dropped > 0 ? .send(.delegate(.limitExceeded)) : .none
                        guard accepted.isEmpty == false else {
                            return limitEffect
                        }
                        let jobId = uuid.next()
                        state.jobs[jobId] = .init(
                            owner: .draft(.newConversation),
                            conversationIdAtStart: nil,
                            phase: .running,
                            source: .fileImporter,
                            error: ""
                        )
                        let ingestEffect: Effect<Action> = .send(.delegate(.ingestFileURLs(jobId, accepted)))
                        return .merge(limitEffect, ingestEffect)

                    case let .paste(items, skippedCount):
                        let accepted = Array(items.prefix(availableSlots))
                        let dropped = max(0, items.count - accepted.count)
                        let limitEffect: Effect<Action> = dropped > 0 ? .send(.delegate(.limitExceeded)) : .none
                        guard accepted.isEmpty == false else {
                            let pasteEffect: Effect<Action> = .send(
                                .delegate(.ingestPastedItems(uuid.next(), [], skippedCount: skippedCount))
                            )
                            return .merge(limitEffect, pasteEffect)
                        }
                        let jobId = uuid.next()
                        state.jobs[jobId] = .init(
                            owner: .draft(.newConversation),
                            conversationIdAtStart: nil,
                            phase: .running,
                            source: .paste,
                            error: ""
                        )
                        let ingestEffect: Effect<Action> = .send(
                            .delegate(.ingestPastedItems(jobId, accepted, skippedCount: skippedCount))
                        )
                        return .merge(limitEffect, ingestEffect)

                    case let .dragAndDrop(items, skippedCount):
                        let accepted = Array(items.prefix(availableSlots))
                        let dropped = max(0, items.count - accepted.count)
                        let limitEffect: Effect<Action> = dropped > 0 ? .send(.delegate(.limitExceeded)) : .none
                        guard accepted.isEmpty == false else {
                            let dropEffect: Effect<Action> = .send(
                                .delegate(.ingestDroppedItems(uuid.next(), [], skippedCount: skippedCount))
                            )
                            return .merge(limitEffect, dropEffect)
                        }
                        let jobId = uuid.next()
                        state.jobs[jobId] = .init(
                            owner: .draft(.newConversation),
                            conversationIdAtStart: nil,
                            phase: .running,
                            source: .dragAndDrop,
                            error: ""
                        )
                        let ingestEffect: Effect<Action> = .send(
                            .delegate(.ingestDroppedItems(jobId, accepted, skippedCount: skippedCount))
                        )
                        return .merge(limitEffect, ingestEffect)
                    }

                case .inputUnsupportedByModel:
                    return .none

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
