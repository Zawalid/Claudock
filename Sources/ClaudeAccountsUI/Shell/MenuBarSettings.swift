import SwiftUI

/// What the menu bar item and the panel show. Each change is seen at once: the icon above, the pages behind Done.
struct MenuBarSettingsPage: View {
    let model: AppModel
    let done: () -> Void
    let showAllSettings: () -> Void

    var body: some View {
        @Bindable var settings = model.workspace.settings
        let numbers = model.menuBarNumbers
        let hidden = settings.menuBarNumbers == "off"
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Menu bar").font(.system(size: 14.5, weight: .bold))
                Spacer()
                Button("Done", action: done).buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 2)

            MenuBarSectionTitle(title: "Next to the icon")
            VStack(spacing: 2) {
                Image(nsImage: MenuBarSpark.image(atLimit: false, numbers: numbers, look: settings.menuBar))
                    .renderingMode(.template)
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MenuBarInk.text.opacity(0.06)))
                    .padding(.bottom, 4)
                    .accessibilityLabel("Preview of the menu bar item")
                row("Numbers of") {
                    Picker("Numbers of", selection: $settings.menuBarNumbers) {
                        Text("Account in use").tag("")
                        ForEach(model.accounts, id: \.id) { Text($0.label).tag($0.id) }
                        Text("None").tag("off")
                    }
                    .labelsHidden().pickerStyle(.menu).controlSize(.small).fixedSize()
                }
                row("Limits", off: hidden) {
                    MenuBarChoice(selection: $settings.menuBar.limits, options: [(.both, "Both"), (.five, "5-hour"), (.week, "Week")])
                }
                row("Style", off: hidden) {
                    MenuBarChoice(selection: $settings.menuBar.style, options: [(.stacked, "Stacked"), (.line, "Line"), (.bars, "Bars")])
                }
                row("Count") {
                    MenuBarChoice(selection: $settings.menuBar.countsLeft, options: [(false, "Used"), (true, "Left")])
                }
            }
            .menuBarCard(vertical: 8)

            MenuBarSectionTitle(title: "In the panel")
            VStack(spacing: 2) {
                switchRow("Sessions", $settings.menuBar.sessions)
                row("Sessions shown", off: !settings.menuBar.sessions) {
                    MenuBarChoice(selection: $settings.menuBar.sessionCount, options: MenuBarLook.sessionCounts.map { ($0, "\($0)") })
                }
                switchRow("Offer the other account", $settings.menuBar.moveAdvice, off: !settings.menuBar.sessions)
                switchRow("What used the 5 hours", $settings.menuBar.breakdown)
                switchRow("Projects", $settings.menuBar.projects)
                switchRow("Tokens", $settings.menuBar.tokens)
                switchRow("Week estimate", $settings.menuBar.weekEstimate)
            }
            .menuBarCard(vertical: 6)

            MenuBarSectionTitle(title: "Account buttons")
            VStack(spacing: 2) {
                switchRow("New session", $settings.menuBar.newSession)
                switchRow("Quit Claude", $settings.menuBar.quit)
            }
            .menuBarCard(vertical: 6)

            Button("All settings", action: showAllSettings)
                .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(MenuBarInk.dim)
                .padding(.horizontal, 2)
        }
    }

    private func row(_ title: String, off: Bool = false, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 6)
            control()
        }
        .frame(minHeight: 28)
        .opacity(off ? 0.4 : 1)
        .disabled(off)
    }

    private func switchRow(_ title: String, _ value: Binding<Bool>, off: Bool = false) -> some View {
        row(title, off: off) {
            Toggle(title, isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(MenuBarInk.green)
        }
    }
}

/// A few choices side by side, drawn as the tabs are.
private struct MenuBarChoice<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(value: Value, title: String)]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                Button { selection = option.value } label: {
                    Text(option.title).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                        .foregroundStyle(selection == option.value ? MenuBarInk.text : MenuBarInk.dim)
                        .padding(.horizontal, 9)
                        .frame(minWidth: 30, minHeight: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(MenuBarInk.text.opacity(selection == option.value ? 0.17 : 0))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == option.value ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MenuBarInk.text.opacity(0.07)))
    }
}
