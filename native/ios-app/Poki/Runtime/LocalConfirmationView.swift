import SwiftUI

// Confirmation sheet for consequential actions. Status: IMPLEMENTED_UNVERIFIED.
// Never compiled or viewed on iPhone. Shows exactly what would run and why; Approve runs it
// once, Refuse or Dismiss guarantees it never runs.
struct LocalConfirmationSheet: View {
    @ObservedObject var flow: LocalConfirmationFlow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Approve this action?").font(.headline)
            if flow.pending.isEmpty {
                Text("No action is waiting for approval.")
            }
            ForEach(flow.pending) { action in
                VStack(alignment: .leading, spacing: 8) {
                    Text(action.summary)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                    HStack {
                        Button("Refuse") { flow.refuse(action.id) }
                            .buttonStyle(.bordered)
                        Button("Dismiss") { flow.dismiss(action.id) }
                            .buttonStyle(.bordered)
                        Button("Approve and run") { flow.approve(action.id) }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(12)
                .background(Color.secondary.opacity(0.1))
                .cornerRadius(10)
            }
        }
        .padding()
    }
}
