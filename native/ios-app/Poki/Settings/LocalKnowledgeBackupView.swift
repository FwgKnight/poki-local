import SwiftUI
import UniformTypeIdentifiers

// Turn 14 iOS knowledge backup UI (source only, IMPLEMENTED_UNVERIFIED).
// Export goes through the Files document picker (fileExporter), so the zip survives app deletion.
// The whole screen is behind `poki.local.knowledge.enabled`, default off.

struct KnowledgeBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.zip] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct LocalKnowledgeBackupView: View {
    @State private var exportData: Data?
    @State private var exportFileName = "Poki-Knowledge-Backup"
    @State private var exporterShown = false
    @State private var importerShown = false
    @State private var passphrase = ""
    @State private var message = "Export creates Poki-Knowledge-Backup.zip in the Files app. Secrets are refused."

    private func store() -> LocalMemoryStore {
        LocalMemoryStore(persistence: DefaultsMemoryPersistence(defaults: .standard))
    }

    private func makeExport() {
        let store = self.store()
        do {
            try store.reload()
            let pass = passphrase.isEmpty ? nil : passphrase
            let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
            exportData = try LocalKnowledgeArchive.export(store: store, selection: .all, build: build,
                                                          platform: "ios", passphrase: pass, now: Date())
            exporterShown = true
            message = pass == nil ? "Ready to save Poki-Knowledge-Backup.zip." : "Ready to save an encrypted Poki-Knowledge-Backup.zip."
        } catch let error as KnowledgeArchiveError {
            message = "Export refused: \(error)."
        } catch {
            message = "Export failed."
        }
    }

    private func importArchive(_ result: Result<URL, Error>) {
        switch result {
        case .failure:
            message = "No file selected."
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let store = self.store()
                try store.reload()
                let pass = passphrase.isEmpty ? nil : passphrase
                let report = try LocalKnowledgeArchive.restore(into: store, data: data, mode: .merge,
                                                              selection: .all, passphrase: pass)
                message = "Imported \(report.imported) records (\(report.added) new, \(report.replaced) replaced). \(report.unapprovedSkills) skills or macros need your approval before use."
            } catch {
                message = "Import refused: the backup is invalid, protected by another passphrase, or contains secrets."
            }
        }
    }

    var body: some View {
        Form {
            Section {
                Button("Export knowledge backup") { makeExport() }
                    .accessibilityIdentifier("knowledge.export")
                Button("Import knowledge backup") { importerShown = true }
                    .accessibilityIdentifier("knowledge.import")
                SecureField("Optional passphrase", text: $passphrase)
                    .accessibilityIdentifier("knowledge.passphrase")
            } header: {
                Text("Backup file")
            } footer: {
                Text(message)
            }
            Section {
                Text("Backups include records, profiles, strategies, macros, model configs, datasets and benchmark results. Tokens, passwords, cookies, certificates and signing data are refused. Imported skills and macros do not run or get permissions until you approve them.")
                    .font(.footnote)
            }
        }
        .navigationTitle("Knowledge Backup")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $exporterShown,
                      document: exportData.map { KnowledgeBackupDocument(data: $0) },
                      contentType: .zip,
                      defaultFilename: exportFileName) { result in
            switch result {
            case .success: message = "Saved to the Files app."
            case .failure: message = "Save was cancelled or failed."
            }
        }
        .fileImporter(isPresented: $importerShown, allowedContentTypes: [.zip], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls): if let url = urls.first { importArchive(.success(url)) }
            case .failure(let error): importArchive(.failure(error))
            }
        }
    }
}
