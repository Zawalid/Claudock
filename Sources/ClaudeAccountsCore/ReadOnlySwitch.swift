import Foundation

/// The window's "Read only" switch, as the command line sees it: the window saves it in
/// `<supportDir>/window-settings.json`, and a launcher brings conversations in by running `sync`, so `sync` has to
/// honour it too. A settings file that exists but cannot be read counts as switched on: nothing is written on a guess.
public func windowReadOnly(supportDir: URL) -> Bool {
    let url = supportDir.appendingPathComponent("window-settings.json")
    guard FileManager.default.fileExists(atPath: url.path) else { return false }
    guard let data = try? Data(contentsOf: url), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else { return true }
    return (object["readOnly"] as? Bool) ?? false
}
