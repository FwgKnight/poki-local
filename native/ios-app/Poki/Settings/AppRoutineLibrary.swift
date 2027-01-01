import Foundation
import PokiCore
import SwiftUI

/// Explicit per-app routine playback must never ask a cloud or local decision model.
/// The existing core stops if it cannot resolve a recorded step on its own.
enum AppRoutinePolicy {
    @TaskLocal static var deterministic = false

    static func key(_ bundle: String, _ setting: String) -> String {
        "pokiLocal.profile." + bundle + "." + setting
    }
    static func permits(_ bundle: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key(bundle, "playback"))
    }
    static func eligible(_ skill: Skill, bundle: String) -> Bool {
        skill.app == bundle && skill.otherApps.isEmpty && !skill.stale &&
        !skill.steps.isEmpty && skill.steps.count <= 50 && skill.params.isEmpty &&
        !skill.steps.contains { $0.secret == true }
    }
}


/// A user-authored, bounded recipe of screen predicates and already saved skills.
/// There are no model prompts, screenshots, credentials or recorded touches in this manifest.
struct AppWorkflow: Codable, Equatable {
    struct Stage: Codable, Equatable, Identifiable {
        var id = UUID()
        var title = ""
        var markers = ""
        var skill = ""
        var required: [String] {
            markers.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
    }
    var stages: [Stage] = []
    var loopStart = 0
    var repeats = 1 // zero = until stopped or bounded by the session deadline
    var pollSeconds = 10
    var timeoutMinutes = 10
    var maxMinutes = 30
    var resume = true
    var valid: Bool {
        (2...20).contains(stages.count) && stages.indices.contains(loopStart) && loopStart < stages.count - 1 &&
        (0...100).contains(repeats) && (2...60).contains(pollSeconds) &&
        (1...30).contains(timeoutMinutes) && (1...120).contains(maxMinutes) &&
        Set(stages.map(\.id)).count == stages.count &&
        stages.allSatisfy { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !$0.skill.isEmpty && (1...8).contains($0.required.count) &&
            $0.required.allSatisfy { (2...128).contains($0.count) } }
    }
    func matches(screen: String?, app: String?, bundle: String) -> [Int] {
        guard app == bundle, let screen, !screen.isEmpty else { return [] }
        return stages.indices.filter { index in
            let markers = stages[index].required
            return !markers.isEmpty && markers.allSatisfy { screen.localizedCaseInsensitiveContains($0) }
        }
    }
    static func load(_ bundle: String, defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: AppRoutinePolicy.key(bundle, "workflow")),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }
    func save(_ bundle: String, defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: AppRoutinePolicy.key(bundle, "workflow"))
        }
    }
    static func checkpoint(_ bundle: String, stage: String, cycles: Int, phase: String) {
        let stamp = Date().formatted(date: .abbreviated, time: .shortened)
        UserDefaults.standard.set("\(stamp) · \(cycles) completed · \(stage) · \(phase)",
                                  forKey: AppRoutinePolicy.key(bundle, "checkpoint"))
    }
}

/// Only foreground bundle IDs confirmed by successful native observations are remembered.
enum ObservedAppProfiles {
    private static let key = "pokiLocal.observedAppIDs"

    static func ids(defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    static func record(_ id: String, defaults: UserDefaults = .standard) {
        guard id.contains("."), id.count <= 255,
              id.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || ".-_".unicodeScalars.contains($0) }),
              id != Bundle.main.bundleIdentifier, id != "com.apple.springboard" else { return }
        let current = ids(defaults: defaults)
        guard !current.contains(id) else { return }
        defaults.set(Array(([id] + current).prefix(250)), forKey: key)
    }

    static func displayName(_ id: String) -> String {
        KnownApps.byID[id.lowercased()]?.name(in: .current) ?? id.split(separator: ".").last.map(String.init) ?? id
    }
}

struct AppRoutineDirectory: View {
    var openRoutine: (String, String) -> Void
    var openWorkflow: (String, AppWorkflow) -> Void
    @State private var inventory: InstalledApps.Inventory?
    @State private var query = ""
    @State private var includeSystem = false
    @State private var loading = false
    @State private var revision = 0

    struct Row: Identifiable {
        var id: String
        var name: String
        var system: Bool
        var observed = false
    }

    private var rows: [Row] {
        let _ = revision
        var source: [Row]
        if let inventory {
            source = inventory.apps.map { Row(id: $0.id, name: $0.name ?? $0.bundleName ?? $0.id, system: $0.type == "System") }
        } else {
            source = DynamicApps.userApps.map { Row(id: $0.id, name: $0.name, system: false) }
        }
        // Saved skill targets and previously seen apps are useful even when iOS denies enumeration.
        // They are not evidence that the app remains installed; playback verifies the live launch.
        let previous = Set(ObservedAppProfiles.ids() + RoutineStore.shared.routines.compactMap { $0.app })
        source += previous.map { Row(id: $0, name: ObservedAppProfiles.displayName($0), system: $0.hasPrefix("com.apple."), observed: true) }
        var seen = Set<String>()
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return source.filter {
            $0.id != Bundle.main.bundleIdentifier && seen.insert($0.id).inserted &&
            (includeSystem || !$0.system) &&
            (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search))
        }.sorted { a, b in
            let favoriteA = UserDefaults.standard.bool(forKey: AppRoutinePolicy.key(a.id, "favorite"))
            let favoriteB = UserDefaults.standard.bool(forKey: AppRoutinePolicy.key(b.id, "favorite"))
            if favoriteA != favoriteB { return favoriteA }
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }

    var body: some View {
        List {
            Section {
                Toggle("Include system apps", isOn: $includeSystem)
                Button(loading ? "Reading installed apps…" : "Refresh installed apps") { Task { await refresh() } }
                    .disabled(loading)
            } footer: {
                Text(inventory?.fresh == true ? (inventory?.partial == true ? "Partial current device inventory." : "Current device inventory.") : "iOS did not provide an installed-app list. Previously seen apps and saved routine targets are shown when available. No computer is required to use these profiles.")
            }
            Section("Apps & Saved Profiles") {
                if rows.isEmpty {
                    Text("No matching apps. Run an authorized Poki task in an app or save a skill for it, then return here.")
                        .foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    NavigationLink {
                        AppRoutineProfile(bundle: row.id, name: row.name, openRoutine: openRoutine, openWorkflow: openWorkflow)
                    } label: {
                        HStack {
                            Image(systemName: "app")
                            VStack(alignment: .leading) {
                                Text(verbatim: row.name)
                                Text(verbatim: row.id).font(.caption).foregroundStyle(.secondary)
                                if row.observed { Text("Previously seen or saved").font(.caption2).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            if UserDefaults.standard.bool(forKey: AppRoutinePolicy.key(row.id, "favorite")) {
                                Image(systemName: "star.fill").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Apps & Routines")
        .searchable(text: $query, prompt: "Search apps and profiles")
        .task { await refresh() }
        .onAppear { revision += 1 }
        .refreshable { await refresh() }
    }

    @MainActor private func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        inventory = await InstalledApps.shared.list()
        revision += 1
    }
}

struct AppRoutineProfile: View {
    let bundle: String
    let name: String
    var openRoutine: (String, String) -> Void
    var openWorkflow: (String, AppWorkflow) -> Void
    @AppStorage private var favorite: Bool
    @AppStorage private var playback: Bool
    @AppStorage private var notes: String
    @State private var selectedSkill: String?
    @State private var confirming = false

    init(bundle: String, name: String, openRoutine: @escaping (String, String) -> Void, openWorkflow: @escaping (String, AppWorkflow) -> Void) {
        self.bundle = bundle
        self.name = name
        self.openRoutine = openRoutine
        self.openWorkflow = openWorkflow
        _favorite = AppStorage(wrappedValue: false, AppRoutinePolicy.key(bundle, "favorite"))
        _playback = AppStorage(wrappedValue: false, AppRoutinePolicy.key(bundle, "playback"))
        _notes = AppStorage(wrappedValue: "", AppRoutinePolicy.key(bundle, "notes"))
    }

    private var skills: [Skill] {
        RoutineStore.shared.routines.filter { $0.app == bundle }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Bundle ID", value: bundle)
                Toggle("Favorite", isOn: $favorite)
                Toggle("Allow saved routine playback", isOn: $playback)
            } footer: {
                Text("Playback runs only after you select and confirm a saved routine. Existing Poki approval checks still apply.")
            }
            Section {
                if skills.isEmpty { Text("No routines saved for this app. Use Poki to teach and save a skill first.").foregroundStyle(.secondary) }
                ForEach(skills, id: \.name) { skill in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: skill.name).font(.headline)
                        Text(verbatim: "\(skill.steps.count) steps · \(skill.ok)/\(skill.runs) successful").font(.caption)
                        if !skill.description.isEmpty { Text(verbatim: skill.description).font(.caption) }
                        if skill.stale { Text("Needs repair").foregroundStyle(.secondary) }
                        if AppRoutinePolicy.eligible(skill, bundle: bundle) {
                            Button("Run saved routine", systemImage: "play.fill") {
                                selectedSkill = skill.name
                                confirming = true
                            }.disabled(!playback)
                        } else {
                            Text("This routine needs review or parameters before direct playback.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Saved Routines")
            } footer: {
                Text("Direct playback does not ask an LLM to plan or repair steps. If a recorded step cannot be resolved, playback stops.")
            }
            Section("Game Workflows") {
                NavigationLink("Edit local workflow") {
                    AppWorkflowEditor(bundle: bundle, skills: skills.filter { AppRoutinePolicy.eligible($0, bundle: bundle) }.map(\.name), openWorkflow: openWorkflow)
                }
            }
            Section {
                TextEditor(text: $notes).frame(minHeight: 90)
            } header: {
                Text("Private Profile Notes")
            } footer: {
                Text("Notes are stored on this device and are not automatically shared with a model.")
            }
        }
        .navigationTitle(Text(verbatim: name))
        .confirmationDialog("Run saved routine?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Run") {
                if let selectedSkill, playback { openRoutine(bundle, selectedSkill) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Poki will open this app and replay the saved steps using its existing automation permissions. Stop is available during the run.")
        }
    }
}


/// Explicit approval is needed even when resuming a checkpoint. A checkpoint is informational,
/// not authority to press anything. The runner must recognize the live screen first.
struct AppWorkflowEditor: View {
    let bundle: String
    let skills: [String]
    var openWorkflow: (String, AppWorkflow) -> Void
    @State private var workflow: AppWorkflow
    @State private var confirming = false
    @AppStorage private var checkpoint: String
    @AppStorage private var playback: Bool

    init(bundle: String, skills: [String], openWorkflow: @escaping (String, AppWorkflow) -> Void) {
        self.bundle = bundle
        self.skills = skills
        self.openWorkflow = openWorkflow
        _workflow = State(initialValue: AppWorkflow.load(bundle))
        _checkpoint = AppStorage(wrappedValue: "", AppRoutinePolicy.key(bundle, "checkpoint"))
        _playback = AppStorage(wrappedValue: false, AppRoutinePolicy.key(bundle, "playback"))
    }
    private var ready: Bool {
        playback && workflow.valid && workflow.stages.allSatisfy { skills.contains($0.skill) }
    }
    var body: some View {
        Form {
            Section {
                Text("Create stages from saved routines. Enter distinctive screen text, one required marker per line. All markers must be visible and exactly one stage must match before input is sent.")
                if !checkpoint.isEmpty { LabeledContent("Last checkpoint", value: checkpoint) }
                if skills.isEmpty { Text("Teach and save app-specific routines first.").foregroundStyle(.secondary) }
            } header: { Text("Local game memory") }
            ForEach($workflow.stages) { $stage in
                Section {
                    TextField("Stage name", text: $stage.title)
                    TextField("Required screen text", text: $stage.markers, axis: .vertical)
                    Picker("Saved routine", selection: $stage.skill) {
                        Text("Choose").tag("")
                        ForEach(skills, id: \.self) { Text(verbatim: $0).tag($0) }
                    }
                    Button("Remove stage", role: .destructive) {
                        let id = stage.id
                        workflow.stages.removeAll { $0.id == id }
                        workflow.loopStart = 0
                    }
                }
            }
            Button("Add stage", systemImage: "plus") { workflow.stages.append(AppWorkflow.Stage()) }
                .disabled(workflow.stages.count >= 20)
            Section {
                Picker("Loop begins at", selection: $workflow.loopStart) {
                    ForEach(workflow.stages.indices, id: \.self) { index in
                        Text(workflow.stages[index].title.isEmpty ? "Stage \(index + 1)" : workflow.stages[index].title).tag(index)
                    }
                }
                Toggle("Resume from recognized screen", isOn: $workflow.resume)
                Toggle("Run until stopped or time limit", isOn: Binding(get: { workflow.repeats == 0 }, set: { workflow.repeats = $0 ? 0 : 1 }))
                if workflow.repeats != 0 {
                    Stepper("Cycles: \(workflow.repeats)", value: $workflow.repeats, in: 1...100)
                }
                Stepper("Screen check: \(workflow.pollSeconds) seconds", value: $workflow.pollSeconds, in: 2...60)
                Stepper("Stage wait: \(workflow.timeoutMinutes) minutes", value: $workflow.timeoutMinutes, in: 1...30)
                Stepper("Session limit: \(workflow.maxMinutes) minutes", value: $workflow.maxMinutes, in: 1...120)
            } header: { Text("Playback limits") } footer: {
                Text("Waiting uses local screen reads, not a chat model. Unknown screens, ambiguous states, changed routines and permission refusals stop input. A time limit is checked between native operations.")
            }
            Section {
                Button("Save workflow") { workflow.save(bundle) }
                Button("Save and run workflow", systemImage: "play.fill") { confirming = true }.disabled(!ready)
            }
        }
        .navigationTitle("Game Workflow")
        .confirmationDialog("Run this workflow?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Run locally") {
                guard ready else { return }
                workflow.save(bundle)
                openWorkflow(bundle, workflow)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Uses the existing authorized automation engine. No cloud chat or decision model is invoked. You can stop at any time.")
        }
    }
}
