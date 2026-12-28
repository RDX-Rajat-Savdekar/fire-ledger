import SwiftUI

/// The two maps of January 7 to 9, 2025.
struct ReplayScreen: View {
    enum Part: String { case risk, spread }
    @State var part: Part

    var body: some View {
        Group { if part == .risk { RiskScreen() } else { SpreadScreen() } }
            .safeAreaInset(edge: .top, spacing: 6) {
                VStack(spacing: 4) {
                    Picker("Show", selection: $part) { Text("Weather").tag(Part.risk); Text("Fire spread").tag(Part.spread) }.pickerStyle(.segmented)
                    Text("Replay of January 7 to 9, 2025. Not live.").font(.caption.weight(.medium))
                }
                .padding(8).frame(maxWidth: 300).panel(14)
            }
    }
}
