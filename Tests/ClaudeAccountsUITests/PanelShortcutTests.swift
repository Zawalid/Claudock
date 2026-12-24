import AppKit
import Testing
@testable import ClaudeAccountsUI

/// The keys that open the session panel: what can be recorded, how it is written and how it is kept.
@MainActor
@Suite(.serialized) struct PanelShortcutTests {
    private func record(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ character: String? = nil) -> PanelShortcut.Recorded {
        PanelShortcut.record(keyCode: code, flags: flags, character: character)
    }

    private func title(_ recorded: PanelShortcut.Recorded) -> String? {
        guard case .set(let shortcut) = recorded else { return nil }
        return shortcut.title
    }

    @Test func anyKeyWithControlOrOptionIsTakenAndWrittenTheWayMacOSWritesIt() {
        #expect(title(record(38, [.command, .option], "j")) == "⌥⌘J")
        #expect(title(record(38, [.command, .option, .shift, .control], "j")) == "⌃⌥⇧⌘J")
        #expect(title(record(49, [.control], " ")) == "⌃Space")
        #expect(title(record(49, [.command], " ")) == "⌘Space")
        #expect(title(record(125, [.command, .control])) == "⌃⌘↓")
        #expect(title(record(38, [.command, .shift], "j")) == "⇧⌘J")
        // A function key needs nothing with it.
        #expect(title(record(96, [])) == "F5")
        // The keys that only say which keys are on the pad are not modifiers of their own.
        #expect(title(record(96, [.function, .numericPad])) == "F5")
    }

    @Test func aKeyWithNothingToShowIsNamedOrLeftAlone() {
        #expect(title(record(76, [.command, .option], "\u{3}")) == "⌥⌘⌅")
        #expect(record(114, [.command, .option], "\u{F746}") == .refused("That key cannot be used."))
        #expect(record(71, [.control], "\u{F739}") == .refused("That key cannot be used."))
    }

    @Test func keysThatWouldBreakTypingAreNotTaken() {
        #expect(record(38, [], "j") == .refused("Add ⌘, ⌥ or ⌃ to it."))
        #expect(record(38, [.shift], "J") == .refused("Add ⌘, ⌥ or ⌃ to it."))
        // Command and one letter belongs to the app in front, such as ⌘C.
        #expect(record(8, [.command], "c") == .refused("⌘C belongs to the app you are in. Add ⌥, ⌃ or ⇧."))
        #expect(record(43, [.command], ",") == .refused("⌘, belongs to the app you are in. Add ⌥, ⌃ or ⇧."))
    }

    @Test func escapeKeepsWhatWasThereAndDeleteTurnsItOff() {
        #expect(record(53, []) == .cancel)
        #expect(record(51, []) == .set(.off))
        #expect(record(117, [.function]) == .set(.off))
    }

    @Test func itIsKeptAndTheShortcutsOfEarlierVersionsStillWork() throws {
        let before = UserDefaults.standard.object(forKey: PanelShortcut.key)
        defer {
            if let before { UserDefaults.standard.set(before, forKey: PanelShortcut.key) } else { UserDefaults.standard.removeObject(forKey: PanelShortcut.key) }
        }
        UserDefaults.standard.removeObject(forKey: PanelShortcut.key)
        #expect(PanelShortcut.current == .standard && PanelShortcut.current.title == "⌥⌘K")
        for (old, title) in [("optionCommandK", "⌥⌘K"), ("controlCommandK", "⌃⌘K"), ("controlOptionSpace", "⌃⌥Space"), ("off", "Off")] {
            UserDefaults.standard.set(old, forKey: PanelShortcut.key)
            #expect(PanelShortcut.current.title == title)
        }
        let settings = WindowSettings()
        var told: [PanelShortcut] = []
        settings.shortcutChanged = { told.append($0) }
        guard case .set(let chosen) = record(38, [.control, .option], "j") else { return }
        settings.panelShortcut = chosen
        #expect(PanelShortcut.current == chosen && told == [chosen])
        settings.panelShortcut = .off
        #expect(PanelShortcut.current == .off && PanelShortcut.current.combination == nil)
    }

    @Test func theShortcutIsLetGoWhileNewKeysAreChosen() {
        let settings = WindowSettings()
        var told: [PanelShortcut] = []
        settings.shortcutChanged = { told.append($0) }
        settings.recordingShortcut = true
        settings.recordingShortcut = false
        #expect(told == [.off, settings.panelShortcut])
    }

    @Test func theWaitingCountCanBeHiddenAndStaysHidden() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = WindowSettings()
        first.load(from: url)
        #expect(first.showsWaiting)
        first.showsWaiting = false
        let second = WindowSettings()
        second.load(from: url)
        #expect(!second.showsWaiting)
    }
}
