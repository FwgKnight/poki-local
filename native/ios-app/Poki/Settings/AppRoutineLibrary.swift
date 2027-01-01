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

struct AppRoutineDirectory: View {
    var openRoutine: (String, String) -> Void
    @State private var inventory: InstalledApps.Inventory?
    @State private var query = ""
    @State private var includeSystem = false
    @State private var loading = false
    @State private var revision = 0

    struct Row: Identifiable {
        var id: String
        var name: String
        var system: Bool
    }

    private var rows: [Row] {
        let _ = revision
        let source: [Row]
        if let inventory {
            source = inventory.apps.map { Row(id: $0.id, name: $0.name ?? $0.bundleName ?? $0.id, system: $0.type == "System") }
        } else {
            source = DynamicApps.userApps.map { Row(id: $0.id, name: $0.name, system: false) }
        }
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
                Text(inventory?.fresh == true ? (inventory?.partial == true ? "Partial current device inventory." : "Current device inventory.") : "Cached names only. Start the local device connection to refresh.")
            }
            Section("Installed Apps") {
                if rows.isEmpty {
                    Text("No matching apps. Refresh after connecting to this iPhone.")
                        .foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    NavigationLink {
                        AppRoutineProfile(bundle: row.id, name: row.name, openRoutine: openRoutine)
                    } label: {
                        HStack {
                            Image(systemName: "app")
                            VStack(alignment: .leading) {
                                Text(verbatim: row.name)
                                Text(verbatim: row.id).font(.caption).foregroundStyle(.secondary)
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
        .searchable(text: $query, prompt: "Search installed apps")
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
    @AppStorage private var favorite: Bool
    @AppStorage private var playback: Bool
    @AppStorage private var notes: String
    @State private var selectedSkill: String?
    @State private var confirming = false

    init(bundle: String, name: String, openRoutine: @escaping (String, String) -> Void) {
        self.bundle = bundle
        self.name = name
        self.openRoutine = openRoutine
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
