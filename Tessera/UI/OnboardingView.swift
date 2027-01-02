import SwiftUI
import TesseraCore

/// First-run flow: welcome, Accessibility, a real snap and undo, and where to find Tessera next.
/// Optional Screen Recording is requested just-in-time in Settings › Window Preview.
struct OnboardingView: View {
    enum Step: Int, CaseIterable {
        case welcome = 0
        case accessibility = 1
        case practice = 2
        // Keep the saved value. Older versions used 3 for the automatic tiling choice.
        case ready = 4

        init(resuming saved: Int) {
            self = Self(rawValue: saved) ?? (saved >= 3 ? .ready : .welcome)
        }
    }

    let model: SettingsModel
    let snap: SetupSnap
    let progress: SetupProgress
    let onClose: () -> Void
    @State private var step: Step
    @State private var showFix = false
    @State private var fixTimer: Task<Void, Never>?
    private let access = TriggerAccess.shared

    init(startStep: Int = 0, model: SettingsModel = SettingsModel(), snap: SetupSnap = SetupSnap(),
         progress: SetupProgress = SetupProgress(), onClose: @escaping () -> Void) {
        _step = State(initialValue: Step(resuming: startStep))
        self.model = model
        self.snap = snap
        self.progress = progress
        self.onClose = onClose
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case .welcome: welcome
                case .accessibility: accessibility
                case .practice: OnboardingMoveStep(model: model, snap: snap)
                case .ready: OnboardingReadyStep(settings: model.settings)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 40)
            .padding(.top, 36)
            .padding(.bottom, 24)

            Divider()
            footer
        }
        .frame(width: 600, height: 500)
        .onChange(of: step, initial: true) { _, now in progress.moved(to: now.rawValue) }
        .onChange(of: access.state) { _, state in
            if state != .missing { showFix = false }
            if state == .working, step == .accessibility { step = .practice }
            if state != .working, step == .ready { step = .accessibility }
        }
        .onDisappear { fixTimer?.cancel() }
    }

    static let accessibilityStep = Step.accessibility.rawValue

    /// Accessibility (and a working event tap) is required: nothing past its step is reachable until healthy.
    private var isBlocked: Bool { step == .accessibility && access.state != .working }

    private var footer: some View {
        HStack(spacing: 12) {
            StepIndicator(count: Step.allCases.count, current: Step.allCases.firstIndex(of: step) ?? 0)
            Spacer()
            if step == .accessibility && access.state == .missing {
                Button("Quit Tessera") { NSApplication.shared.terminate(nil) }
            }
            if step != .welcome {
                Button("Back", action: goBack).disabled(snap.isUndoing)
            }
            switch step {
            case .welcome:
                Button("Get Started") { step = access.state == .working ? .practice : .accessibility }
                    .keyboardShortcut(.defaultAction)
            case .accessibility:
                if !isBlocked {
                    Button("Continue") { step = .practice }.keyboardShortcut(.defaultAction)
                }
            case .practice:
                practiceActions
            case .ready:
                Button("Done") {
                    progress.finish()
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
            }
            // Esc closes the window, as it does everywhere else. Setup reopens until Accessibility is granted, and
            // Finish Setup… in the menu comes back to this page.
            KeyCommand(.cancelAction) {
                guard !isBlocked, !snap.isUndoing else { return }
                onClose()
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    @ViewBuilder private var practiceActions: some View {
        if snap.phase == .undone {
            Button("Continue") { step = .ready }.keyboardShortcut(.defaultAction)
        } else {
            Button(snap.didSnap ? "Skip Undo" : "Skip Practice") { step = .ready }
                .disabled(snap.isUndoing)
            if snap.move?.undoMarker != nil {
                Button(snap.isUndoing ? "Undoing…" : "Undo Move") { Task { await snap.undoMove() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!snap.canUndo || access.state != .working)
            }
        }
    }

    private func goBack() {
        switch step {
        case .welcome: break
        case .accessibility: step = .welcome
        case .practice:
            snap.reset()
            step = access.state == .working ? .welcome : .accessibility
        case .ready: step = .practice
        }
    }

    // MARK: Steps

    private var welcome: some View {
        StepPage(symbol: "macwindow", title: "Make room for your work",
                 text: "Tessera arranges the windows on your Mac. Try snapping a window into place, then put it back with Undo.") {
            EmptyView()
        }
    }

    private var accessibility: some View {
        StepPage(
            symbol: "accessibility", title: "Allow Accessibility",
            text: "Allow Tessera in System Settings so it can move and resize the windows you choose."
        ) {
            PermissionRow(title: "Accessibility", status: access.state, actionTitle: "Grant…") {
                Permissions.promptAccessibility()
                startFixTimer()
            }
            if (showFix && access.state == .missing) || access.state == .broken || access.repairFailed {
                VStack(spacing: 8) {
                    Caption(access.state == .broken
                        ? TriggerAccess.brokenMessage
                        : "Still not granted? macOS may need this permission refreshed. Reset it, then allow Tessera again.")
                        .multilineTextAlignment(.center)
                    Button("Fix Permission") {
                        Task { if await access.repair() { startFixTimer() } }
                    }
                    .controlSize(.regular)
                    if access.repairFailed {
                        Caption(TriggerAccess.repairFailedMessage)
                            .multilineTextAlignment(.center)
                        Button("Open System Settings") { Permissions.openPrivacyPane("Privacy_Accessibility") }
                            .controlSize(.regular)
                    }
                }
                .frame(maxWidth: 440)
            }
        }
    }

    // MARK: Permission repair

    private func startFixTimer() {
        fixTimer?.cancel()
        fixTimer = Task { @MainActor in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            showFix = access.state == .missing
        }
    }
}

// MARK: - Building blocks

/// One permission: symbol, name, granted or not, and the button that asks for it.
private struct PermissionRow: View {
    let title: String
    let status: TriggerAccess.State
    let actionTitle: String
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var granted: Bool { status == .working }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.title2)
                .foregroundStyle(granted ? Color.green : Color.secondary)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(granted ? "Granted" : status == .broken ? "Allowed, but not working" : "Not granted yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if status == .missing {
                Button(actionTitle, action: action).keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(maxWidth: 440)
        .background(.quinary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Progress bar: one short capsule per step.
private struct StepIndicator: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i == current ? Color.accentColor : i < current ? Color.accentColor.opacity(0.45) : Color.secondary.opacity(0.25))
                    .frame(width: i == current ? 22 : 8, height: 5)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Step \(current + 1) of \(count)")
    }
}

#Preview {
    OnboardingView {}
}
