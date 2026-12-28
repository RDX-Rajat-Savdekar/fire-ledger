import SwiftUI

/// The rounded bar under a map: play, the moment shown, and a slider over all steps.
struct TimeBar: View {
    @Binding var step: Int
    var last: Int
    var title: String
    var marks: [String]  // evenly spread under the slider
    var pace: Duration = .milliseconds(260)
    @State private var playing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Button { play() } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 44, height: 36)
                        .background(.tint.opacity(0.15), in: .capsule)
                }
                .accessibilityLabel(playing ? "Pause" : "Play")
                Text(title).font(.subheadline.weight(.semibold).monospacedDigit()).minimumScaleFactor(0.7).lineLimit(2)
                    .accessibilityLabel("Time").accessibilityValue(title)
                    .accessibilityAdjustableAction { playing = false; step = min(max(step + ($0 == .increment ? 1 : -1), 0), last) }
                    .accessibilityIdentifier("time")
                Spacer(minLength: 0)
            }
            Slider(value: Binding { Double(step) } set: { playing = false; step = Int($0.rounded()) }, in: 0...Double(max(last, 1))) { Text("Time") }
                .accessibilityHidden(true)  // it would be read as "0.5"; the text above does this job
            HStack {
                ForEach(Array(marks.enumerated()), id: \.offset) { i, mark in
                    if i > 0 { Spacer() }
                    Text(mark)
                }
            }
            .font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .panel()
        .task(id: playing) {
            while playing, !Task.isCancelled {
                try? await Task.sleep(for: pace)
                guard playing, !Task.isCancelled else { return }
                if step >= last { playing = false } else { step += 1 }
            }
        }
        .onDisappear { playing = false }
    }

    private func play() {
        if !playing && step >= last { step = 0 }
        playing.toggle()
    }
}
