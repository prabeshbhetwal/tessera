import SwiftUI
import TesseraCore

/// The one switch for reports, and feedback while they are on. Off until the person turns it on.
struct PrivacySection: View {
    @AppStorage(Diagnostics.consentKey) private var sendsReports = false
    @State private var writingFeedback = false
    @State private var feedbackSent = false

    static let sent = "Reports say when Tessera crashes, hangs or can’t do something, which kinds of command you use and "
        + "how long they take. They include your Mac’s model, your macOS and Tessera versions and a random ID. "
        + "They go to Sentry, the service Tessera’s developer uses to find bugs. Turning this off deletes any reports "
        + "still waiting on this Mac."

    var body: some View {
        Section {
            Toggle("Send crash and performance reports", isOn: Binding(
                get: { sendsReports },
                set: { allowed in
                    sendsReports = allowed
                    feedbackSent = false
                    Diagnostics.setAllowed(allowed)
                }
            ))
            .settingAnchor("Send crash and performance reports")
            if sendsReports {
                LabeledContent {
                    Button("Send Feedback…") { writingFeedback = true }
                } label: {
                    Text(feedbackSent ? "Thanks. Your feedback is on its way." : "Found a problem or have an idea?")
                }
                .sheet(isPresented: $writingFeedback) { FeedbackSheet { feedbackSent = true } }
            }
        } header: {
            InfoHeader("Privacy", info: Self.sent)
        } footer: {
            Footer("Off unless you turn it on. Reports leave out window titles, the names of other apps, file names and your settings.")
        }
    }
}

private struct FeedbackSheet: View {
    let onSend: () -> Void
    @State private var message = ""
    @State private var email = ""
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    private var isBlank: Bool { message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Send Feedback").font(.headline)
            TextEditor(text: $message)
                .font(.body)
                .frame(minHeight: 120)
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
                .accessibilityLabel("Your feedback")
            TextField("Email, if you’d like a reply", text: $email)
                .textFieldStyle(.roundedBorder)
            Caption("Goes to Tessera’s developer through Sentry, with your Mac’s model, versions, language and time zone.")
            if failed { Callout(.warning, "Reports are off, so this wasn’t sent.") }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Send") {
                    guard Diagnostics.send(feedback: message, replyTo: email) else { return failed = true }
                    onSend()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isBlank)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
