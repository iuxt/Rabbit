//
// AutomationManager class
//
// Process-wide command facade that exposes Rabbit's playback to system
// automation (App Intents / Shortcuts / Siri). The App Intents adapters call
// into this single surface instead of touching managers directly; it resolves
// the live managers off `AppCoordinator.shared` and runs every mutation on the
// main actor. Domain logic is split across `AM*` extension files (AMTransport,
// AMContent, AMQuery), mirroring the manager-pattern layout used elsewhere.
//
// Managers are owned by `AppCoordinator` (not global singletons), so an intent's
// `perform()` cannot read them from the SwiftUI environment. The accessors below
// reach the running coordinator instead; transport commands may no-op while launching.
// Content commands and entity lookups always join the shared startup attempt.
//

import Foundation

@MainActor
final class AutomationManager {
    static let shared = AutomationManager()

    private init() {}

    var playback: PlaybackManager? { AppCoordinator.shared?.playbackManager }
    var playlist: PlaylistManager? { AppCoordinator.shared?.playlistManager }

    /// Bound the caller's wait even when a shared database or folder task
    /// cannot be interrupted. Only reads belong here. Queue mutations happen
    /// after a result is delivered, never in a late or cancelled lookup.
    static func readLibrary<Value>(
        timeout: Duration = .seconds(10),
        _ read: @escaping @MainActor (AppCoordinator) async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let (stream, result) = AsyncThrowingStream<Value, Error>.makeStream()
        let lookup = Task {
            do {
                let coordinator = try await LibraryStartup.shared.readyCoordinator()
                try Task.checkCancellation()
                guard await coordinator.libraryManager.waitForFolderLocations() else {
                    throw AutomationLibraryError.unavailable
                }
                try Task.checkCancellation()
                result.yield(try await read(coordinator))
                result.finish()
            } catch {
                result.finish(throwing: error)
            }
        }
        let deadline = Task {
            try await Task.sleep(for: timeout)
            result.finish(throwing: AutomationLibraryError.timedOut)
        }
        defer {
            lookup.cancel()
            deadline.cancel()
        }
        for try await value in stream {
            try Task.checkCancellation()
            return value
        }
        throw CancellationError()
    }
}

enum AutomationLibraryError: LocalizedError {
    case unavailable, timedOut, noTracks

    var errorDescription: String? {
        switch self {
        case .unavailable: String(appLocalized: "Could not open the music library")
        case .timedOut: String(appLocalized: "Timed out waiting for the music library. Please try again.")
        case .noTracks: String(appLocalized: "No tracks found")
        }
    }
}
