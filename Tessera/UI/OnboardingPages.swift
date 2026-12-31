import SwiftUI
import TesseraCore

struct OnboardingReadyStep: View {
    let settings: TesseraSettings

    var body: some View {
        StepPage(symbol: "checkmark.circle", title: "Tessera is ready", text: nextStep) {
            if settings.showMenuBarIcon && settings.menuBarItems.explain {
                Caption("Choose What Just Happened? in the Tessera menu to see what a move did.")
            }
        }
    }

    private var nextStep: String {
        if settings.showMenuBarIcon {
            return "Open Tessera from the menu bar near the clock to arrange windows or change how things work in Settings."
        }
        return "Open Tessera again to find Settings."
    }
}

// MARK: - Building blocks shared by setup's steps

/// Centred step layout: neutral icon tile, title, body, then the step's controls.
struct StepPage<Extra: View>: View {
    let symbol: String
    let title: String
    let text: String
    @ViewBuilder let extra: Extra

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 64, height: 64)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.quinary))
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text(title).font(.title.weight(.bold)).accessibilityAddTraits(.isHeader)
                Text(text)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 440)
            }
            extra
        }
        .frame(maxWidth: .infinity)
    }
}
