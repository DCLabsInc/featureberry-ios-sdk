import SwiftUI

@MainActor
struct PoweredByFeatureBerryView: View {
    var body: some View {
        HStack(spacing: 6) {
            Text("Powered by ")
                .foregroundStyle(.secondary)
            Image("featureberry-logo", bundle: .module)
                .resizable()
                .renderingMode(.template)
                .scaledToFit()
                .frame(height: 16)
                .foregroundStyle(.secondary)
            Text("FeatureBerry")
                .foregroundStyle(.secondary)
        }
    }
}
