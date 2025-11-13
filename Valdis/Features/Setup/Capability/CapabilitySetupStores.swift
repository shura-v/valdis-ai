import Combine
import ComposableArchitecture

final class CapabilitySetupStores: ObservableObject {
    let llm: StoreOf<CapabilitySetupFeature>
    let stt: StoreOf<CapabilitySetupFeature>
    let tts: StoreOf<CapabilitySetupFeature>

    init(llm: StoreOf<CapabilitySetupFeature>, stt: StoreOf<CapabilitySetupFeature>, tts: StoreOf<CapabilitySetupFeature>) {
        self.llm = llm
        self.stt = stt
        self.tts = tts
    }
}
