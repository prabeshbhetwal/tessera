import SwiftUI
import TesseraCore

struct SettingsFeedbackEffect: View {
    let settings: TesseraSettings
    let anchor: String?
    var playbackEnabled = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.appearsActive) private var appearsActive
    @State private var receiptInView = false
    @State private var receiptVisible = true

    private static let fadeSeconds = 0.25
    private static let restSeconds = 0.6

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch anchor {
            case "Show tips on their own", "Dim the screen behind tips", "Show Tips Again":
                tipPreview
            case "Announce the selection with VoiceOver", "Restore Defaults":
                EmptyView()
            default:
                receiptPreview
            }
            effect
        }
    }

    private var effect: SettingsEffect {
        switch anchor {
        case "Show tips on their own":
            SettingsEffect(summary: "Tessera can show a tip when you first use a feature.",
                facts: [.init("Automatic tips", SettingsEffect.onOff(settings.help.autoShow))])
        case "Dim the screen behind tips":
            SettingsEffect(summary: "The coach can dim the rest of the display behind a tip.",
                facts: [.init("Dim behind tips", SettingsEffect.onOff(settings.help.dimScreen))])
        case "Show Tips Again":
            SettingsEffect(summary: "Clears your tip history so each tip can appear again.",
                facts: [.init("Tip types already shown", settings.help.seenMoments.count.formatted())])
        case "Announce the selection with VoiceOver":
            SettingsEffect(summary: "VoiceOver speaks the new layout name as you change your selection in the Ring.",
                facts: [.init("Selection announcements", SettingsEffect.onOff(settings.announceSelection)),
                        .init("VoiceOver in macOS", SettingsEffect.onOff(NSWorkspace.shared.isVoiceOverEnabled))])
        case "Preview Shortcut":
            SettingsEffect(summary: "Shows the “Right half” confirmation on the display under the pointer.",
                facts: messageFacts)
        case "Position":
            SettingsEffect(summary: "Sets where confirmations appear on the display under the pointer.",
                facts: messageFacts)
        case "Stays for":
            SettingsEffect(summary: "Sets how long a confirmation remains visible.",
                facts: messageFacts)
        case "Restore Defaults":
            SettingsEffect(summary: "Restores messages, automatic tips, dimming and spoken feedback. Your tip history is kept.")
        default:
            SettingsEffect(summary: "Short messages and shortcut confirmations can appear after Tessera acts on a window.",
                facts: messageFacts)
        }
    }

    private var messageFacts: [SettingsEffect.Fact] {
        let messageState = SettingsEffect.onOff(settings.showHUD)
        return settings.showHUD ? [
            .init("Messages", messageState), .init("Position", settings.hudPosition.displayName),
            .init("Visible for", SettingsEffect.number(settings.hudSeconds, unit: "s"))
        ] : [.init("Messages", messageState)]
    }

    private var receiptPreview: some View {
        let duration = playbackDuration
        return SettingsEffectCard {
            ZStack(alignment: alignment) {
                sampleWindows()
                if settings.showHUD {
                    HStack(spacing: 7) {
                        Image(systemName: "rectangle.righthalf.inset.filled")
                            .foregroundStyle(Color(cgColor: HexColor.cgColor(settings.activeTheme.accentHex)))
                            .font(.body)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Right half").font(.caption.weight(.semibold))
                            Text("Shortcut applied").font(.caption2).opacity(0.8)
                        }
                    }
                    .foregroundStyle(Color(cgColor: HexColor.cgColor(settings.activeTheme.ring.strokeHex)))
                    .padding(8)
                    .background(Color(cgColor: HexColor.cgColor(settings.activeTheme.ring.fillHex,
                                                               alpha: reduceTransparency ? 1 : 0.84)),
                                in: .rect(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                    .padding(.vertical, 18)
                    .opacity(duration != nil && !receiptVisible ? 0 : 1)
                }
            }
        }
        .onScrollVisibilityChange { receiptInView = $0 }
        .task(id: duration) { await playReceipt(duration: duration) }
        .accessibilityHidden(true)
    }

    private var playbackDuration: Double? {
        guard anchor == "Stays for", settings.showHUD, playbackEnabled, appearsActive, receiptInView, !reduceMotion,
              (0.3...10).contains(settings.hudSeconds) else { return nil }
        return settings.hudSeconds
    }

    private func playReceipt(duration: Double?) async {
        guard !Task.isCancelled else { return }
        receiptVisible = true
        guard let duration else { return }
        do {
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(duration))
                try Task.checkCancellation()
                withAnimation(.easeOut(duration: Self.fadeSeconds)) { receiptVisible = false }
                try await Task.sleep(for: .seconds(Self.fadeSeconds + Self.restSeconds))
                try Task.checkCancellation()
                receiptVisible = true
            }
        } catch {
            // Losing the anchor or visibility cancels playback and leaves the static receipt.
        }
    }

    private var alignment: Alignment {
        switch settings.hudPosition {
        case .top: .top
        case .center: .center
        case .bottom: .bottom
        }
    }

    private var tipPreview: some View {
        let theme = settings.activeTheme
        let tipVisible = anchor != "Show tips on their own" || settings.help.autoShow
        let spotlight: SettingsEffectLayout.Spotlight? = tipVisible && settings.help.dimScreen ? .init(
            dim: Color(cgColor: HexColor.cgColor(theme.dimHex, alpha: theme.preview.dimStrength)),
            accent: Color(cgColor: HexColor.cgColor(theme.accentHex))
        ) : nil
        return SettingsEffectCard {
            ZStack {
                sampleWindows(spotlight: spotlight)
                if tipVisible {
                    Label("Tessera tip", systemImage: "lightbulb")
                        .font(.caption.weight(.medium))
                        .padding(8)
                        .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 7))
                        .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
                }
            }
            .frame(width: 176, height: 100)
            .frame(maxWidth: .infinity)
        }
        .accessibilityHidden(true)
    }

    private func sampleWindows(spotlight: SettingsEffectLayout.Spotlight? = nil) -> some View {
        SettingsEffectLayout(screen: CGRect(x: 0, y: 0, width: 176, height: 100), windows: [
            CGRect(x: 10, y: 11, width: 75, height: 78), CGRect(x: 91, y: 11, width: 75, height: 78)
        ], spotlight: spotlight)
        .frame(height: 100)
        .frame(maxWidth: .infinity)
    }
}
