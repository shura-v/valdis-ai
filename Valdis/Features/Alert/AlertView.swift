import ComposableArchitecture
import SwiftUI

struct AlertView: View {
    @ObservedObject var store: StoreOf<AlertFeature>

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .alert(
                $store.scope(state: \.alert, action: \.alert)
            )
    }
}
