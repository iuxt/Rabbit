import AppKit
import Combine

extension Notification.Name {
    static let dismissSettingsForUpdate = Notification.Name("DismissSettingsForUpdate")
}

/// Sparkle asks only once. Recheck both conditions whenever a save or sheet finishes.
@MainActor
final class UpdateRelaunch {
    private var sheetDismissal: AnyCancellable?

    func postponeIfNeeded(_ installHandler: @escaping () -> Void) -> Bool {
        let resume = { [weak self] in
            guard let self, !self.postponeIfNeeded(installHandler) else { return }
            installHandler()
        }
        if TrackMetadataEditorViewModel.postponeWhileSaving(resume) { return true }

        // macOS can ignore Sparkle's quit request until the sheet has detached.
        // Only Settings dismisses automatically. Leave any editor to the user.
        guard let window = NSApp.windows.first(where: { $0.attachedSheet != nil }) else { return false }
        let center = NotificationCenter.default
        sheetDismissal = center.publisher(for: NSWindow.didEndSheetNotification, object: window)
            .first()
            .receive(on: DispatchQueue.main)
            .sink { _ in resume() }
        center.post(name: .dismissSettingsForUpdate, object: nil)
        return true
    }
}
