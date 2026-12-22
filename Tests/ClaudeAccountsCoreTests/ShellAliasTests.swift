import Foundation
import Testing
@testable import ClaudeAccountsCore

private let startMarker = "# >>> claude-accounts >>>"
private let endMarker = "# <<< claude-accounts <<<"

/// A temp folder with a fake home, a zshrc path and a backup folder. Nothing outside it is touched.
private struct AliasBox {
    let root: URL
    var home: URL { root.appendingPathComponent("home", isDirectory: true) }
    var zshrc: URL { home.appendingPathComponent(".zshrc") }
    var backups: URL { root.appendingPathComponent("zshrc-backups", isDirectory: true) }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("alias-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    func write(_ text: String, to url: URL? = nil) throws {
        try Data(text.utf8).write(to: url ?? zshrc)
    }

    func writeBytes(_ bytes: [UInt8]) throws {
        try Data(bytes).write(to: zshrc)
    }

    func read(_ url: URL? = nil) throws -> String {
        String(decoding: try Data(contentsOf: url ?? zshrc), as: UTF8.self)
    }

    func readBytes() throws -> [UInt8] {
        [UInt8](try Data(contentsOf: zshrc))
    }

    func backupNames() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: backups.path)) ?? []).sorted()
    }

    func cliDir(_ name: String) -> String { home.appendingPathComponent(name).path }

    func account(_ id: String, dirName: String?, isDefault: Bool = false) -> AccountCopy {
        AccountCopy(
            id: id, label: id.capitalized, badge: "X", isDefault: isDefault, dataDir: "/x/\(id)",
            cliConfigDir: dirName.map { cliDir($0) }
        )
    }

    func apply(_ accounts: [AccountCopy], engine: String = "claude-accounts") throws {
        try applyAliasBlock(accounts: accounts, enginePath: engine, zshrc: zshrc, backupDir: backups, home: home)
    }

    func remove() throws {
        try removeAliasBlock(zshrc: zshrc, backupDir: backups, home: home)
    }

    func preview(_ accounts: [AccountCopy], engine: String = "claude-accounts") throws -> String {
        try previewAliasBlock(accounts: accounts, enginePath: engine, home: home)
    }
}

@Suite struct ShellAliasTests {
    // MARK: - Brief tests

    @Test func createsBlockWhenAbsent() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        let accounts = [box.account("main", dirName: nil, isDefault: true), box.account("second", dirName: ".claude-account2")]

        // No file: created with only the block.
        try box.apply(accounts)
        let expected = """
            \(startMarker)
            alias claude2='claude-accounts ensure-cli second --quiet; CLAUDE_CONFIG_DIR=$HOME/.claude-account2 claude'
            \(endMarker)

            """
        #expect(try box.read() == expected)

        // A file without the block gets it appended after one blank line.
        try box.write("export A=1\n")
        try box.apply(accounts)
        #expect(try box.read() == "export A=1\n\n" + expected)

        // A file that already ends with a blank line gets no second one.
        try box.write("export A=1\n\n")
        try box.apply(accounts)
        #expect(try box.read() == "export A=1\n\n" + expected)
    }

    @Test func replacesOnlyInsideMarkers() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        let before = "export A=1\nalias claude2='old hand written'\n\n"
        let after = "export B=2\n"
        try box.write(before + "\(startMarker)\nalias stale='x'\n\(endMarker)\n" + after)
        try box.apply([box.account("second", dirName: ".claude-account2")])
        #expect(try box.read() == before
            + "\(startMarker)\nalias claude2='claude-accounts ensure-cli second --quiet; CLAUDE_CONFIG_DIR=$HOME/.claude-account2 claude'\n\(endMarker)\n"
            + after)
    }

    @Test func leavesRestOfFileByteIdentical() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        // Bytes that are not valid UTF-8 sit on both sides of the block.
        let head: [UInt8] = Array("# top\r\nexport A=1\r\n".utf8) + [0xFF, 0xFE, 0x0A]
        let tail: [UInt8] = [0x00, 0xC3, 0x28] + Array("\nlast line no newline".utf8)
        let old = head + Array("\(startMarker)\nalias a='1'\n\(endMarker)\n".utf8) + tail
        try box.writeBytes(old)
        try box.apply([box.account("second", dirName: ".claude-account2")])
        let new = try box.readBytes()
        #expect(Array(new.prefix(head.count)) == head)
        #expect(Array(new.suffix(tail.count)) == tail)
        #expect(new.count != old.count)
    }

    @Test func backsUpBeforeWrite() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        let original = "export A=1\n"
        try box.write(original)
        try box.apply([box.account("second", dirName: ".claude-account2")])
        let names = box.backupNames()
        #expect(names.count == 1)
        let name = try #require(names.first)
        #expect(name.hasPrefix("zshrc-"))
        #expect(name.hasSuffix("-1"))
        #expect(try box.read(box.backups.appendingPathComponent(name)) == original)
        #expect(try box.read() != original)
    }

    @Test func removingLastAccountRemovesBlock() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        let original = "export A=1\n"
        try box.write(original)
        try box.apply([box.account("second", dirName: ".claude-account2")])
        #expect(try box.read().contains(startMarker))

        // Applying an account list with nothing alias-eligible is the same as removing.
        try box.apply([box.account("main", dirName: nil, isDefault: true), box.account("noCLI", dirName: nil)])
        #expect(try box.read() == original)
        #expect(box.backupNames().count == 2)
    }

    @Test func idempotent() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        let accounts = [box.account("second", dirName: ".claude-account2"), box.account("third", dirName: ".claude-account3")]
        try box.write("export A=1\n")
        try box.apply(accounts)
        let once = try box.readBytes()
        try box.apply(accounts)
        try box.apply(accounts)
        #expect(try box.readBytes() == once)
    }

    // MARK: - More cases

    @Test func previewIsExactlyTheBlock() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        let accounts = [box.account("second", dirName: ".claude-account2"), box.account("work", dirName: "work-cli")]
        let preview = try box.preview(accounts)
        #expect(preview == """
            \(startMarker)
            alias claude2='claude-accounts ensure-cli second --quiet; CLAUDE_CONFIG_DIR=$HOME/.claude-account2 claude'
            alias claude-work='claude-accounts ensure-cli work --quiet; CLAUDE_CONFIG_DIR=$HOME/work-cli claude'
            \(endMarker)

            """)
        try box.apply(accounts)
        #expect(try box.read() == preview)
        // Nothing eligible means no block.
        #expect(try box.preview([box.account("main", dirName: nil, isDefault: true)]) == "")
    }

    @Test func aliasNameDerivation() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        #expect(aliasName(for: box.account("a", dirName: ".claude-account2")) == "claude2")
        #expect(aliasName(for: box.account("a", dirName: ".claude-accountwork_1-b")) == "claudework_1-b")
        #expect(aliasName(for: box.account("a", dirName: ".claude-account")) == "claude-a")
        #expect(aliasName(for: box.account("a", dirName: ".claude-account2.bak")) == "claude-a")
        #expect(aliasName(for: box.account("my copy.v2", dirName: "elsewhere")) == "claude-my-copy-v2")
        // Last path component only, also with a trailing slash.
        var trailing = box.account("a", dirName: ".claude-account7")
        trailing.cliConfigDir = (trailing.cliConfigDir ?? "") + "/"
        #expect(aliasName(for: trailing) == "claude7")
        // Not eligible.
        #expect(aliasName(for: box.account("main", dirName: ".claude-account1", isDefault: true)) == nil)
        #expect(aliasName(for: box.account("none", dirName: nil)) == nil)
        var empty = box.account("none", dirName: nil)
        empty.cliConfigDir = ""
        #expect(aliasName(for: empty) == nil)
    }

    @Test func defaultAccountAndAccountsWithoutCLIAreExcluded() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        let accounts = [
            box.account("main", dirName: ".claude", isDefault: true),
            box.account("desktopOnly", dirName: nil),
            box.account("second", dirName: ".claude-account2"),
        ]
        let preview = try box.preview(accounts)
        #expect(preview.contains("alias claude2="))
        #expect(!preview.contains("main"))
        #expect(!preview.contains("desktopOnly"))
        #expect(preview.components(separatedBy: "\n").filter { $0.hasPrefix("alias ") }.count == 1)
    }

    @Test func enginePathAndAbsoluteDirsAreUsed() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        var outside = box.account("out", dirName: nil)
        outside.cliConfigDir = "/opt/claude-dirs/.claude-account9"
        let preview = try box.preview([outside], engine: "/Applications/ClaudeAccounts.app/Contents/MacOS/claude-accounts")
        #expect(preview.contains(
            "alias claude9='/Applications/ClaudeAccounts.app/Contents/MacOS/claude-accounts ensure-cli out --quiet; CLAUDE_CONFIG_DIR=/opt/claude-dirs/.claude-account9 claude'"
        ))
        // A tilde path is written with $HOME too.
        var tilde = box.account("t", dirName: nil)
        tilde.cliConfigDir = "~/.claude-account4"
        #expect(try previewAliasBlock(accounts: [tilde], home: box.home).contains("CLAUDE_CONFIG_DIR=$HOME/.claude-account4 claude'"))
    }

    @Test func quotesInValuesAreEscapedThePosixWay() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        let accounts = [box.account("second", dirName: ".claude-account2")]
        // A space needs quoting inside the alias body; the single quotes of that quoting are escaped for the alias itself.
        let spaced = try box.preview(accounts, engine: "/Apps/My Tools/claude-accounts")
        #expect(spaced.contains("alias claude2=''\\''/Apps/My Tools/claude-accounts'\\'' ensure-cli second --quiet;"))
    }

    @Test func aliasLineRunsInAShell() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        // Evaluates the generated line in /bin/sh and prints the alias body back: it must round trip.
        let accounts = [box.account("second", dirName: ".claude-account2")]
        let engine = "/it's here/claude-accounts"
        let block = try box.preview(accounts, engine: engine)
        let aliasLine = try #require(block.components(separatedBy: "\n").first { $0.hasPrefix("alias ") })

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "\(aliasLine)\nalias claude2"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.environment = ["HOME": "/home-for-test"]
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let printed = String(decoding: data, as: UTF8.self)
        // sh prints `claude2='<body>'` with its own quoting; the body must hold the quoted engine path.
        #expect(printed.hasPrefix("claude2="))
        #expect(printed.contains("ensure-cli second --quiet; CLAUDE_CONFIG_DIR=$HOME/.claude-account2 claude"))
        #expect(printed.contains("here/claude-accounts"))
    }

    @Test func invalidValuesThrow() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        var newlineDir = box.account("a", dirName: nil)
        newlineDir.cliConfigDir = "/tmp/x\n; rm -rf ~"
        #expect(throws: ShellAliasError.invalidValue("cliConfigDir of a")) { try box.preview([newlineDir]) }
        #expect(throws: ShellAliasError.self) { try box.apply([newlineDir]) }

        var newlineId = box.account("bad\nid", dirName: ".claude-account2")
        newlineId.label = "x"
        #expect(throws: ShellAliasError.self) { try box.preview([newlineId]) }
        #expect(throws: ShellAliasError.self) { try box.preview([box.account("", dirName: ".claude-account2")]) }

        #expect(throws: ShellAliasError.self) {
            try box.preview([box.account("a", dirName: ".claude-account2")], engine: "bad\nengine")
        }
        #expect(throws: ShellAliasError.self) {
            try box.preview([box.account("a", dirName: ".claude-account2")], engine: "")
        }
        // A relative config folder cannot be written into a shell alias.
        var relative = box.account("a", dirName: nil)
        relative.cliConfigDir = "relative/dir"
        #expect(throws: ShellAliasError.self) { try box.preview([relative]) }
        // Two accounts that would get the same alias name.
        #expect(throws: ShellAliasError.self) {
            try box.preview([box.account("a", dirName: ".claude-account2"), box.account("b", dirName: "other/.claude-account2")])
        }
        // Nothing was written by any failed call.
        #expect(!FileManager.default.fileExists(atPath: box.zshrc.path))
        #expect(box.backupNames().isEmpty)
    }

    @Test func crlfFileOutsideTheBlockIsKept() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        let accounts = [box.account("second", dirName: ".claude-account2")]
        let head = Array("export A=1\r\n\r\n".utf8)
        let tail = Array("export B=2\r\n".utf8)
        let marker = Array("\(endMarker)\r\n".utf8)
        try box.writeBytes(head + Array("\(startMarker)\r\nalias a='1'\r\n".utf8) + marker + tail)
        try box.apply(accounts)
        let new = try box.readBytes()
        #expect(Array(new.prefix(head.count)) == head)
        #expect(Array(new.suffix(marker.count + tail.count)) == marker + tail)
        let text = String(decoding: new, as: UTF8.self)
        #expect(!text.contains("alias a="))
        #expect(text.contains("alias claude2="))

        // Appending to a CRLF file keeps its bytes as they were; the block follows after one blank line.
        let original = Array("export A=1\r\n".utf8)
        try box.writeBytes(original)
        try box.apply(accounts)
        let appended = try box.readBytes()
        #expect(Array(appended.prefix(original.count)) == original)
        #expect(Array(appended.dropFirst(original.count).prefix(1 + startMarker.utf8.count + 1))
            == Array("\n\(startMarker)\n".utf8))
        #expect(Array(appended.suffix(endMarker.utf8.count + 1)) == Array("\(endMarker)\n".utf8))
    }

    @Test func fileWithoutTrailingNewline() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        let accounts = [box.account("second", dirName: ".claude-account2")]
        // Append: the last line is terminated, then one blank line, then the block.
        try box.writeBytes(Array("export A=1".utf8))
        try box.apply(accounts)
        let appended = try box.readBytes()
        let appendedHead = Array("export A=1\n\n\(startMarker)\n".utf8)
        #expect(Array(appended.prefix(appendedHead.count)) == appendedHead)
        #expect(Array(appended.suffix(endMarker.utf8.count + 1)) == Array("\(endMarker)\n".utf8))

        // A block that is the last bytes of the file without a newline keeps that.
        try box.writeBytes(Array("export A=1\n\(startMarker)\nalias a='1'\n\(endMarker)".utf8))
        try box.apply(accounts)
        let replaced = try box.readBytes()
        let replacedHead = Array("export A=1\n\(startMarker)\nalias claude2=".utf8)
        #expect(Array(replaced.prefix(replacedHead.count)) == replacedHead)
        #expect(Array(replaced.suffix(endMarker.utf8.count + 1)) == Array("\n\(endMarker)".utf8))
    }

    @Test func corruptBlockThrowsAndChangesNothing() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        let accounts = [box.account("second", dirName: ".claude-account2")]
        let cases = [
            "export A=1\n\(startMarker)\nalias a='1'\n",
            "export A=1\nalias a='1'\n\(endMarker)\n",
            "\(endMarker)\nalias a='1'\n\(startMarker)\n",
            "\(startMarker)\n\(endMarker)\n\(startMarker)\n\(endMarker)\n",
            "\(startMarker)\n\(startMarker)\n\(endMarker)\n",
        ]
        for original in cases {
            try box.write(original)
            #expect(throws: ShellAliasError.self) { try box.apply(accounts) }
            #expect(throws: ShellAliasError.self) { try box.remove() }
            #expect(throws: ShellAliasError.self) { try box.apply([]) }
            #expect(try box.read() == original)
        }
        #expect(box.backupNames().isEmpty)
        // The error is the corruptBlock case.
        try box.write(cases[0])
        do {
            try box.apply(accounts)
            Issue.record("expected a throw")
        } catch let error as ShellAliasError {
            guard case .corruptBlock = error else {
                Issue.record("wrong error \(error)")
                return
            }
            #expect(!error.localizedDescription.isEmpty)
        }
    }

    @Test func symlinkedZshrcIsWrittenThroughNotReplaced() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        let target = box.root.appendingPathComponent("dotfiles/zshrc-real")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try box.write("export A=1\n", to: target)
        try FileManager.default.createSymbolicLink(atPath: box.zshrc.path, withDestinationPath: target.path)

        try box.apply([box.account("second", dirName: ".claude-account2")])
        // The link is still a link to the same file, and the file holds the block.
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: box.zshrc.path) == target.path)
        #expect(try box.read(target).contains(startMarker))
        #expect(try box.read(target).hasPrefix("export A=1\n"))
        // The backup is a plain copy of the old content.
        let name = try #require(box.backupNames().first)
        let backup = box.backups.appendingPathComponent(name)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: backup.path)) == nil)
        #expect(try box.read(backup) == "export A=1\n")

        try box.remove()
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: box.zshrc.path) == target.path)
        #expect(try box.read(target) == "export A=1\n")
    }

    @Test func permissionsAreKept() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        try box.write("export A=1\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: box.zshrc.path)
        try box.apply([box.account("second", dirName: ".claude-account2")])
        let permissions = try FileManager.default.attributesOfItem(atPath: box.zshrc.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
    }

    @Test func backupNamesNeverCollide() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        try box.write("export A=1\n")
        // Each change backs up the file as it was; many changes inside one second still get distinct names.
        for number in 2...6 {
            try box.apply([box.account("second", dirName: ".claude-account\(number)")])
        }
        let names = box.backupNames()
        #expect(names.count == 5)
        #expect(Set(names).count == 5)
        for name in names {
            #expect(name.range(of: #"^zshrc-\d{8}-\d{6}-\d+$"#, options: .regularExpression) != nil)
        }
        // Every backup holds a different earlier state, none was overwritten.
        let contents = try names.map { try box.read(box.backups.appendingPathComponent($0)) }
        #expect(Set(contents).count == 5)
        #expect(contents.contains("export A=1\n"))
    }

    @Test func noBackupAndNoWriteWhenNothingChanges() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        let accounts = [box.account("second", dirName: ".claude-account2")]
        try box.write("export A=1\n")
        try box.apply(accounts)
        #expect(box.backupNames().count == 1)
        let modified = try FileManager.default.attributesOfItem(atPath: box.zshrc.path)[.modificationDate] as? Date
        try box.apply(accounts)
        #expect(box.backupNames().count == 1)
        #expect(try FileManager.default.attributesOfItem(atPath: box.zshrc.path)[.modificationDate] as? Date == modified)

        // No block and nothing to add: no file created, no backup.
        let other = try AliasBox()
        defer { other.cleanup() }
        try other.apply([other.account("main", dirName: nil, isDefault: true)])
        try other.remove()
        #expect(!FileManager.default.fileExists(atPath: other.zshrc.path))
        #expect(other.backupNames().isEmpty)

        // A file without a block is not touched by remove.
        try other.write("export A=1\n")
        try other.remove()
        try other.apply([])
        #expect(try other.read() == "export A=1\n")
        #expect(other.backupNames().isEmpty)
    }

    @Test func removeTakesTheBlockAndItsPrecedingBlankLine() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        func check(_ before: String, becomes after: String) throws {
            try box.writeBytes(Array(before.utf8))
            try box.remove()
            #expect(try box.readBytes() == Array(after.utf8))
        }
        let original = "export A=1\n# comment\n"
        try box.writeBytes(Array(original.utf8))
        try box.apply([box.account("second", dirName: ".claude-account2")])
        try box.remove()
        #expect(try box.readBytes() == Array(original.utf8))

        // Lines after the block stay.
        try check("export A=1\n\n\(startMarker)\nalias a='1'\n\(endMarker)\nexport B=2\n", becomes: "export A=1\nexport B=2\n")
        // A block at the very top, and a block that is the whole file.
        try check("\(startMarker)\n\(endMarker)\nexport B=2\n", becomes: "export B=2\n")
        try check("\(startMarker)\n\(endMarker)\n", becomes: "")
        // CRLF: the blank line and block lines go, the other lines keep their CRLF.
        try check(
            "export A=1\r\n\r\n\(startMarker)\r\nalias a='1'\r\n\(endMarker)\r\nexport B=2\r\n",
            becomes: "export A=1\r\nexport B=2\r\n"
        )
        // A block at the end of the file without a final newline.
        try check("export A=1\n\n\(startMarker)\n\(endMarker)", becomes: "export A=1\n")
    }

    @Test func linesOutsideTheMarkersAreNeverTouched() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        // The hand written claude2 alias of the real file stays, whatever is applied.
        let handWritten = "alias claude2='claude-add-account 2 --quiet; CLAUDE_CONFIG_DIR=$HOME/.claude-account2 claude'\n"
        try box.write("export A=1\n" + handWritten)
        try box.apply([box.account("second", dirName: ".claude-account2")])
        #expect(try box.read().hasPrefix("export A=1\n" + handWritten))
        try box.remove()
        #expect(try box.read() == "export A=1\n" + handWritten)
    }

    @Test func markersMustMatchExactly() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        // Indented or extended marker text is ordinary text, not a marker.
        let original = "  \(startMarker)\n\(startMarker) extra\nexport A=1\n"
        try box.write(original)
        try box.apply([box.account("second", dirName: ".claude-account2")])
        #expect(try box.read().hasPrefix(original + "\n\(startMarker)\n"))
    }

    // MARK: - Read errors and links

    @Test func unreadableFileThrowsAndIsNeverTreatedAsMissing() throws {
        if getuid() == 0 { try Test.cancel("running as root: a mode 000 file is still readable, so this case cannot be tested") }
        let box = try AliasBox()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: box.zshrc.path)
            box.cleanup()
        }
        let original = Array("export A=1\n\(startMarker)\nalias a='1'\n\(endMarker)\n".utf8)
        try box.writeBytes(original)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: box.zshrc.path)

        let accounts = [box.account("second", dirName: ".claude-account2")]
        #expect(throws: ShellAliasError.self) { try box.apply(accounts) }
        #expect(throws: ShellAliasError.self) { try box.remove() }
        #expect(throws: ShellAliasError.self) { try box.apply([]) }
        do {
            try box.apply(accounts)
            Issue.record("expected a throw")
        } catch let error as ShellAliasError {
            guard case .unreadable(let why) = error else {
                Issue.record("wrong error \(error)")
                return
            }
            #expect(why.contains(box.zshrc.lastPathComponent))
        }
        #expect(box.backupNames().isEmpty)

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: box.zshrc.path)
        #expect(try box.readBytes() == original)
    }

    @Test func folderAtTheZshrcPathThrows() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        try FileManager.default.createDirectory(at: box.zshrc, withIntermediateDirectories: true)
        let accounts = [box.account("second", dirName: ".claude-account2")]
        #expect(throws: ShellAliasError.self) { try box.apply(accounts) }
        #expect(throws: ShellAliasError.self) { try box.remove() }
        var isFolder: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: box.zshrc.path, isDirectory: &isFolder) && isFolder.boolValue)
        #expect(box.backupNames().isEmpty)
    }

    @Test func danglingSymlinkThrowsAndIsNeverReplaced() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        let missing = box.root.appendingPathComponent("dotfiles/not-there")
        try FileManager.default.createSymbolicLink(atPath: box.zshrc.path, withDestinationPath: missing.path)
        let accounts = [box.account("second", dirName: ".claude-account2")]

        #expect(throws: ShellAliasError.danglingLink(box.zshrc.path)) { try box.apply(accounts) }
        #expect(throws: ShellAliasError.danglingLink(box.zshrc.path)) { try box.remove() }
        #expect(throws: ShellAliasError.danglingLink(box.zshrc.path)) { try box.apply([]) }
        // Still a link to the same missing target; nothing was created and nothing backed up.
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: box.zshrc.path) == missing.path)
        #expect(!FileManager.default.fileExists(atPath: missing.path))
        #expect(!FileManager.default.fileExists(atPath: missing.deletingLastPathComponent().path))
        #expect(box.backupNames().isEmpty)
    }

    @Test func wordsStartingWithEqualsOrPercentAreQuoted() throws {
        let box = try AliasBox()
        defer { box.cleanup() }
        let accounts = [box.account("=eq", dirName: ".claude-account2")]
        let preview = try box.preview(accounts, engine: "=engine")
        #expect(preview.contains("'\\''=engine'\\'' ensure-cli '\\''=eq'\\'' --quiet;"))
        let percent = try box.preview([box.account("%1", dirName: ".claude-account2")], engine: "%engine")
        #expect(percent.contains("'\\''%engine'\\'' ensure-cli '\\''%1'\\'' --quiet;"))
        // Plain values stay unquoted.
        #expect(try box.preview([box.account("plain", dirName: ".claude-account2")]).contains("'claude-accounts ensure-cli plain --quiet;"))
    }

    @Test func aliasLineRunsInZsh() throws {
        if !FileManager.default.isExecutableFile(atPath: "/bin/zsh") { try Test.cancel("no /bin/zsh on this machine") }
        let box = try AliasBox()
        defer { box.cleanup() }
        let fm = FileManager.default
        let stubs = box.root.appendingPathComponent("it's stubs", isDirectory: true)
        let otherHome = box.root.appendingPathComponent("other-home", isDirectory: true)
        let log = box.root.appendingPathComponent("run.log")
        try fm.createDirectory(at: stubs, withIntermediateDirectories: true)
        try fm.createDirectory(at: otherHome, withIntermediateDirectories: true)
        // The engine fails on purpose: `;` must still start the second command.
        let engine = stubs.appendingPathComponent("claude-accounts")
        try Data("#!/bin/sh\necho \"engine: $*\" >> '\(log.path)'\nexit 1\n".utf8).write(to: engine)
        let claude = stubs.appendingPathComponent("claude")
        try Data("#!/bin/sh\necho \"claude: $CLAUDE_CONFIG_DIR\" >> '\(log.path)'\n".utf8).write(to: claude)
        for url in [engine, claude] { try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }

        // The block is made for one home, and run with another: `$HOME` must be read when the alias runs.
        let accounts = [box.account("sec ond", dirName: ".claude-account2")]
        let block = try box.preview(accounts, engine: engine.path)
        let blockFile = box.root.appendingPathComponent("block.zsh")
        try Data(block.utf8).write(to: blockFile)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", "-c", "source '\(blockFile.path)'\neval claude2"]
        process.environment = ["HOME": otherHome.path, "PATH": "\(stubs.path):/usr/bin:/bin"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()

        #expect(try box.read(log) == "engine: ensure-cli sec ond --quiet\nclaude: \(otherHome.path)/.claude-account2\n")
    }
}
