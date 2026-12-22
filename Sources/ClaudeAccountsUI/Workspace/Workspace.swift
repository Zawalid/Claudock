import Foundation
import Observation

/// What the pages show beyond the accounts themselves, filled from the real files by the files models.
@MainActor
@Observable
final class Workspace {
    let settings = WindowSettings()
    let accounts = AccountExtrasStore()
    let sessions = SessionStore()
    let library = LibraryStore()
    let watch = WatchStore()
    let safety = SafetyStore()
}
