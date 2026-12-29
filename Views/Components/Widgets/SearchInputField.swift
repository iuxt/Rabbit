import SwiftUI
import AppKit

final class LibrarySearchField: NSSearchField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let editor = currentEditor(), window?.firstResponder === editor,
              isEditingShortcut(event) else {
            return super.performKeyEquivalent(with: event)
        }

        // Let AppKit interpret the actual event, including selection and marked text.
        editor.keyDown(with: event)
        return true
    }

    private func isEditingShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags == .command {
            return event.specialKey == .leftArrow || event.specialKey == .rightArrow
        }

        let modifiers = flags.subtracting(.shift)
        switch event.specialKey {
        case .leftArrow, .rightArrow, .upArrow, .downArrow:
            return modifiers == .option || modifiers == .control
        default:
            break
        }

        guard let key = event.charactersIgnoringModifiers?.lowercased(), key.count == 1 else { return false }
        switch modifiers {
        case .option:
            // Option can insert a character or start a dead-key sequence.
            return event.specialKey == nil
        case .control:
            let bindings = flags.contains(.shift) ? "abefnpv" : "abdefhklnoptvy"
            return bindings.contains(key)
        case [.control, .option]:
            return key == "b" || key == "f"
        default:
            return false
        }
    }
}

struct SearchInputField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var fontSize: CGFloat
    var shouldFocus: Bool = false
    
    init(
        text: Binding<String>,
        placeholder: String = String(appLocalized: "Search..."),
        fontSize: CGFloat = 12,
        shouldFocus: Bool = false
    ) {
        self._text = text
        self.placeholder = placeholder
        self.fontSize = fontSize
        self.shouldFocus = shouldFocus
    }
    
    func makeNSView(context: Context) -> NSSearchField {
        let searchField = LibrarySearchField()
        searchField.placeholderString = placeholder
        searchField.delegate = context.coordinator
        searchField.bezelStyle = .roundedBezel
        searchField.controlSize = fontSize <= 11 ? .mini : .small
        searchField.focusRingType = .default
        searchField.font = .systemFont(ofSize: fontSize)
        searchField.wantsLayer = true
        searchField.layer?.shadowOpacity = 0
        
        return searchField
    }
    
    func updateNSView(_ nsView: NSSearchField, context: Context) {
        context.coordinator.parent = self
        // Reassigning stringValue during editing can disturb the field editor's
        // selection and the marked text used by Chinese/Japanese input methods.
        if nsView.stringValue != text,
           (nsView.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            nsView.stringValue = text
        }
        nsView.placeholderString = placeholder
        
        if shouldFocus != context.coordinator.lastFocusState {
            context.coordinator.lastFocusState = shouldFocus
            if shouldFocus {
                DispatchQueue.main.async {
                    nsView.window?.makeFirstResponder(nsView)
                }
            }
        }
        
        // Handle focus resignation
        if context.coordinator.shouldResignFirstResponder {
            nsView.window?.makeFirstResponder(nil)
            context.coordinator.shouldResignFirstResponder = false
        }
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
    
    class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: SearchInputField
        var shouldResignFirstResponder = false
        var lastFocusState = false
        
        init(_ parent: SearchInputField) {
            self.parent = parent
        }
        
        func controlTextDidChange(_ obj: Notification) {
            if let searchField = obj.object as? NSSearchField {
                parent.text = searchField.stringValue
            }
        }
        
        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            // Handle Escape key to clear focus
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                shouldResignFirstResponder = true
                return true
            }
            return false
        }
    }
}

// MARK: - Preview
#Preview {
    @Previewable @State var searchText = ""
    
    VStack(spacing: 20) {
        SearchInputField(
            text: $searchText,
            placeholder: String(appLocalized: "Search library..."),
            fontSize: 12
        )
        .frame(width: 280)
        
        Text("Search text: \(searchText)")
            .foregroundColor(.secondary)
    }
    .padding()
    .frame(width: 400, height: 200)
}
