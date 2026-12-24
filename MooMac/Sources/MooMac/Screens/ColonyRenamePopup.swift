import AppKit
import SwiftUI

// Popup de renombre de sistema: validación del original (PopupRenameSystem.swf), con la ventana del kit.
struct ColonyRenamePopup: View {
    @ObservedObject var store: GameStore
    let colony: ColonyViewDto
    let onRenamed: (ColonyViewDto) -> Void
    let onClose: () -> Void

    @State private var inputText = ""
    @State private var previewName: String

    @State private var nameExists = false
    @State private var canConfirm = false
    @State private var isChecking = false
    @State private var isSubmitting = false
    @State private var inlineError: String?
    @State private var isInputFocused = false
    @State private var didDismiss = false
    @State private var debounceTask: Task<Void, Never>?

    init(
        store: GameStore,
        colony: ColonyViewDto,
        onRenamed: @escaping (ColonyViewDto) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.store = store
        self.colony = colony
        self.onRenamed = onRenamed
        self.onClose = onClose
        _previewName = State(initialValue: colony.name)
        _inputText = State(initialValue: colony.starName)
    }

    /// Un menú o la carga por encima del popup (el popup queda tapado y deshabilitado).
    private var tapado: Bool { store.menuRoute != nil || store.loadingOverlay != nil }

    var body: some View {
        MooPopup(title: "Rename system", onCancel: dismiss) {
            VStack(alignment: .leading, spacing: 8) {
                RenameSystemTextField(
                    text: $inputText,
                    maxLength: 15,
                    enabled: !tapado,   // Cargar o el menú de pausa encima: el campo suelta el foco y Esc/Return no llegan al popup
                    onFocusChange: { isInputFocused = $0 },
                    onTextChanged: { schedulePreviewCheck(for: $0) },
                    onSubmit: { handleReturnKey() },
                    onCancel: { dismiss() }
                )
                .padding(.horizontal, 10)
                .frame(height: 28)
                .mooField(focused: isInputFocused)
                Text(nameExists ? "Name already exists!" : inlineError ?? " ").foregroundStyle(Moo.danger).lineLimit(2)
                Text("New colony name")
                Text(previewName).font(Moo.title(16)).textCase(.uppercase).foregroundStyle(Moo.text).lineLimit(1)
            }
        } buttons: {
            MooButton("Cancel", key: .escape, action: dismiss).disabled(isSubmitting)
            MooButton("Rename", .primary, key: .return, action: confirmRename).disabled(!canConfirm || isSubmitting)
        }
        .onDisappear {
            debounceTask?.cancel()
            debounceTask = nil
        }
    }

    // MARK: - Lógica de vista previa (debounce 0,2 s) y confirmación

    private func schedulePreviewCheck(for newText: String) {
        debounceTask?.cancel()
        inlineError = nil
        canConfirm = false

        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            nameExists = false
            isChecking = false
            previewName = colony.name
            return
        }

        isChecking = true
        debounceTask = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            do {
                let dto = try await store.colonyPreviewRenameSystem(colonyId: colony.id, newName: newText)
                guard !Task.isCancelled, inputText == newText else { return }
                previewName = dto.previewName
                nameExists = dto.nameExists
                canConfirm = dto.canConfirm
                isChecking = false
            } catch {
                guard !Task.isCancelled, inputText == newText else { return }
                isChecking = false
                canConfirm = false
                inlineError = error.localizedDescription
            }
        }
    }

    private func handleReturnKey() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSubmitting else { return }
        if trimmed == colony.starName { dismiss(); return }   // sin cambios
        if canConfirm && !nameExists && !isChecking {
            confirmRename()
            return
        }
        // Si el usuario apretó Return antes de cumplirse el debounce de 0,2 s, validamos al instante.
        guard !nameExists else { return }
        debounceTask?.cancel()
        isSubmitting = true
        Task {
            do {
                let check = try await store.colonyPreviewRenameSystem(colonyId: colony.id, newName: inputText)
                previewName = check.previewName
                nameExists = check.nameExists
                canConfirm = check.canConfirm
                isChecking = false
                guard check.canConfirm else {
                    isSubmitting = false
                    return
                }
                let updated = try await store.colonyRenameSystem(colonyId: colony.id, newName: trimmed)
                isSubmitting = false
                onRenamed(updated)
                dismiss()
            } catch {
                isSubmitting = false
                inlineError = error.localizedDescription
            }
        }
    }

    private func confirmRename() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, canConfirm, !nameExists, !isSubmitting else { return }
        debounceTask?.cancel()
        isSubmitting = true
        inlineError = nil
        Task {
            do {
                let updated = try await store.colonyRenameSystem(colonyId: colony.id, newName: trimmed)
                isSubmitting = false
                onRenamed(updated)
                dismiss()
            } catch {
                isSubmitting = false
                let msg = error.localizedDescription
                if msg.localizedCaseInsensitiveContains("already exists") {
                    nameExists = true
                    canConfirm = false
                } else {
                    inlineError = msg
                }
            }
        }
    }

    private func dismiss() {
        guard !didDismiss else { return }
        didDismiss = true
        debounceTask?.cancel()
        onClose()
    }
}

// MARK: - Campo de texto nativo con foco automático, Return y Escape aislados

private struct RenameSystemTextField: NSViewRepresentable {
    @Binding var text: String
    let maxLength: Int
    let enabled: Bool
    let onFocusChange: (Bool) -> Void
    let onTextChanged: (String) -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> FocusAwareTextField {
        let tf = FocusAwareTextField()
        tf.isBordered = false
        tf.drawsBackground = false
        tf.focusRingType = .none
        tf.isEditable = true
        tf.isSelectable = true
        tf.usesSingleLineMode = true
        tf.lineBreakMode = .byTruncatingTail
        tf.font = NSFont(name: FontBook.bodyName(.regular), size: 13) ?? NSFont.systemFont(ofSize: 13)
        tf.textColor = .white
        tf.stringValue = text
        tf.delegate = context.coordinator
        tf.onFocusChanged = { focused in
            onFocusChange(focused)
        }
        context.coordinator.requestInitialFocus(on: tf)
        return tf
    }

    func updateNSView(_ nsView: FocusAwareTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if !enabled {
            // Tapado por un menú: el editor del campo seguiría siendo el firstResponder y recibiría Esc y Return
            if nsView.currentEditor() != nil { nsView.window?.makeFirstResponder(nil) }
            context.coordinator.didRequestFocus = false   // al destaparse vuelve a tomar el foco
            return
        }
        if !context.coordinator.didRequestFocus, nsView.window != nil {
            context.coordinator.requestInitialFocus(on: nsView)
        }
    }

    final class FocusAwareTextField: NSTextField {
        var onFocusChanged: ((Bool) -> Void)?

        override func becomeFirstResponder() -> Bool {
            let ok = super.becomeFirstResponder()
            if ok {
                if let editor = currentEditor() as? NSTextView {
                    editor.insertionPointColor = NSColor(srgbRed: 0.086, green: 0.973, blue: 0.847, alpha: 1.0)
                }
                onFocusChanged?(true)
            }
            return ok
        }

        override func textDidEndEditing(_ notification: Notification) {
            super.textDidEndEditing(notification)
            onFocusChanged?(false)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: RenameSystemTextField
        var didRequestFocus = false

        init(_ parent: RenameSystemTextField) {
            self.parent = parent
        }

        func requestInitialFocus(on textField: NSTextField, intentos: Int = 20) {
            guard !didRequestFocus else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + (intentos < 20 ? 0.1 : 0)) { [weak textField] in
                guard let tf = textField else { return }
                // Sin animación de entrada el campo puede no tener ventana todavía y nada vuelve a pedir el foco: reintenta
                guard let win = tf.window else {
                    if intentos > 0 { self.requestInitialFocus(on: tf, intentos: intentos - 1) }
                    return
                }
                self.didRequestFocus = true
                win.makeKey()
                win.makeFirstResponder(tf)
                if let editor = tf.currentEditor() as? NSTextView {
                    editor.insertionPointColor = NSColor(srgbRed: 0.086, green: 0.973, blue: 0.847, alpha: 1.0)
                    editor.selectedRange = NSRange(location: 0, length: tf.stringValue.utf16.count)
                }
            }
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let tf = obj.object as? NSTextField else { return }
            // Con una tecla muerta o un método de entrada a medio componer (´ + a = á) no se toca el texto
            if (tf.currentEditor() as? NSTextView)?.hasMarkedText() == true { return }
            let filtered = Self.sanitize(tf.stringValue, maxLength: parent.maxLength)
            if filtered != tf.stringValue {
                // Conserva el cursor donde estaba, descontando lo que se quitó
                let caret = tf.currentEditor()?.selectedRange.location ?? filtered.utf16.count
                let removed = tf.stringValue.utf16.count - filtered.utf16.count
                tf.stringValue = filtered
                if let editor = tf.currentEditor() {
                    editor.selectedRange = NSRange(location: max(0, min(filtered.utf16.count, caret - removed)), length: 0)
                }
            }
            if parent.text != filtered {
                parent.text = filtered
                parent.onTextChanged(filtered)
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard parent.enabled else { return true }   // tapado: ni Return ni Esc actúan
            if commandSelector == #selector(NSResponder.insertNewline(_:))
                || commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))
            {
                parent.onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onCancel()
                return true
            }
            return false
        }

        private static func sanitize(_ raw: String, maxLength: Int) -> String {
            // Permite letras, números y espacios (igual que txtNameInput.restrict + soporte latino), máx. 15 caracteres
            let cleaned = raw.precomposedStringWithCanonicalMapping.filter { ch in
                ch == " " || ch.isLetter || ch.isNumber
            }
            if cleaned.count <= maxLength { return cleaned }
            return String(cleaned.prefix(maxLength))
        }
    }
}
