import Combine
import ComposableArchitecture

final class CapabilitySetupStores: ObservableObject {
    let llm: StoreOf<CapabilitySetupFeature>
    let stt: StoreOf<CapabilitySetupFeature>
    let tts: StoreOf<CapabilitySetupFeature>
    let llmObserver: StoreOf<CapabilitySetupViewFeature>
    let sttObserver: StoreOf<CapabilitySetupViewFeature>
    let ttsObserver: StoreOf<CapabilitySetupViewFeature>

    init(
        llm: StoreOf<CapabilitySetupFeature>,
        stt: StoreOf<CapabilitySetupFeature>,
        tts: StoreOf<CapabilitySetupFeature>,
        llmObserver: StoreOf<CapabilitySetupViewFeature>,
        sttObserver: StoreOf<CapabilitySetupViewFeature>,
        ttsObserver: StoreOf<CapabilitySetupViewFeature>
    ) {
        self.llm = llm
        self.stt = stt
        self.tts = tts
        self.llmObserver = llmObserver
        self.sttObserver = sttObserver
        self.ttsObserver = ttsObserver
    }
}
