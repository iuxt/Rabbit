import SwiftUI

/// One attempt shared by all windows. A failed open must never reset the
/// library or clear the playback snapshot as if it were an empty library.
@MainActor
final class LibraryStartup: ObservableObject {
    @Published private(set) var coordinator: AppCoordinator?
    @Published private(set) var failure: String?
    private var opening = false

    init() { open() }

    func open() {
        guard !opening, coordinator == nil else { return }
        opening = true
        failure = nil
        Task {
            defer { opening = false }
            do {
                let (database, folders) = try await Task.detached(priority: .userInitiated) {
                    let database = try DatabaseManager()
                    return (database, try database.readFolders())
                }.value
                coordinator = AppCoordinator(databaseManager: database, initialFolders: folders)
            } catch {
                Logger.critical("Failed to open library: \(error)")
                failure = error.localizedDescription
            }
        }
    }
}

struct LibraryStartupView: View {
    @ObservedObject var startup: LibraryStartup

    var body: some View {
        VStack(spacing: 16) {
            if let failure = startup.failure {
                Image(systemName: "externaldrive.badge.exclamationmark").font(.largeTitle)
                Text("Could not open the music library").font(.headline)
                Text(verbatim: failure).foregroundStyle(.secondary).textSelection(.enabled)
                    .multilineTextAlignment(.center).frame(maxWidth: 480)
                HStack {
                    Button("Quit") { NSApp.terminate(nil) }
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([AppDataPaths.current.database])
                    }
                    Button("Retry") { startup.open() }.keyboardShortcut(.defaultAction)
                }
            } else {
                ProgressView("Opening music library…")
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
