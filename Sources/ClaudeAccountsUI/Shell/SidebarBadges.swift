import Foundation

extension AppModel {
    /// The count or mark at the right of a sidebar row: what needs a look on that page.
    func badge(_ selection: Selection) -> SidebarBadge? {
        guard workspace.settings.showCounts else { return nil }
        switch selection {
        case .plugins:
            let count = workspace.library.plugins.filter { !$0.market && $0.hasUpdate && !$0.installedOn.isEmpty }.count
            return count > 0 ? SidebarBadge(text: "\(count)", kind: .count) : nil
        case .unused:
            let count = unusedItems.filter { $0.state == .unused }.count
            return count > 0 ? SidebarBadge(text: "\(count)", kind: .count) : nil
        case .limits:
            // There are no percentages: the badge counts the accounts Claude said are out, and each group that shares its
            // conversations once when one of them was told of a limit.
            let count = countedIds.filter { workspace.watch.outNow($0, now: now()) != nil || workspace.watch.sharedHit($0, now: now()) != nil }.count
            return count > 0 ? SidebarBadge(text: "\(count)", kind: .red) : nil
        case .health:
            let count = workspace.safety.checks.filter { $0.status != .ok }.count
            return count > 0 ? SidebarBadge(text: "\(count)", kind: .amber) : nil
        default:
            return nil
        }
    }
}
