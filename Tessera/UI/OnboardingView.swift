import Observation
import os
import SwiftUI
import TesseraCore

/// Live observable mirror of whether the event tap failed despite Accessibility reading as granted.
@MainActor @Observable
final class TapHealth {
    static let shared = TapHealth()
    var failed = false
}

/// Four-step first-run flow: welcome, Accessibility, tiling, try it.
/// Optional Screen Recording is requested just-in-time in Settings › Window Preview.
struct OnboardingView: View {
    static let stepCount = 4
    private static let log = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "onboarding")

    let chord: TriggerChord
    let onFinish: () -> Void
    @State private var step: Int
    @State private var axTrusted = Permissions.isAccessibilityTrusted
    @State private var axObserver: NSObjectProtocol?
    @State private var showFix = false
    @State private var fixTimer: Task<Void, Never>?
    @State private var fixFailed = false
    /// Set by the app delegate when Accessibility reads as granted but the event tap can't be created.
    static var tapFailed: Bool {
        get { TapHealth.shared.failed }
        set { TapHealth.shared.failed = newValue }
    }
    private var tapHealth = TapHealth.shared

    init(startStep: Int = 0, chord: TriggerChord = .default, onFinish: @escaping () -> Void) {
        _step = State(initialValue: min(max(startStep, 0), Self.stepCount - 1))
        self.chord = chord
        self.onFinish = onFinish
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case 0: welcome
                case 1: accessibility
                case 2: OnboardingTilingStep()
                default: tryIt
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
        .onAppear {
            axObserver = Permissions.observeAccessibility { trusted in
                axTrusted = trusted
                guard trusted else { return }
                showFix = false
                // Do not clear `tapFailed` or auto-advance if the event tap itself is still failing;
                // `AppDelegate.tapRecovered()` clears `tapHealth.failed` once `coordinator.start()` succeeds.
                if step == Self.accessibilityStep, !tapHealth.failed { step += 1 }
            }
        }
        .onChange(of: tapHealth.failed) { _, failed in
            if !failed, axTrusted, step == Self.accessibilityStep { step += 1 }
        }
        .onDisappear {
            if let axObserver { DistributedNotificationCenter.default().removeObserver(axObserver) }
            axObserver = nil
            fixTimer?.cancel()
        }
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
    private var isBlocked: Bool { step == Self.accessibilityStep && (!axTrusted || tapHealth.failed) }

    private var footer: some View {
        HStack(spacing: 12) {
            StepIndicator(count: Self.stepCount, current: step)
            Spacer()
            if step == Self.accessibilityStep && !axTrusted {
                Button("Quit Tessera") { NSApplication.shared.terminate(nil) }
            }
            if step > 0 { Button("Back") { step -= 1 } }
            if step < Self.stepCount - 1 {
                Button("Continue") { step += 1 }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isBlocked)
            } else {
                Button("Done", action: onFinish)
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
            FlickDemo()
                .frame(height: 160)
            VStack(spacing: 8) {
                Text("Snap windows with the ring").font(.largeTitle.weight(.bold))
                Text("Hold the trigger, then move towards an edge for a half, a corner for a quarter, or up to fill the screen. Keep going further out to point at a column of your display’s grid instead.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 440)
            }
            KeycapRow(keys: ModifierKey.names(chord.keyCodes), prominent: true)
        }
    }

    private var accessibility: some View {
        StepPage(
            symbol: "accessibility", title: "Allow Accessibility",
            text: "Tessera moves and resizes other apps’ windows through macOS Accessibility. The trigger does nothing until it’s allowed."
        ) {
            PermissionRow(title: "Accessibility", granted: axTrusted && !tapHealth.failed, actionTitle: "Grant…") {
                Permissions.promptAccessibility()
                startFixTimer()
            }
            if (showFix && !axTrusted) || tapHealth.failed {
                VStack(spacing: 8) {
                    Caption(tapHealth.failed
                        ? "Allowed, but Tessera can’t read the trigger. macOS may need this permission refreshed after an update. Reset it, then allow Tessera again."
                        : "Still not granted? macOS may need this permission refreshed. Reset it, then allow Tessera again.")
                        .multilineTextAlignment(.center)
                    Button("Fix permission", action: resetPermission)
                        .controlSize(.regular)
                    if fixFailed {
                        Caption("Tessera couldn’t reset the permission. Open System Settings, remove Tessera from Accessibility, then allow it again.")
                            .multilineTextAlignment(.center)
                        Button("Open System Settings") { Permissions.openPrivacyPane("Privacy_Accessibility") }
                            .controlSize(.regular)
                    }
                }
                .frame(maxWidth: 440)
            }
        }
    }

    private var tryIt: some View {
        StepPage(
            symbol: "hand.point.up.left.fill", title: "Try it",
            text: "Click another app’s window, then hold \(ModifierKey.describe(chord.keyCodes))."
        ) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 12) {
                GestureHint("arrow.up.left.and.arrow.down.right", "Move a little: an edge is a half, a corner a quarter, up maximises.")
                GestureHint("rectangle.split.3x1", "Keep going further out to point at a column. Click to span several.")
                GestureHint("scroll", "Scroll while holding to change how many columns the display has.")
                GestureHint("return", "Release to snap. To cancel, release in the middle, press Esc or right-click.")
            }
            .frame(maxWidth: 480)
            if !axTrusted {
                Caption("Accessibility isn’t granted yet, so the gesture won’t move other windows. Go back to Allow Accessibility to grant it.")
            }
        }
    }

    // MARK: Permission repair

    private func startFixTimer() {
        fixTimer?.cancel()
        fixTimer = Task { @MainActor in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            showFix = !Permissions.isAccessibilityTrusted
        }
    }

    /// Runs `tccutil reset Accessibility <bundle>` and prompts again once it exits.
    private func resetPermission() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "Accessibility", Bundle.main.bundleIdentifier ?? "com.prabeshbhetwal.Tessera"]
        process.terminationHandler = { finished in
            let status = finished.terminationStatus
            Task { @MainActor in
                if status == 0 {
                    Permissions.promptAccessibility(freshPrompt: true)
                } else {
                    Self.log.error("tccutil reset exited with status \(status)")
                    fixFailed = true
                }
            }
        }
        do {
            try process.run()
            fixFailed = false
            startFixTimer()
        } catch {
            Self.log.error("tccutil reset failed: \(error.localizedDescription, privacy: .private)")
            fixFailed = true
        }
    }
}

// MARK: - Building blocks

/// One permission: symbol, name, granted or not, and the button that asks for it.
private struct PermissionRow: View {
    let title: String
    let granted: Bool
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.title2)
                .foregroundStyle(granted ? Color.green : Color.secondary)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(granted ? "Granted" : "Not granted yet")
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
