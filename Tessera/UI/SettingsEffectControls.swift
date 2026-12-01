import SwiftUI
import TesseraCore

struct SettingsShortcutsEffect: View {
    let settings: TesseraSettings
    let anchor: String?
    let selectedID: String?

    var body: some View {
        let bound = settings.hotkeys.filter { $0.enabled && !$0.hotkey.isNone }
        switch anchor {
        case "Add Hotkey":
            SettingsEffect(summary: "Adds a shortcut you can record and assign to a command.",
                facts: [.init("New shortcut", "Maximise · Unassigned and disabled")])
        case "Restore Defaults":
            SettingsEffect(summary: "Restores Tessera's built-in bindings and enables global hotkeys. Shortcuts you added are kept.")
        default:
            VStack(alignment: .leading, spacing: 14) {
                if let selected = settings.hotkeys.first(where: { $0.id == selectedID }) ?? bound.first ?? settings.hotkeys.first {
                    shortcut(selected, bound: bound)
                }
                SettingsEffect(summary: settings.hotkeysEnabled
                    ? "Global shortcuts run their assigned commands while a supported app is in front."
                    : "Global shortcuts are paused. The Ring trigger remains available.",
                    facts: [.init("Enabled bindings", String(bound.count)), .init("Global hotkeys", SettingsEffect.onOff(settings.hotkeysEnabled))])
            }
        }
    }

    private func shortcut(_ binding: HotkeyBinding, bound: [HotkeyBinding]) -> some View {
        SettingsEffectCard {
            VStack(alignment: .leading, spacing: 7) {
                Text(commandTitle(binding.command)).font(.callout.weight(.medium))
                KeycapRow(keys: keycaps(binding.hotkey))
                Text(bindingStatus(binding, bound: bound))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func keycaps(_ hotkey: Hotkey) -> [String] {
        if hotkey.isNone { return ["Unassigned"] }
        let modifiers: [(Modifiers, String)] = [(.function, "fn"), (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return modifiers.compactMap { hotkey.modifiers.contains($0.0) ? $0.1 : nil } + [KeyNames.name(for: hotkey.keyCode)]
    }

    private func commandTitle(_ command: Command) -> String {
        switch command {
        case .importSettings: "Import settings"
        case .exportSettings: "Export settings"
        default: command.summary
        }
    }

    private func bindingStatus(_ binding: HotkeyBinding, bound: [HotkeyBinding]) -> String {
        switch binding.command {
        case .importSettings, .exportSettings:
            return "Run this file action from Automation & Data."
        case .cycle(let name) where !settings.cycles.contains(where: { $0.name == name }):
            return "This cycle is missing."
        default:
            if binding.hotkey.isNone { return "Record a key to use this shortcut." }
            if !binding.enabled { return "This binding is disabled." }
            if !settings.hotkeysEnabled { return "Global hotkeys are paused." }
            if bound.first(where: { $0.hotkey == binding.hotkey })?.id != binding.id {
                return "An earlier enabled binding uses these keys."
            }
            return "Enabled"
        }
    }
}

struct SettingsExclusionsEffect: View {
    let bundleIDs: [String]
    let anchor: String?

    var body: some View {
        if anchor == "Restore Defaults" {
            SettingsEffect(summary: "Clears the exclusion list and restores Tessera's Ring and shortcuts in the removed apps.",
                facts: [.init("After restoring", "0 excluded apps")])
        } else {
            VStack(alignment: .leading, spacing: 14) {
                if !bundleIDs.isEmpty {
                    SettingsEffectCard {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(bundleIDs.prefix(6)), id: \.self) { id in
                                Label(ExcludedAppsPane.name(for: id), systemImage: "hand.raised")
                                    .font(.caption)
                            }
                        }
                    }
                }
                SettingsEffect(summary: "The Ring and global hotkeys pause when an excluded app is in front. Exclusions also apply when Tessera picks windows to tile.",
                    facts: [.init("Excluded apps", bundleIDs.count.formatted())])
            }
        }
    }
}

struct SettingsEffectLayout: View {
    struct Spotlight {
        let dim: Color
        let accent: Color
    }

    let screen: CGRect
    let windows: [CGRect]
    var labels: [String] = []
    var spotlight: Spotlight?

    var body: some View {
        Canvas { context, size in
            guard screen.width.isFinite, screen.height.isFinite, screen.width > 0, screen.height > 0 else { return }
            let scale = min(size.width / screen.width, size.height / screen.height)
            let origin = CGPoint(x: (size.width - screen.width * scale) / 2, y: (size.height - screen.height * scale) / 2)
            func map(_ frame: CGRect) -> CGRect {
                CGRect(x: origin.x + (frame.minX - screen.minX) * scale, y: origin.y + (screen.maxY - frame.maxY) * scale,
                       width: frame.width * scale, height: frame.height * scale)
            }
            let backdrop = Path(roundedRect: map(screen), cornerRadius: 4)
            context.fill(backdrop, with: .color(.secondary.opacity(0.15)))
            var cutouts = Path()
            for (index, window) in windows.enumerated() {
                let clipped = screen.intersection(window)
                guard !clipped.isNull, !clipped.isEmpty else { continue }
                let frame = map(clipped)
                let path = Path(roundedRect: frame, cornerRadius: min(3, frame.width / 3, frame.height / 3))
                if spotlight != nil { cutouts.addPath(path) }
                context.fill(path, with: .color(.accentColor.opacity(0.35)))
                context.stroke(path, with: .color(.accentColor.opacity(0.70)), lineWidth: 1)
                if labels.indices.contains(index), frame.width > 10, frame.height > 10 {
                    context.draw(Text(labels[index]).font(.caption2.weight(.semibold)), at: CGPoint(x: frame.midX, y: frame.midY))
                }
            }
            if let spotlight {
                let holes = Path(cutouts.cgPath.normalized(using: .winding))
                var shade = backdrop
                shade.addPath(holes)
                context.fill(shade, with: .color(spotlight.dim), style: FillStyle(eoFill: true))
                context.stroke(holes, with: .color(spotlight.accent), lineWidth: 1)
            }
        }
    }
}
