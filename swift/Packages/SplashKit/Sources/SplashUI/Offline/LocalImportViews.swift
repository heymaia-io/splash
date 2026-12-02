import KomgaAPI
import SplashOffline
import SwiftUI

/// Settings › App › Import. Explains how to copy comics into the Import folder, runs the import and links to the
/// files that were not imported.
struct LocalImportView: View {
    let controller: LocalImportController

    var body: some View {
        List {
            Section("Copy comics") {
                Text("Connect the iPad to your Mac. In Finder, select the iPad, open the Files tab, open Splash and copy "
                    + "your library folders into Import. You can also use the Files app: On My iPad › Splash › Import. "
                    + "Keep the folder layout the same as on your server.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section("Waiting in Import") {
                LabeledContent("Files", value: "\(controller.pendingCount)")
                LabeledContent(
                    "Size",
                    value: ByteCountFormatter.string(fromByteCount: controller.pendingBytes, countStyle: .file))
            }

            Section {
                if controller.isRunning {
                    runningRows
                } else {
                    Button("Scan and import") { controller.start() }
                        .disabled(controller.pendingCount == 0 || controller.isBlockedByOfflineMode)
                    if controller.isBlockedByOfflineMode {
                        Text("Turn off offline mode to import. Matching needs the server.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                if let error = controller.lastError {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            } footer: {
                Text("Files that match a book on the server are moved into your downloads. Keep the app open until "
                    + "the import finishes; you can run it again to pick up the rest.")
            }

            if let run = controller.report.lastRun {
                Section("Last import") {
                    LabeledContent("Imported", value: "\(run.imported)")
                    LabeledContent("Already downloaded", value: "\(run.alreadyDownloaded)")
                    LabeledContent("Duplicates", value: "\(run.duplicates)")
                    LabeledContent("Not on the server", value: "\(run.unmatched)")
                    LabeledContent("Failed", value: "\(run.failed)")
                }
            }

            if !controller.report.entries.isEmpty {
                Section {
                    NavigationLink {
                        LocalImportReportView(controller: controller)
                    } label: {
                        Label("Files left in Import (\(controller.report.entries.count))", systemImage: "doc.on.doc")
                    }
                }
            }
        }
        .navigationTitle("Import")
        .task { await controller.refresh() }
    }

    @ViewBuilder private var runningRows: some View {
        if let progress = controller.progress, progress.total > 0 {
            ProgressView(value: Double(progress.completed), total: Double(progress.total)) {
                Text(title(for: progress.phase))
            }
        } else {
            ProgressView { Text(title(for: controller.progress?.phase ?? .scanning)) }
        }
        Button("Cancel", role: .destructive) { controller.cancel() }
    }

    private func title(for phase: LocalImportService.Phase) -> String {
        switch phase {
        case .scanning: "Scanning the Import folder"
        case .listingServer: "Reading the server library"
        case .hashing: "Matching files"
        case .importing: "Importing"
        }
    }
}

/// The files still in Import, with why each was not imported. Files that can be read are opened in the reader
/// without being treated as downloads.
struct LocalImportReportView: View {
    let controller: LocalImportController
    @Environment(\.openReader) private var openReader

    var body: some View {
        List {
            ForEach(controller.report.entries) { entry in
                Button { open(entry) } label: {
                    LocalImportRow(entry: entry)
                }
                .disabled(!entry.canView)
            }
        }
        .navigationTitle("Left in Import")
    }

    private func open(_ entry: LocalImportEntry) {
        Task {
            guard let request = await controller.readRequest(for: entry) else { return }
            openReader(request)
        }
    }
}

private struct LocalImportRow: View {
    let entry: LocalImportEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text((entry.relativePath as NSString).lastPathComponent)
                .font(.body)
            if let folder = folder {
                Text(folder).font(.caption).foregroundStyle(.secondary)
            }
            Text(status).font(.footnote).foregroundStyle(statusColor)
        }
    }

    private var folder: String? {
        let parent = (entry.relativePath as NSString).deletingLastPathComponent
        return parent.isEmpty ? nil : parent
    }

    private var status: String {
        if !entry.canView {
            return "Can't open in Splash: this format is not supported yet."
        }
        switch entry.outcome {
        case .alreadyDownloaded(let title): return "Already downloaded: \(title)"
        case .duplicate(let original): return "Duplicate of \(original)"
        case .unmatched(.noServerMatch): return "No book on the server has this size."
        case .unmatched(.differentFileOnServer(let title)): return "The server has a different file for \(title)."
        case .failed(let message): return "Could not import: \(message)"
        }
    }

    private var statusColor: Color {
        if case .failed = entry.outcome { return .red }
        return .secondary
    }
}
