import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum AttachMode: Equatable {
    case closed, menu, photos
}

/// Glass that grows out of the composer's field into a menu, then into the photo panel.
/// Menu and panel share one glassEffectID inside the composer's container, so
/// the second step is a morph of the same piece of glass.
struct AttachSurface: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Binding var mode: AttachMode
    @Binding var attachments: [PendingAttachment]
    /// Owned by the composer so the grid's checkmarks survive the panel closing.
    @Binding var selection: [PhotosPickerItem]
    let glass: Namespace.ID
    let fullWidth: CGFloat
    /// From the header to the message bar: the most the photos can be.
    let room: CGFloat
    let openCamera: () -> Void
    let openFiles: () -> Void
    /// A photo pasted from the menu.
    let paste: ([PastedPhoto]) -> Void
    /// A picked photo is in the tray: its words are read next.
    let landed: (PendingAttachment) -> Void

    @State private var showsLibrary = false
    /// Set as the photos open and kept, so the grid holds still while photos land in the bar.
    @State private var gridHeight: CGFloat = 360
    /// Read each time the menu shows. hasImages only detects, so it never raises the paste
    /// banner; the row shows only when there's a picture to paste.
    @State private var canPaste = UIPasteboard.general.hasImages

    /// Camera was tapped with access off: the row says so, until the menu closes.
    @State private var cameraOff = false

    private let menuWidth: CGFloat = 250

    /// The grid's share of the six photos the server takes: camera and file photos count too.
    private var pickerLimit: Int {
        max(1, PendingAttachment.maxPhotos - attachments.filter { $0.isPhoto && $0.pickerID == nil }.count)
    }

    var body: some View {
        // In a stack, so the glass below is one piece whichever is in it. On a Group each had its own: the
        // menu went in one frame, and the photos came up through the message bar at full size.
        ZStack(alignment: .topLeading) {
            if mode == .photos { photos } else { menu }
        }
        .frame(width: mode == .photos ? fullWidth : menuWidth, alignment: .leading)
        // Square, not the panel's round corners: with a round clip around it, iOS's photo grid took no taps.
        .clipped()
        .foregroundStyle(Theme.ink)
        .glassEffect(.regular.tint(colorScheme == .dark ? .black.opacity(0.12) : Theme.paper.opacity(0.35)),
                     in: .rect(cornerRadius: Theme.Radius.panel))
        .glassEffectID("attach", in: glass)
        .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
        .onChange(of: selection) { _, items in sync(items) }
        // The shared library, as the inline grid uses: without it items come back with no
        // identifier, and sync skips them, so photos picked here never attached.
        .photosPicker(isPresented: $showsLibrary, selection: $selection, maxSelectionCount: pickerLimit,
                      selectionBehavior: .continuousAndOrdered, matching: .images, photoLibrary: .shared())
    }

    // MARK: Menu

    private var menu: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Only what this server takes: photos, files, or both.
            if model.has(.images) {
                if cameraOff {
                    cameraNote
                } else {
                    row("Camera", systemImage: "camera", enabled: UIImagePickerController.isSourceTypeAvailable(.camera)) {
                        // With access off the camera opened on black, and nothing said why.
                        if CameraAccess.isOff() {
                            withAnimation(reduceMotion ? nil : Theme.panelExpand) { cameraOff = true }
                        } else {
                            mode = .closed
                            openCamera()
                        }
                    }
                }
                row("Photos", systemImage: "photo.on.rectangle") {
                    // Less on a small iPhone: with photos picked, the bar under it grew and pushed the panel up
                    // over the thread's name and the clock. 60 and 8 for what's over and under the grid.
                    let tray = attachments.isEmpty ? AttachmentTray.height : 0
                    gridHeight = min(360, max(200, room - tray - 60 - 8))
                    withAnimation(reduceMotion ? nil : Theme.panelExpand) { mode = .photos }
                }
            }
            if model.has(.files) {
                row("Files", systemImage: "paperclip") {
                    mode = .closed
                    openFiles()
                }
            }
            if canPaste, model.has(.images) { pasteRow }
        }
        .padding(10)
        .onAppear { canPaste = UIPasteboard.general.hasImages }
    }

    private var cameraNote: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(CameraAccess.words).font(.body).foregroundStyle(Theme.quiet)
                .fixedSize(horizontal: false, vertical: true)
            OpenSettingsButton()
        }
        // As the scanner has it, so the button's words fit the menu.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 8)
        .padding(.top, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Paste, one tap away when a picture's on the pasteboard. The system's own paste control,
    /// so the picture comes across without the "pasted from" banner; it's the one row whose
    /// word the system writes. Into the tray as if picked, up to its six.
    private var pasteRow: some View {
        PasteButton(payloadType: PastedPhoto.self) { pasted in
            Task { @MainActor in
                mode = .closed
                paste(pasted)
            }
        }
        .labelStyle(.titleAndIcon)
        .buttonBorderShape(.capsule)
        .tint(Theme.panelWash)
        .padding(.horizontal, 8)
        .frame(minHeight: 52)
    }

    private func row(_ title: String, systemImage: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 17))
                    .frame(width: 40, height: 40)
                    .background(Theme.panelWash, in: .circle)
                Text(title).font(.body)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }

    // MARK: Photos

    private var photos: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    withAnimation(reduceMotion ? nil : Theme.panelExpand) { mode = .menu }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .background(Theme.panelWash, in: .circle)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Back")
                Spacer()
                Text("Photos").font(.system(.headline, weight: .semibold))
                Spacer()
                Button("All photos") { showsLibrary = true }
                    .font(.system(.subheadline, weight: .medium))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 36)
                    .background(Theme.panelWash, in: .capsule)
                    .frame(minHeight: 44)
                    .buttonStyle(PressStyle())
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 6)
            // As the system's own bars do: larger, "All photos" was cut short on a small iPhone.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)

            // Apple's picker, inline: out of process, so no photo-library permission is asked.
            PhotosPicker(selection: $selection, maxSelectionCount: pickerLimit, selectionBehavior: .continuousAndOrdered,
                         matching: .images, photoLibrary: .shared()) {
                EmptyView()
            }
            .photosPickerStyle(.inline)
            .photosPickerDisabledCapabilities([.search, .collectionNavigation, .stagingArea, .selectionActions])
            .photosPickerAccessoryVisibility(.hidden, edges: .all)
            .frame(height: gridHeight)
            .clipShape(.rect(cornerRadius: Theme.Radius.panel - 8))
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
        .transition(.opacity)
    }

    /// The grid is the source of truth for photos picked there; other attachments stay.
    private func sync(_ items: [PhotosPickerItem]) {
        let wanted = Set(items.compactMap(\.itemIdentifier))
        attachments.removeAll { $0.pickerID != nil && !wanted.contains($0.pickerID!) }
        let have = Set(attachments.compactMap(\.pickerID))
        for item in items {
            guard let id = item.itemIdentifier, !have.contains(id) else { continue }
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                let attachment = await PendingAttachment.photo(from: data, pickerID: id)
                guard selection.contains(where: { $0.itemIdentifier == id }),
                      !attachments.contains(where: { $0.pickerID == id }) else { return }
                guard let attachment, attachments.filter(\.isPhoto).count < PendingAttachment.maxPhotos else {
                    // Unchecked, so Send doesn't wait for a photo that isn't coming.
                    selection.removeAll { $0.itemIdentifier == id }
                    model.say(attachment == nil ? "Couldn't load that photo" : "Only \(PendingAttachment.maxPhotos) photos at a time")
                    return
                }
                withAnimation(reduceMotion ? nil : Theme.spring) { attachments.append(attachment) }
                landed(attachment)
            }
        }
    }
}

/// Thumbnails of what's about to be sent, inside the composer's field.
struct AttachmentTray: View {
    /// A thumbnail and the space over it.
    static let height: CGFloat = 76
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var attachments: [PendingAttachment]
    var onRemove: (PendingAttachment) -> Void = { _ in }
    @State private var width: CGFloat = 0

    /// A tile is 64 points. When they don't all fit they draw in, so half of the next one shows at the edge.
    static func tile(_ count: Int, in width: CGFloat) -> CGFloat {
        guard width > 0, CGFloat(count) * 72 - 8 + 28 > width else { return 64 }
        return min(64, max(44, ((width - 14 - 5 * 8) / 5.5).rounded(.down)))
    }

    var body: some View {
        let tile = Self.tile(attachments.count, in: width)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { attachment in
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if let preview = attachment.preview {
                                Image(uiImage: preview).resizable().scaledToFill()
                            } else {
                                VStack(spacing: 4) {
                                    Image(systemName: "doc").font(.system(size: 18))
                                        .accessibilityHidden(true)
                                    Text(attachment.name).font(.caption2).lineLimit(2).multilineTextAlignment(.center)
                                }
                                .foregroundStyle(Theme.quiet)
                                .padding(6)
                            }
                        }
                        .frame(width: tile, height: tile)
                        .background(Theme.panelWash)
                        .clipShape(.rect(cornerRadius: 12))
                        Button {
                            withAnimation(reduceMotion ? nil : Theme.spring) {
                                attachments.removeAll { $0.id == attachment.id }
                            }
                            onRemove(attachment)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Theme.paper)
                                .frame(width: 20, height: 20)
                                .background(Theme.ink.opacity(0.75), in: .circle)
                                .frame(width: 32, height: 32)
                                .fingerTap(width: 32, height: 32)
                        }
                        .buttonStyle(.plain)
                        .offset(x: 8, y: -8)
                        .accessibilityLabel(removeLabel(attachment))
                    }
                }
            }
            .padding(.top, 12)
            .padding(.horizontal, 14)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // Held to the field: six photos ran on past its edge.
        .clipShape(.rect(topLeadingRadius: Theme.Radius.field, topTrailingRadius: Theme.Radius.field))
    }

    /// "Remove photo 2 of 4", so each says which; a file goes by its name.
    private func removeLabel(_ attachment: PendingAttachment) -> String {
        let photos = attachments.filter(\.isPhoto)
        guard let index = photos.firstIndex(where: { $0.id == attachment.id }) else { return "Remove \(attachment.name)" }
        return "Remove photo \(index + 1) of \(photos.count)"
    }
}

/// The system camera, for one photo.
struct CameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onImage(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
