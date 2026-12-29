import SwiftUI
import TesseraCore

/// First-run flow: welcome, Accessibility, a first real snap, whether to tidy up automatically, what to remember.
/// Optional Screen Recording is requested just-in-time in Settings › Window Preview.
struct OnboardingView: View {
    static let stepCount = 5

    let model: SettingsModel
    let snap: SetupSnap
    let onFinish: () -> Void
    @State private var step: Int
    @State private var showFix = false
    @State private var fixTimer: Task<Void, Never>?
    private let access = TriggerAccess.shared

    init(startStep: Int = 0, model: SettingsModel = SettingsModel(), snap: SetupSnap = SetupSnap(),
         onFinish: @escaping () -> Void) {
        _step = State(initialValue: min(max(startStep, 0), Self.stepCount - 1))
        self.model = model
        self.snap = snap
        self.onFinish = onFinish
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case 0: welcome
                case 1: accessibility
                case 2: OnboardingMoveStep(model: model, snap: snap)
                case 3: OnboardingTidyStep(model: model)
                default: OnboardingReadyStep(model: model)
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
        .onChange(of: step, initial: true) { _, now in Self.saveStep(now) }
        .onChange(of: access.state) { _, state in
            if state != .missing { showFix = false }
            if state == .working, step == Self.accessibilityStep { step += 1 }
        }
        .onDisappear { fixTimer?.cancel() }
    }

    static let accessibilityStep = 1

    /// Step of a setup still in progress, kept across a relaunch. Cleared when the window closes.
    private static let savedStepKey = "onboardingStep"
    static var savedStep: Int? { UserDefaults.standard.object(forKey: savedStepKey) as? Int }
    static func saveStep(_ step: Int?) {
        if let step { UserDefaults.standard.set(step, forKey: savedStepKey) } else {
            UserDefaults.standard.removeObject(forKey: savedStepKey)
        }
    }

    /// Accessibility (and a working event tap) is required: nothing past its step is reachable until healthy.
    private var isBlocked: Bool { step == Self.accessibilityStep && access.state != .working }

    private var footer: some View {
        HStack(spacing: 12) {
            StepIndicator(count: Self.stepCount, current: step)
            Spacer()
            if step == Self.accessibilityStep && access.state == .missing {
                Button("Quit Tessera") { NSApplication.shared.terminate(nil) }
            }
            if step > 0 { Button("Back") { step -= 1 } }
            if step < Self.stepCount - 1 {
                Button("Continue") { step += 1 }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isBlocked)
            } else {
                Button("Start using Tessera", action: onFinish)
                    .keyboardShortcut(.defaultAction)
            }
            // Esc closes the window, as it does everywhere else. Setup reopens until Accessibility is granted.
            KeyCommand(.cancelAction) {
                guard !isBlocked else { return }
                onFinish()
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(spacing: 24) {
            FlickDemo(settings: model.settings)
                .frame(height: 160)
            VStack(spacing: 8) {
                Text("Snap windows with the ring").font(.largeTitle.weight(.bold))
                Text("Hold the trigger and flick towards an edge for a half, a corner for a quarter, or up to fill the screen. To point at a column, move past the icons and slow down or pause.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 440)
            }
            KeycapRow(keys: ModifierKey.names(model.settings.trigger.keyCodes), prominent: true)
        }
    }

    private var accessibility: some View {
        StepPage(
            symbol: "accessibility", title: "Allow Accessibility",
            text: "Tessera moves and resizes other apps’ windows through macOS Accessibility. The trigger does nothing until it’s allowed."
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
    private var granted: Bool { status == .working }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.title2)
                .foregroundStyle(granted ? Color.green : Color.secondary)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(granted ? "Granted" : status == .broken ? "Allowed, but not working" : "Not granted yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(actionTitle, action: action)
                .disabled(granted)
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
