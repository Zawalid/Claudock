import SwiftUI
import ClaudeAccountsCore

/// Under a conversation in a search: the sentences where it was said. A press opens the conversation there.
struct TalkSnippets: View {
    var hits: TalkHits
    var open: (TalkMatch) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(hits.shown, id: \.line) { match in
                Button { open(match) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(TalkText.speaker(match.role)).foregroundStyle(Tone.text).frame(width: 46, alignment: .leading)
                        Text(TalkText.snippet(match)).foregroundStyle(Tone.soft).lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 12.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open the conversation here")
                .accessibilityElement(children: .combine)
            }
            if hits.count > hits.shown.count {
                Text("\(hits.count - hits.shown.count) more in this conversation")
                    .font(.system(size: 12)).foregroundStyle(Tone.faint).padding(.leading, 56)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 7)
        .padding(.bottom, 12)
    }
}
