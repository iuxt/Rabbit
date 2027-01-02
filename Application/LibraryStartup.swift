import SwiftUI

/// One attempt shared by all windows. A failed open must never reset the
/// library or clear the playback snapshot as if it were an empty library.
@MainActor
final class LibraryStartup: ObservableObject {
    static let shared = LibraryStartup()

    @Published private(set) var coordinator: AppCoordinator?
    @Published private(set) var failure: String?
    private var opening: Task<AppCoordinator, Error>?

    private init() { open() }

    /// An intent can run before SwiftUI has mounted the first window.
    /// Join that same open attempt, including its failure and explicit retries.
    func readyCoordinator() async throws -> AppCoordinator {
        guard let opening else { throw CocoaError(.fileReadUnknown) }
        return try await opening.value
    }

    func open() {
        guard opening == nil || failure != nil else { return }
        failure = nil
        opening = Task {
            do {
                let (database, folders) = try await Task.detached(priority: .userInitiated) {
                    let database = try DatabaseManager()
                    return (database, try database.readFolders())
                }.value
                let opened = AppCoordinator(databaseManager: database, initialFolders: folders)
                coordinator = opened
                return opened
            } catch {
                Logger.critical("Failed to open library: \(error)")
                failure = error.localizedDescription
                throw error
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
