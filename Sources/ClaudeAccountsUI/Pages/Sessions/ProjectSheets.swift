import SwiftUI

/// Create a CLAUDE.md in a project folder.
struct CreateInstructionsSheet: View {
    let model: AppModel
    let project: WorkProject

    private enum Start: String { case blank, main }

    @State private var start: Start = .blank

    private var mainText: String {
        let main = model.mainAccount?.id ?? "main"
        let text = model.workspace.library.claudeMd[main] ?? ""
        return text.isEmpty ? "Main has no CLAUDE.md yet. The file will start with the project name only." : text
    }

    var body: some View {
        SheetFrame(
            symbol: "doc.text", title: "Create CLAUDE.md",
            sub: "A new file in \(project.path). Nothing else in the folder is touched."
        ) {
            Text("Start from").font(.system(size: 12.5)).foregroundStyle(Tone.soft)
            Seg(items: [.init(id: .blank, title: "An empty file"), .init(id: .main, title: "The instructions of Main")], selection: $start)
            ScrollView {
                Text(start == .blank ? "# \(project.id)\n" : mainText)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Tone.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
            .frame(height: 170)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Tone.desk))
        } footer: {
            Button("Cancel") { model.dismissCustom() }.buttonStyle(.capsuleSmall).keyboardShortcut(.cancelAction)
            Button("Create the file") {
                model.dismissCustom()
                Task { await model.sessionFiles.createInstructions(in: project, fromMain: start == .main) }
            }
            .buttonStyle(.keySmall)
            .keyboardShortcut(.defaultAction)
        }
    }
}
