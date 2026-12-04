import SwiftUI

@MainActor
struct PoweredByFeatureBerryView: View {
    var body: some View {
        HStack(spacing: 5) {
            Text("Powered by")
            Image("featureberry-logo", bundle: .module)
                .resizable()
                .scaledToFit()
                .frame(width: 18, height: 18)
            Text("FeatureBerry")
        }
    }
}
