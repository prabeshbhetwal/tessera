import SwiftUI
import TesseraCore

/// Asks once whether Tessera may move windows by itself. Shows what the settings do now and writes only on a change.
struct OnboardingTidyStep: View {
    let model: SettingsModel

    var body: some View {
        StepPage(symbol: "rectangle.split.3x1.fill", title: "Should Tessera tidy up for you?", text: "You can change this at any time.") {
            VStack(spacing: 10) {
                choice(.onlyWhenAsked, "Only when I ask", "Windows stay put until you move them.")
                choice(.automatic, "Automatically", "When you open an app, the others make room for it.")
                if model.settings.tidyChoice == nil {
                    Callout(.info, "You have your own mix in Settings › Splits. It stays as it is unless you choose one of these.")
                }
            }
            .frame(maxWidth: 440)
        }
    }

    private func choice(_ choice: TidyChoice, _ title: String, _ text: String) -> some View {
        let selected = model.settings.tidyChoice == choice
        return Button { model.settings.choose(choice) } label: {
            HStack(spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.medium)
                    Text(text).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .contentShape(Rectangle())
            .background(.quinary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title). \(text)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The three things to remember, where Tessera lives, and opening it at login.
struct OnboardingReadyStep: View {
    @Bindable var model: SettingsModel
    @State private var login: LoginItem
    @Environment(\.appearsActive) private var appearsActive

    init(model: SettingsModel, login: LoginItem = LoginItem()) {
        self.model = model
        _login = State(initialValue: login)
    }

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 8) {
                Text("You’re ready").font(.title.weight(.bold))
                Text("Three things to remember.").foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                row("Snap a window", model.settings.trigger.keyCodes.isEmpty
                    ? "Set a trigger in Settings › Ring" : "Hold \(model.settings.trigger.shortName)")
                Divider()
                row("Tile everything", key(for: .tileWindows(display: .current), inMenu: \.tileAll))
                Divider()
                row("Undo", key(for: .undo, inMenu: \.undo))
            }
            .padding(.horizontal, 14)
            .background(.quinary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack(spacing: 10) {
                if model.settings.showMenuBarIcon {
                    Image(nsImage: model.settings.menuBarIcon.image()).accessibilityHidden(true)
                    Text("Tessera lives in the menu bar, near the clock. Click this icon for its menu and Settings.")
                } else {
                    Text("Tessera’s menu bar icon is hidden. Open Tessera again to see Settings.")
                }
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            VStack(spacing: 8) {
                Toggle(isOn: Binding(get: { model.settings.launchAtLogin }, set: { login.set($0, in: model) })) {
                    Text("Open Tessera when I log in").frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .padding(.horizontal, 14)
                LoginItemNotes(login: login)
            }
        }
        .frame(maxWidth: 440)
        .onChange(of: appearsActive) { _, active in if active { login.requestStatus() } }
        .task(id: login.statusRequest) { await login.refresh(model) }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).fontWeight(.medium)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    /// The shortcut that works now, else where to find the action.
    private func key(for command: Command, inMenu item: KeyPath<MenuBarItems, Bool>) -> String {
        let s = model.settings
        if s.hotkeysEnabled, let bound = s.hotkeys.first(where: { $0.enabled && !$0.hotkey.isNone && $0.command == command }) {
            return bound.hotkey.displayString
        }
        return s.showMenuBarIcon && s.menuBarItems[keyPath: item] ? "In Tessera’s menu" : "Set one in Settings › Shortcuts"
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
                Text(title).font(.title.weight(.bold))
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
