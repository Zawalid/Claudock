import AppKit
import SwiftUI
import ClaudeAccountsCore

/// The right side of the welcome: a small desktop that shows what the step on the left does. It is a drawing, not a
/// view of the person's Mac, so it holds no real names, numbers or conversations.
struct OnboardingStage: View {
    let app: AppModel
    let flow: OnboardingModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The size the scene is drawn at; it is scaled to the room there is.
    private static let canvas = CGSize(width: 620, height: 500)

    private var newColor: Color {
        let badge = flow.step.rawValue > OnboardingModel.Step.name.rawValue ? flow.accountColor : flow.add.color
        return (AccountColor(rawValue: badge.rawValue) ?? .jade).color
    }

    private var newLabel: String {
        let typed = flow.step.rawValue > OnboardingModel.Step.name.rawValue ? flow.accountLabel : flow.add.label
        let clean = typed.trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? "Work" : clean
    }

    private var newLetter: String { String(newLabel.prefix(1)).uppercased() }

    private var claudeMissing: Bool { flow.found.map { !$0.claudeInstalled } ?? false }

    var body: some View {
        VStack(spacing: 0) {
            menuBar
            GeometryReader { space in
                let scale = min(space.size.width / Self.canvas.width, space.size.height / Self.canvas.height, 1.2)
                ZStack {
                    SparkShape()
                        .foregroundStyle(Tone.text.opacity(0.03))
                        .frame(width: 520, height: 520)
                    ZStack(alignment: .topLeading) {
                        Color.clear
                        scene
                    }
                    .frame(width: Self.canvas.width, height: Self.canvas.height)
                    .id(sceneID)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 10)))
                }
                .scaleEffect(scale)
                .frame(width: space.size.width, height: space.size.height)
            }
            dock.padding(.bottom, 14)
        }
        .background(Tone.desk)
        .clipped()
        .animation(reduceMotion ? nil : Motion.sheet, value: sceneID)
        .animation(reduceMotion ? nil : Motion.standard, value: flow.shares)
        .accessibilityHidden(true)
    }

    private var sceneID: String {
        "\(flow.step.rawValue)-\(flow.signIn)-\(flow.bring)-\(claudeMissing)"
    }

    // MARK: Menu bar and Dock

    private var menuBar: some View {
        HStack(spacing: 16) {
            Text("Claude").font(.system(size: 12.5, weight: .semibold))
            ForEach(["File", "Edit", "View", "Window"], id: \.self) { Text($0) }
            Spacer(minLength: 8)
            if app.showsMenuBarItem, flow.step.rawValue >= OnboardingModel.Step.preferences.rawValue {
                // The real icon: a gauge per account.
                Image(nsImage: MenuBarGaugeImage.make([MenuBarGauge(label: "", used: 55), MenuBarGauge(label: "", used: 15)]))
                    .renderingMode(.template)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(flow.step == .preferences ? Tone.chosen : .clear))
            }
            Image(systemName: "wifi")
            Image(systemName: "battery.75percent")
            Text("Tue 14:20")
        }
        .font(.system(size: 12.5))
        .foregroundStyle(Tone.soft)
        .lineLimit(1)
        .padding(.horizontal, 16)
        .frame(height: 30)
        .background(Tone.row.opacity(0.6))
    }

    private var dock: some View {
        let made = flow.accountId != nil
        let named = flow.step != .welcome
        let open = flow.signIn != .notOpened && flow.bring != .closing && flow.bring != .copying
        return HStack(alignment: .top, spacing: 12) {
            dockItem("Claude", running: !claudeMissing) {
                if claudeMissing {
                    slot
                } else {
                    Image(nsImage: ClaudeIcon.image).resizable().interpolation(.high)
                }
            }
            if named {
                dockItem(newLabel, running: made && open) {
                    AppIconBadge(text: newLetter, color: newColor, size: 46)
                        .opacity(made ? 1 : 0.6)
                }
            } else {
                dockItem("Second account", running: false) { slot }
            }
            Rectangle().fill(Tone.lineStrong).frame(width: 1, height: 40).padding(.top, 3)
            dockItem(Brand.productName, running: true) {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().interpolation(.high)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 9)
        .padding(.bottom, 6)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Tone.row))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Tone.line))
    }

    private var slot: some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
            .strokeBorder(Tone.lineStrong, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            .padding(3)
    }

    private func dockItem(_ name: String, running: Bool, @ViewBuilder icon: () -> some View) -> some View {
        VStack(spacing: 3) {
            icon().frame(width: 46, height: 46)
            Text(name).font(.system(size: 10.5)).foregroundStyle(Tone.soft).lineLimit(1).frame(maxWidth: 84)
            Circle().fill(running ? Tone.soft : .clear).frame(width: 4, height: 4)
        }
    }

    // MARK: Scenes

    @ViewBuilder private var scene: some View {
        if claudeMissing {
            placeholder("Claude is not on this Mac yet").frame(width: 330, height: 200).offset(x: 145, y: 130)
        } else {
            switch flow.step {
            case .welcome:
                mainWindow(width: 520, height: 330).offset(x: 50, y: 70)
                tag("The account you use today", Tone.accent).offset(x: 68, y: 38)
            case .name:
                mainWindow(width: 450, height: 290).opacity(0.55).offset(x: 24, y: 40)
                newWindow(width: 450, height: 290).offset(x: 146, y: 150)
                tag(newLabel, newColor).offset(x: 470, y: 136)
            case .setUp:
                wiring.frame(width: 560).offset(x: 30, y: 40)
                terminal.frame(width: 560).offset(x: 30, y: 372)
            case .signIn:
                signInScene
            case .preferences:
                mainWindow(width: 430, height: 270).opacity(0.4).offset(x: 20, y: 200)
                if app.workspace.settings.limitAlerts { notification.offset(x: 20, y: 24) }
                if app.showsMenuBarItem { dropdown.offset(x: 350, y: 8) }
            case .done:
                mainWindow(width: 430, height: 266).offset(x: 24, y: 48)
                newWindow(width: 436, height: 272).offset(x: 164, y: 188)
                tag("Claude", Tone.accent).offset(x: 36, y: 16)
                tag(newLabel, newColor).offset(x: 500, y: 174)
            }
        }
    }

    @ViewBuilder private var signInScene: some View {
        mainWindow(width: 450, height: 290).opacity(0.55).offset(x: 24, y: 40)
        if flow.signIn == .notOpened {
            placeholder("\(newLabel) opens here").frame(width: 478, height: 310).offset(x: 118, y: 140)
        } else if flow.bring == .closing || flow.bring == .copying {
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(flow.bring == .closing ? "Closing \(newLabel)" : "Bringing things in").font(.system(size: 13, weight: .semibold))
                Text("\(newLabel) opens again by itself").font(.system(size: 12)).foregroundStyle(Tone.soft)
            }
            .frame(width: 478, height: 310)
            .background(window)
            .offset(x: 118, y: 140)
        } else {
            newWindow(width: 478, height: 310).offset(x: 118, y: 140)
            tag(newLabel, newColor).offset(x: 480, y: 126)
        }
    }

    private func placeholder(_ text: String) -> some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Tone.shell)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Tone.lineStrong, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
            .overlay(Text(text).font(.system(size: 13)).foregroundStyle(Tone.soft))
    }

    private var window: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Tone.shell)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Tone.lineStrong))
            .shadow(color: Tone.shadow, radius: 18, y: 10)
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(Capsule().fill(Tone.thumb))
        .overlay(Capsule().strokeBorder(Tone.line))
        .fixedSize()
    }

    // MARK: Claude windows

    private func mainWindow(width: CGFloat, height: CGFloat) -> some View {
        MockWindow(
            letter: "Y", color: Tone.accent, who: "You", plan: flow.found?.plan.map { "\($0) plan" } ?? "Your account",
            rows: [92, 74, 60, 82]
        ) {
            MockChat()
        }
        .frame(width: width, height: height)
        .background(window)
    }

    @ViewBuilder private func newWindow(width: CGFloat, height: CGFloat) -> some View {
        let named = flow.step == .name
        let inside: Bool = if case .signedIn = flow.signIn { true } else { false }
        let filled = if case .done = flow.bring { true } else { flow.step == .done && inside }
        let pinned = if case .done(_, let pins) = flow.bring { pins > 0 } else { false }
        MockWindow(
            letter: newLetter, color: newColor, who: newLabel,
            plan: named ? "Not signed in" : (inside ? "Signed in" : "Signed out"),
            rows: filled ? [88, 70, 56, 78] : [], pinned: pinned ? [66, 82] : []
        ) {
            if named {
                VStack(spacing: 8) {
                    Avatar(text: newLetter, color: newColor, size: 42)
                    Text(newLabel).font(.system(size: 13, weight: .semibold))
                    Text("Its own window and sign-in").font(.system(size: 11.5)).foregroundStyle(Tone.soft)
                }
            } else if !inside {
                VStack(spacing: 10) {
                    SparkShape().foregroundStyle(Tone.accent).frame(width: 30, height: 30)
                    Text("Welcome to Claude").font(.system(size: 13, weight: .semibold))
                    Text("Email address")
                        .font(.system(size: 11)).foregroundStyle(Tone.faint)
                        .frame(width: 180, height: 26, alignment: .leading)
                        .padding(.leading, 10)
                        .background(RoundedRectangle(cornerRadius: 7).strokeBorder(Tone.lineStrong))
                    Text("Continue with email")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Tone.shell)
                        .frame(width: 190, height: 26)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Tone.text))
                }
            } else {
                VStack(spacing: 10) {
                    SparkShape().foregroundStyle(Tone.accent).frame(width: 30, height: 30)
                    Text("How can I help you today?").font(.system(size: 13, weight: .semibold))
                }
            }
        }
        .frame(width: width, height: height)
        .background(window)
    }

    // MARK: Sharing

    private var wiring: some View {
        let rows: [(String, Bool)] = [
            ("Conversations", flow.shares.conversations), ("Instructions", flow.shares.instructions),
            ("Skills", flow.shares.skills), ("Agents", flow.shares.agents),
        ]
        return VStack(spacing: 10) {
            HStack {
                header("Your account", letter: "Y", color: Tone.accent)
                Spacer()
                header(newLabel, letter: newLetter, color: newColor)
            }
            ForEach(rows, id: \.0) { title, shared in
                HStack(spacing: 0) {
                    pill(title, dim: false)
                    WireLine()
                        .stroke(shared ? newColor : Tone.lineStrong, style: StrokeStyle(lineWidth: 2, dash: shared ? [] : [4, 6]))
                        .frame(height: 2)
                    pill(shared ? "Same \(title.lowercased())" : "Starts empty", dim: !shared)
                }
            }
            Text("Always its own: sign-in, settings, plugins and MCP servers")
                .font(.system(size: 11.5))
                .foregroundStyle(Tone.soft)
                .padding(.top, 8)
        }
    }

    private func header(_ name: String, letter: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Avatar(text: letter, color: color, size: 24)
            Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(width: 186, height: 40, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Tone.thumb))
    }

    private func pill(_ text: String, dim: Bool) -> some View {
        Text(text)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(dim ? Tone.faint : Tone.text)
            .padding(.horizontal, 12)
            .frame(width: 186, height: 36, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(dim ? Color.clear : Tone.row))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Tone.line))
    }

    private var terminal: some View {
        HStack(spacing: 6) {
            Text("~ % \(flow.wantsCommand ? flow.commandName : "claude")")
            Rectangle().fill(Tone.soft).frame(width: 7, height: 14)
            Spacer()
            Text(flow.wantsCommand ? "Claude Code as \(newLabel)" : "No new command")
                .font(.system(size: 11.5))
                .foregroundStyle(Tone.soft)
        }
        .font(.system(size: 13, design: .monospaced))
        .padding(.horizontal, 16)
        .frame(height: 46)
        .background(window)
    }

    // MARK: Menu and notification

    private var dropdown: some View {
        VStack(alignment: .leading, spacing: 14) {
            menuAccount("Claude", letter: "Y", color: Tone.accent, meters: [0.62, 0.86])
            menuAccount(newLabel, letter: newLetter, color: newColor, meters: [0.14, 0.24])
            Text("Open \(newLabel)")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Tone.accentInk)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Tone.accent))
        }
        .padding(14)
        .frame(width: 250)
        .background(window)
    }

    private func menuAccount(_ name: String, letter: String, color: Color, meters: [Double]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Avatar(text: letter, color: color, size: 20)
                Text(name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
            }
            ForEach(Array(zip(["5 hours", "Week"], meters)), id: \.0) { title, value in
                HStack(spacing: 8) {
                    Text(title).font(.system(size: 11)).foregroundStyle(Tone.soft).frame(width: 46, alignment: .leading)
                    GeometryReader { bar in
                        Capsule().fill(Tone.chosen)
                            .overlay(alignment: .leading) {
                                Capsule().fill(value > 0.8 ? Tone.warn : color).frame(width: bar.size.width * value)
                            }
                    }
                    .frame(height: 5)
                }
            }
        }
    }

    private var notification: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApplication.shared.applicationIconImage).resizable().interpolation(.high).frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text("Claude is nearly full").font(.system(size: 12, weight: .semibold))
                Text("\(newLabel) has room.").font(.system(size: 11.5)).foregroundStyle(Tone.soft)
            }
        }
        .padding(12)
        .frame(width: 270, alignment: .leading)
        .background(window)
    }
}

/// A plain drawing of a Claude window: traffic lights, a sidebar with lines for conversations, and a middle.
private struct MockWindow<Main: View>: View {
    var letter: String
    var color: Color
    var who: String
    var plan: String
    var rows: [CGFloat]
    var pinned: [CGFloat] = []
    @ViewBuilder var main: Main

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { _ in Circle().fill(Tone.lineStrong).frame(width: 9, height: 9) }
                }
                .padding(.bottom, 6)
                Text("New session")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Tone.chosen))
                ForEach(Array(rows.enumerated()), id: \.offset) { _, width in bar(width) }
                if !pinned.isEmpty {
                    Text("Pinned").font(.system(size: 10, weight: .semibold)).foregroundStyle(Tone.faint).padding(.top, 4)
                    ForEach(Array(pinned.enumerated()), id: \.offset) { _, width in bar(width) }
                }
                Spacer(minLength: 0)
                HStack(spacing: 7) {
                    Avatar(text: letter, color: color, size: 20)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(who).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                        Text(plan).font(.system(size: 9.5)).foregroundStyle(Tone.faint).lineLimit(1)
                    }
                }
            }
            .padding(12)
            .frame(width: 134, alignment: .leading)
            Rectangle().fill(Tone.line).frame(width: 1)
            main.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func bar(_ width: CGFloat) -> some View {
        Capsule().fill(Tone.chosen).frame(width: width, height: 7).padding(.leading, 8)
    }
}

/// A question, a few lines of answer and the reply box, with no real words but the question.
private struct MockChat: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Why does the total ignore the coupon?")
                .font(.system(size: 11.5))
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 10).fill(Tone.row))
                .frame(maxWidth: .infinity, alignment: .trailing)
            ForEach(Array([0.95, 0.86, 0.68, 0.9, 0.44].enumerated()), id: \.offset) { _, width in
                GeometryReader { line in
                    Capsule().fill(Tone.chosen).frame(width: line.size.width * width)
                }
                .frame(height: 7)
            }
            Spacer(minLength: 0)
            Text("Reply to Claude")
                .font(.system(size: 11))
                .foregroundStyle(Tone.faint)
                .padding(.horizontal, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 10).strokeBorder(Tone.lineStrong))
        }
        .padding(14)
    }
}

/// A horizontal line through the middle of its frame.
private struct WireLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

/// Eight rounded rays around an open middle, the shape of the app's icon.
struct SparkShape: View {
    var body: some View {
        GeometryReader { space in
            let side = min(space.size.width, space.size.height)
            ForEach(0..<8, id: \.self) { index in
                Capsule()
                    .frame(width: side * 0.11, height: side * 0.32)
                    .offset(y: -side * 0.32)
                    .rotationEffect(.degrees(Double(index) * 45))
                    .frame(width: space.size.width, height: space.size.height)
            }
        }
    }
}
