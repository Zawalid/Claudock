import Foundation
import Testing
@testable import ClaudeAccountsCore

private let mapping = PathMapping(pairs: [.init(old: "/u/me/p/old", new: "/u/me/p/new")], home: "/u/me")

private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

@Test func onlyTheMatchedStringsChange() throws {
    let before = Data(#"{"cwd":"/u/me/p/old","n":1.50,"note":"see /u/me/p/old there","k":{"/u/me/p/old/web":true},"b":"/u/me/p/old\u0000main","t":"~/p/old/a","sib":"/u/me/p/old-web"}"#.utf8)
    let after = try JSONText(before).rewriting(mapping, collisions: .replaceExisting)
    #expect(text(after.data) == #"{"cwd":"/u/me/p/new","n":1.50,"note":"see /u/me/p/old there","k":{"/u/me/p/new/web":true},"b":"/u/me/p/new\u0000main","t":"~/p/new/a","sib":"/u/me/p/old-web"}"#)
    #expect(after.changed == 4)
}

@Test func escapedSlashesAndSpacesStillMatch() throws {
    let spaced = PathMapping(pairs: [.init(old: "/u/me/My App.v2", new: "/u/me/My App.v3")], home: "/u/me")
    let after = try JSONText(Data(#"{"a":"\/u\/me\/My App.v2"}"#.utf8)).rewriting(spaced, collisions: .replaceExisting)
    #expect(text(after.data) == #"{"a":"/u/me/My App.v3"}"#)
}

@Test func theLongestPathWinsAndTheReverseUndoesIt() {
    let two = PathMapping(pairs: [.init(old: "/a/b", new: "/a/c"), .init(old: "/a/b/store", new: "/s/store2")], home: "/u/me")
    #expect(two.map("/a/b/store/x") == "/s/store2/x")
    #expect(two.map("/a/b/y") == "/a/c/y")
    #expect(two.map("/a/bb") == nil)
    #expect(two.reversed.map("/a/c/y") == "/a/b/y")
}

@Test func aKeyAlreadyThereIsNeverWrittenTwice() throws {
    let before = Data(#"{"projects":{"/u/me/p/new":{"a":1},"/u/me/p/old":{"a":2}}}"#.utf8)
    let replaced = try JSONText(before).rewriting(mapping, collisions: .replaceExisting)
    #expect(text(replaced.data) == #"{"projects":{"/u/me/p/new":{"a":2}}}"#)
    #expect(replaced.removed == [RemovedMember(path: ["projects"], key: "/u/me/p/new", raw: #"{"a":1}"#)])
    #expect(try JSONText(before).rewriting(mapping, collisions: .keepExisting).data == before)
}

@Test func theLastMemberCanBeTheOneReplaced() throws {
    let before = Data(#"{"/u/me/p/old":2,"/u/me/p/new":1}"#.utf8)
    #expect(text(try JSONText(before).rewriting(mapping, collisions: .replaceExisting).data) == #"{"/u/me/p/new":2}"#)
}

@Test(arguments: [#"{"a":"#, #"{"a":1}x"#, "", #"{"a" 1}"#, #"["a",]"#])
func brokenJSONIsRefused(source: String) {
    #expect(throws: (any Error).self) { try JSONText(Data(source.utf8)) }
}

private let indented = """
{
  "tools": [
    "Read"
  ],
  "servers": {
    "one": {"command": "x"}
  }
}
"""

@Test func aMemberIsAddedTheWayTheOthersAreWritten() throws {
    let after = try JSONText(Data(indented.utf8)).adding(#"{"command": "y"}"#, key: "two", at: ["servers"])
    #expect(text(after) == indented.replacingOccurrences(of: #"{"command": "x"}"#, with: "{\"command\": \"x\"},\n    \"two\": {\"command\": \"y\"}"))
}

@Test func anElementIsAddedTheWayTheOthersAreWritten() throws {
    let after = try JSONText(Data(indented.utf8)).adding(#""Edit""#, key: nil, at: ["tools"])
    #expect(text(after) == indented.replacingOccurrences(of: "\"Read\"", with: "\"Read\",\n    \"Edit\""))
}

@Test func addingThenRemovingGivesTheSameBytes() throws {
    let start = Data(indented.utf8)
    let withMember = try JSONText(start).adding("2", key: "two", at: ["servers"])
    #expect(try JSONText(withMember).removing("2", key: "two", at: ["servers"]) == start)
    let withElement = try JSONText(start).adding(#""Edit""#, key: nil, at: ["tools"])
    #expect(try JSONText(withElement).removing(#""Edit""#, key: nil, at: ["tools"]) == start)
}

@Test func somethingChangedSinceIsNotRemoved() throws {
    let start = Data(indented.utf8)
    #expect(try JSONText(start).removing(#"{"command": "other"}"#, key: "one", at: ["servers"]) == start)
}

@Test func anEmptyContainerTakesAMember() throws {
    #expect(text(try JSONText(Data(#"{"a":{}}"#.utf8)).adding("1", key: "k", at: ["a"])) == #"{"a":{"k":1}}"#)
    #expect(text(try JSONText(Data(#"{"a":[]}"#.utf8)).adding("1", key: nil, at: ["a"])) == #"{"a":[1]}"#)
}

@Test func aPairOfEscapesStaysOneCharacter() throws {
    let after = try JSONText(Data(#"{"a":"/u/me/p/old/\ud83d\ude00"}"#.utf8)).rewriting(mapping, collisions: .replaceExisting)
    #expect(text(after.data) == "{\"a\":\"/u/me/p/new/\u{1F600}\"}")
}

@Test func keysThatTradeNamesBothMove() throws {
    let swap = PathMapping(pairs: [.init(old: "/u/a", new: "/u/b"), .init(old: "/u/b", new: "/u/a")], home: "/h")
    let before = Data(#"{"projects":{"/u/a":{"n":1},"/u/b":{"n":2}}}"#.utf8)
    for collisions in [KeyCollision.keepExisting, .replaceExisting] {
        let after = try JSONText(before).rewriting(swap, collisions: collisions)
        #expect(String(decoding: after.data, as: UTF8.self) == #"{"projects":{"/u/b":{"n":1},"/u/a":{"n":2}}}"#)
        #expect(after.removed == [] && after.skipped == [])
    }
}

@Test func aKeyWhoseNewNameIsBeingVacatedIsNotACollision() throws {
    let chain = PathMapping(pairs: [.init(old: "/u/a", new: "/u/b"), .init(old: "/u/b", new: "/u/c")], home: "/h")
    let before = Data(#"{"/u/a":1,"/u/b":2}"#.utf8)
    let after = try JSONText(before).rewriting(chain, collisions: .replaceExisting)
    #expect(String(decoding: after.data, as: UTF8.self) == #"{"/u/b":1,"/u/c":2}"#)
    #expect(after.removed == [])
}

@Test func aMemberLeftBecauseItsNameIsTakenIsSaid() throws {
    let one = PathMapping(pairs: [.init(old: "/u/a", new: "/u/b")], home: "/h")
    let before = Data(#"{"projects":{"/u/a":{"n":1},"/u/b":{"n":2}}}"#.utf8)
    let after = try JSONText(before).rewriting(one, collisions: .keepExisting)
    #expect(after.data == before)
    #expect(after.skipped == [RemovedMember(path: ["projects"], key: "/u/b", raw: #"{"n":1}"#)])
}
