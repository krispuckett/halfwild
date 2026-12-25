import SwiftUI

/// Renaming a thread in a glass card like the icon card. The system alert drew its
/// text field wider than the alert and opened it empty (an iOS 27 beta).
/// This one opens on the current name, all of it selected, so typing replaces it.
struct RenameCard: View {
    /// The name as it stands: the thread's title.
    let current: String
    var fieldLabel = "Thread name"
    let save: (String) -> Void
    let close: () -> Void

    init(thread: ThreadSummary, save: @escaping (String) -> Void, close: @escaping () -> Void) {
        self.init(current: thread.title, save: save, close: close)
    }

    init(current: String, fieldLabel: String = "Thread name", save: @escaping (String) -> Void, close: @escaping () -> Void) {
        self.current = current
        self.fieldLabel = fieldLabel
        // The keyboard goes down with the card. Left to notice its field had gone, it stayed up over
        // nothing for half a second after.
        self.save = { RootView.dropKeyboard(); save($0) }
        self.close = { RootView.dropKeyboard(); close() }
    }

    @State private var title = ""
    @State private var selection: TextSelection?
    @FocusState private var focused: Bool

    private var canSave: Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != current
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.001)
                .ignoresSafeArea()
                .onTapGesture(perform: close)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Rename")
                        .font(.system(.headline, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 36, height: 36)
                            .background(Theme.panelWash, in: .circle)
                            .frame(width: 44, height: 44)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    // The 44pt tap frame is 4 wider than the circle each side; it overhangs the
                    // card's padding by that 4 so the circle itself sits on the same wall as the
                    // title and the field.
                    .padding(.trailing, -4)
                    .padding(.top, -4)
                    .accessibilityLabel("Cancel")
                }
                HStack(spacing: 6) {
                    TextField("Name", text: $title, selection: $selection, prompt: Text("Name").foregroundStyle(Theme.quiet))
                        .font(.body)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit { if canSave { save(title) } }
                        .padding(.vertical, 15)
                        .accessibilityLabel(fieldLabel)
                    Button {
                        save(title)
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(canSave ? Theme.paper : Theme.quiet)
                            .frame(width: 40, height: 40)
                            .background(canSave ? Theme.accent : Theme.panelLine, in: .circle)
                            .frame(width: 44, height: 44)
                            .contentShape(.circle)
                    }
                    .buttonStyle(PressStyle())
                    .disabled(!canSave)
                    .accessibilityLabel("Save name")
                }
                .padding(.leading, 16)
                .padding(.trailing, 4)
                .background(Theme.panelWash, in: .capsule)
            }
            .padding(20)
            .glassEffect(.regular.tint(Theme.paper.opacity(0.35)), in: .rect(cornerRadius: Theme.Radius.panel))
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .foregroundStyle(Theme.ink)
        .onAppear {
            title = current
            focused = true
        }
        // Select it all once the field has focus (set before, the field drops it).
        .task {
            try? await Task.sleep(for: .milliseconds(250))
            selection = TextSelection(range: title.startIndex..<title.endIndex)
        }
    }
}
