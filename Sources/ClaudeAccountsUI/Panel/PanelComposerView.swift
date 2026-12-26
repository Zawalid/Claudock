import SwiftUI

/// A new session: what it is to do on the right, the folder it starts in on the left, the account at the top.
struct PanelComposerView: View {
    let state: SessionPanelModel
    let composer: PanelComposer
    let hues: [String: Color]
    @FocusState private var focused: Bool
    @State private var cursor: TextSelection?

    var body: some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 0) {
                folders
                Rectangle().fill(PanelInk.hair).frame(width: 1)
                task
            }
            .frame(height: SessionPanelView.size.height - 62)
        }
        .onAppear {
            focused = true
            Task { await holdKeyboard($focused) { state.menu == nil } }
        }
        // What was written before is carried on, not replaced by the next letter.
        .onChange(of: focused) { _, focused in
            if focused { cursor = TextSelection(insertionPoint: state.task.endIndex) }
        }
        .onChange(of: state.menu) { _, menu in
            if menu == nil { focused = true }
        }
    }

    private var header: some View {
        HStack(spacing: 13) {
            Image(systemName: "plus").font(.system(size: 17, weight: .medium)).foregroundStyle(PanelInk.faint).frame(width: 20)
                .accessibilityHidden(true)
            Text("New session").font(.system(size: 18))
            Spacer()
            PanelAccountButton(state: state, account: state.app.account(id: composer.account))
        }
        .padding(.leading, 19).padding(.trailing, 14).padding(.top, 2)
        .frame(height: 62)
    }

    private var folders: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Folder").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(PanelInk.dim)
                        .padding(.horizontal, 10).padding(.top, 2).padding(.bottom, 4)
                    if composer.folders.isEmpty {
                        Text("No session has been anywhere yet, so this one starts in your home folder.")
                            .font(.system(size: 12.5)).foregroundStyle(PanelInk.dim).padding(.horizontal, 10).padding(.top, 4)
                    }
                    ForEach(Array(composer.folders.enumerated()), id: \.element) { index, folder in
                        row(folder, index: index).id(index)
                    }
                }
                .padding(.horizontal, 8)
            }
            .safeAreaPadding(.bottom, 58)
            .scrollIndicators(.never)
            .onChange(of: composer.folder) { _, chosen in proxy.scrollTo(chosen) }
        }
        .frame(width: SessionPanelView.listWidth)
    }

    private func row(_ folder: String, index: Int) -> some View {
        let chosen = composer.folder == index
        let name = PanelText.project(folder)
        return Button { state.chooseFolder(index) } label: {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(hues[name] ?? PanelInk.text)
                Text((folder as NSString).abbreviatingWithTildeInPath).font(.system(size: 12)).foregroundStyle(PanelInk.dim)
                    .truncationMode(.middle)
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 45, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(chosen ? PanelInk.sel : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private var task: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("What should Claude do?").font(.system(size: 16, weight: .semibold))
            TextField("", text: Binding(get: { state.task }, set: { state.task = $0 }), selection: $cursor, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .lineSpacing(3)
                .lineLimit(5...12)
                .tint(Tone.accent)
                .focused($focused)
                .accessibilityLabel("What should Claude do")
                .overlay(alignment: .topLeading) {
                    if state.task.isEmpty {
                        Text("Describe the task, or leave this empty").font(.system(size: 13.5)).foregroundStyle(PanelInk.faint)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 13).padding(.vertical, 11)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(PanelInk.card))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Tone.accentLine, lineWidth: 1.5))
                .contentShape(Rectangle())
                .onTapGesture { focused = true }
                .padding(.top, 12)
            Text(explanation).font(.system(size: 12)).foregroundStyle(PanelInk.dim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 2).padding(.top, 9)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20).padding(.top, 2).padding(.bottom, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var explanation: String {
        state.app.opensSessionsInTerminal
            ? "It starts in Terminal, in the folder chosen."
            : "Claude opens with this written in, and may ask you to confirm the folder. Press Return there to start."
    }
}
