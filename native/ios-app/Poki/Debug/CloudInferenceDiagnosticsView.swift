import SwiftUI

/// Dedicated cloud inference diagnostics (turn 22). Shows metadata recorded by
/// CloudRequestDiagnostics: auth method, requested and served model, requested and confirmed
/// reasoning effort, cloud/local execution, metering status, allowance impact, latency, routing,
/// escalation/fallback history, and the verified vs inferred/unavailable field lists.
/// It never labels a route Instant, unlimited or unmetered without reliable server evidence.
struct CloudInferenceDiagnosticsView: View {
    @State private var lines: [String] = []
    @State private var count = 0

    private let summaryRows: [(String, String)] = [
        ("Authentication method", "recorded per request when a cloud request is made"),
        ("Requested model", "from the request Poki sends"),
        ("Actual serving model", "verified only when the provider response includes model"),
        ("Requested reasoning effort", "the explicit effort Poki sends"),
        ("Confirmed reasoning effort", "verified only when the provider returns reasoning metadata"),
        ("Execution", "cloud for recorded cloud requests; local requests use Local AI diagnostics"),
        ("Metered or unmetered", "not verified unless the provider reports billing; never guessed"),
        ("Usage allowance impact", "not reported by current provider responses"),
        ("Response latency", "measured from request start to stream completion"),
        ("Routing decisions", "requested model and reasoning; no automatic escalation"),
        ("Escalation history", "none unless the owner explicitly authorizes a change"),
        ("Fallback history", "none unless a recorded fallback occurred"),
    ]

    var body: some View {
        List {
            Section("What this screen shows") {
                Text("Metadata only. Prompts, replies, screenshots and credentials are not stored here.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Verified means the provider response contained the field. Inferred or unavailable means Poki did not receive it. This screen never calls low reasoning Instant and never labels a route unlimited or unmetered.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Fields") {
                ForEach(summaryRows.indices, id: \.self) { index in
                    let row = summaryRows[index]
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.0).font(.caption.weight(.semibold))
                        Text(row.1).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Recorded cloud requests (\(count))") {
                if lines.isEmpty {
                    Text("No cloud request metadata recorded in this app session. Turn on cloud diagnostics by making a cloud request; local-only mode records none.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(lines, id: \.self) { line in
                        Text(verbatim: line).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                Button("Refresh") { load() }
                Button("Clear recorded metadata", role: .destructive) {
                    CloudDiagnosticsLog.shared.clear()
                    load()
                }
            }
        }
        .navigationTitle("Cloud Inference Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { load() }
    }

    private func load() {
        lines = CloudDiagnosticsLog.shared.reportLines()
        count = CloudDiagnosticsLog.shared.reports().count
    }
}
