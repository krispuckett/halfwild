import SwiftUI
import UIKit
import UserNotifications
import UserNotificationsUI

/// The long-press views: a voice note's, and a reminder's (ReminderNote.swift), chosen
/// by the notification's category. One extension for both: the look and the server's
/// client are already here, and the phone keeps the extension it's signed for.
///
/// A voice note's long-press view: the house voice player, its lines filling as it
/// plays right here in the notification, and every word of the note beneath in the reply's
/// type. The player is the house's own, not the system's round media button, so the note
/// looks as it does in the thread. A tap on the words opens the thread, as the banner does.
final class NotificationViewController: UIViewController, UNNotificationContentExtension {
    private let model = VoiceNoteModel()
    private var host: UIHostingController<VoiceNoteView>?
    private let reminder = ReminderNoteModel()
    private var reminderHost: UIHostingController<ReminderNoteView>?
    /// Past this the words scroll inside the view, so a long note doesn't run off the screen.
    private let tallest: CGFloat = 560

    override func viewDidLoad() {
        super.viewDidLoad()
        // The app's appearance, handed over through the shared keychain (Keychain.shareLook).
        switch Keychain.load(account: Keychain.appearanceAccount, group: Keychain.sharedGroup) {
        case "light": overrideUserInterfaceStyle = .light
        case "dark": overrideUserInterfaceStyle = .dark
        default: break
        }
        view.backgroundColor = UIColor(Theme.paper)
    }

    private func install<Content: View>(_ root: Content) -> UIHostingController<Content> {
        let host = UIHostingController(rootView: root)
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
        return host
    }

    func didReceive(_ notification: UNNotification) {
        let content = notification.request.content
        if content.categoryIdentifier == "AGENT_REMINDER" {
            return showReminder(notification)
        }
        if host == nil {
            host = install(VoiceNoteView(model: model, open: { [weak self] in
                self?.extensionContext?.performNotificationDefaultAction()
            }))
        }
        guard let note = VoiceNote(notification.request.content.userInfo) else { return }
        // The service's copy of the audio, when it attached one.
        let attached = notification.request.content.attachments.first { $0.identifier == VoiceNote.audioID }?.url
        model.show(note, attached: attached)
        fit()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        fit()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        model.playback.stop()
    }

    /// A reminder: Done and the next moments in the view, answered from here without
    /// opening the app; Reply alone under it, the system's (it reaches the app's delegate).
    private func showReminder(_ notification: UNNotification) {
        let content = notification.request.content
        guard let note = ReminderNote(content.userInfo, body: content.body) else { return }
        if reminderHost == nil { reminderHost = install(ReminderNoteView(model: reminder)) }
        let identifier = notification.request.identifier
        reminder.finished = { [weak self] in
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
            self?.extensionContext?.dismissNotificationContentExtension()
        }
        reminder.show(note)
        extensionContext?.notificationActions = [
            UNTextInputNotificationAction(identifier: "AGENT_REMINDER_REPLY", title: "Reply", options: [.authenticationRequired],
                                          textInputButtonTitle: "Send", textInputPlaceholder: ""),
        ]
        fit()
    }

    /// As tall as the player and the words, up to `tallest`.
    private func fit() {
        let width = view.bounds.width
        if reminder.note != nil, width > 0 {
            let measure = UIHostingController(rootView: ReminderNoteView(model: reminder))
            let height = measure.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up)
            if abs(preferredContentSize.height - height) > 0.5 || preferredContentSize.width != width {
                preferredContentSize = CGSize(width: width, height: height)
            }
            return
        }
        guard width > 0, model.note != nil else { return }
        let measure = UIHostingController(rootView: VoiceNoteView(model: model, measuring: true, open: {}))
        let height = min(tallest, measure.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up))
        guard abs(preferredContentSize.height - height) > 0.5 || preferredContentSize.width != width else { return }
        preferredContentSize = CGSize(width: width, height: height)
    }
}

/// The note on show and its audio: the service's attached file, or fetched here the way the
/// service would have when it couldn't.
@MainActor
@Observable
final class VoiceNoteModel {
    private(set) var note: VoiceNote?
    private(set) var clip: AudioClip?
    private(set) var failed = false
    let playback = AudioPlayback()

    func show(_ note: VoiceNote, attached: URL?) {
        self.note = note
        Task {
            do {
                let url = try await Self.audio(note, attached: attached)
                clip = try await AudioClip.read(id: note.ref, url: url)
            } catch {
                failed = true
            }
        }
    }

    /// The attachment lives in the system's store, readable only while access is held, so
    /// it is copied out first.
    private static func audio(_ note: VoiceNote, attached: URL?) async throws -> URL {
        if let attached {
            let reading = attached.startAccessingSecurityScopedResource()
            defer { if reading { attached.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: attached) { return try VoiceNote.file(data) }
        }
        return try VoiceNote.file(try await note.audio(budget: 20))
    }
}

/// The player, then the words.
struct VoiceNoteView: View {
    let model: VoiceNoteModel
    /// Laid out whole for its height, without the scroll.
    var measuring = false
    let open: () -> Void
    @ScaledMetric(relativeTo: .title3) private var replySize: CGFloat = Theme.Message.replySize

    var body: some View {
        if measuring {
            content
        } else {
            ScrollView { content }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            VoiceBubble(clip: model.clip, duration: model.note?.duration ?? 0, failed: model.failed,
                        playback: model.playback)
            if let text = model.note?.text, !text.isEmpty {
                Text(text)
                    .font(.system(size: replySize))
                    .lineSpacing(Theme.Message.replyLineSpacing)
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    // The reply's measure, as in the thread.
                    .padding(.trailing, 12)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: open)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Opens the thread")
            }
        }
        .padding(Theme.Card.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
