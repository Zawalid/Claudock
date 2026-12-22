import Foundation
import Testing
@testable import ClaudeAccountsCore

struct LineSlicesTests {
    private func strings(_ data: Data) -> [String] { lineSlices(of: data).map { String(decoding: $0, as: UTF8.self) } }

    @Test func emptyLinesAreLeftOutAndTheLastNeedsNoNewline() {
        #expect(strings(Data("\none\n\n\ntwo\nthree".utf8)) == ["one", "two", "three"])
        #expect(strings(Data("one\n".utf8)) == ["one"])
        #expect(strings(Data()).isEmpty)
    }

    @Test func aSliceOfLargerDataIsSplitFromItsOwnStart() {
        let data = Data("skip\none\ntwo\n".utf8)
        #expect(strings(data[5...]) == ["one", "two"])
    }

    @Test func timesAreReadWithAndWithoutFractions() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let lines = [
            #"{"type":"user","timestamp":"2026-12-20T10:00:00Z","message":{"content":"hello"}}"#,
            #"{"type":"user","timestamp":"2026-12-20T11:30:00.500+01:00","message":{"content":"again"}}"#,
        ]
        try Data(lines.joined(separator: "\n").utf8).write(to: url)
        let stats = readTranscriptStats(at: url)
        #expect(stats.first == Date(timeIntervalSince1970: 1_797_760_800))
        let last = try #require(stats.last)
        #expect(abs(last.timeIntervalSince1970 - 1_797_762_600.5) < 0.01)
    }
}
