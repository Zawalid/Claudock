import AppKit
import SwiftUI
import ClaudeAccountsCore

/// SF Symbols used by the interface (BUILD-BRIEF section 2, "Icons"). Symbols only, medium weight.
enum Glyph {
    static let accounts = "person.2.fill"
    static let backups = "clock.arrow.circlepath"
    static let library = "books.vertical.fill"
    static let usage = "chart.bar.fill"
    static let limits = "gauge.with.needle.fill"
    static let settings = "gearshape.fill"
    static let lock = "lock.fill"
    static let chats = "bubble.left.and.bubble.right.fill"
    static let transcripts = "tray.full.fill"
    static let claudeMD = "doc.text.fill"
    static let agents = "person.crop.square.filled.and.at.rectangle"
    static let skills = "puzzlepiece.extension.fill"
    static let terminal = "terminal.fill"
    static let folder = "folder.fill"
    static let launcher = "app.badge.fill"
    static let archive = "archivebox.fill"
    static let tools = "wrench.and.screwdriver.fill"
    static let sidebar = "sidebar.left"
    static let trash = "trash.fill"
    static let pencil = "pencil"
    static let undo = "arrow.uturn.backward"
    static let refresh = "arrow.clockwise"
    static let ok = "checkmark.circle.fill"
    static let warn = "exclamationmark.triangle.fill"
    static let plus = "plus"
    static let chevron = "chevron.right"
    static let copy = "doc.on.doc"
    static let arrow = "arrow.right"
    static let check = "checkmark"
    static let list = "list.bullet.rectangle.fill"
    static let appearance = "circle.lefthalf.filled"
}

/// One symbol at a size, medium weight, in the current foreground style.
struct Symbol: View {
    var name: String
    var size: CGFloat = 14

    init(_ name: String, size: CGFloat = 14) {
        self.name = name
        self.size = size
    }

    var body: some View {
        Image(systemName: name)
            .font(.system(size: size, weight: .medium))
            .accessibilityHidden(true)
    }
}

/// The five colours an account can have. Colour belongs to accounts only.
public enum AccountColor: String, CaseIterable, Sendable {
    case cobalt, jade, violet, rose, graphite

    var color: Color {
        switch self {
        case .cobalt: return Tone.cobalt
        case .jade: return Tone.jade
        case .violet: return Tone.violet
        case .rose: return Tone.rose
        case .graphite: return Tone.graphite
        }
    }

    public var displayName: String { rawValue.capitalized }

    /// The colour of an account: the one stored in the account list, else a stable pick (see `BadgeColor.resolve`).
    public static func resolve(for account: AccountCopy) -> AccountColor {
        AccountColor(rawValue: BadgeColor.resolve(for: account).rawValue) ?? .graphite
    }

    var badgeColor: BadgeColor { BadgeColor(rawValue: rawValue) ?? .graphite }
}

/// The account's badge in a filled circle: a vertical gradient from the colour mixed 20% with white to the colour,
/// and a faint highlight along the top edge.
struct Avatar: View {
    var text: String
    var color: Color
    var size: CGFloat = 32

    var body: some View {
        Text(text)
            .font(.system(size: size * (text.count > 2 ? 0.34 : 0.42), weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(width: size, height: size)
            .background(Circle().fill(LinearGradient(colors: [color.mix(with: .white, by: 0.2), color], startPoint: .top, endPoint: .bottom)))
            .overlay {
                Circle()
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.35)), lineWidth: 0.8)
            }
            .accessibilityHidden(true)
    }
}

extension Avatar {
    /// The avatar of an account copy.
    init(account: AccountCopy, size: CGFloat = 32) {
        let badge = account.badge.trimmingCharacters(in: .whitespaces)
        let text = badge.isEmpty ? (account.label.first.map { String($0).uppercased() } ?? "") : String(badge.prefix(3))
        self.init(text: text, color: AccountColor.resolve(for: account).color, size: size)
    }
}

/// Claude's own icon, read from the installed app (read only). A plain app icon when Claude is not installed.
@MainActor
enum ClaudeIcon {
    static let image: NSImage = {
        let path = LauncherNaming.defaultClaudeAppPath
        return NSWorkspace.shared.icon(forFile: path)
    }()
}

/// The Claude app icon with the account's badge circle at its lower right: what a launcher looks like.
struct AppIconBadge: View {
    var text: String
    var color: Color
    var size: CGFloat = 76
    var ring: Color = Tone.solid

    var body: some View {
        let badge = size * 0.54
        Image(nsImage: ClaudeIcon.image)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .overlay(alignment: .bottomTrailing) {
                Avatar(text: text, color: color, size: badge)
                    .padding(1.5)
                    .background(Circle().fill(ring))
                    .offset(x: size * 0.08, y: size * 0.06)
            }
            .accessibilityHidden(true)
    }
}

extension AppIconBadge {
    init(account: AccountCopy, size: CGFloat = 76, ring: Color = Tone.solid) {
        let badge = account.badge.trimmingCharacters(in: .whitespaces)
        let text = badge.isEmpty ? (account.label.first.map { String($0).uppercased() } ?? "") : String(badge.prefix(3))
        self.init(text: text, color: AccountColor.resolve(for: account).color, size: size, ring: ring)
    }
}

/// A small state dot: green when open, amber when it needs attention.
struct StatusDot: View {
    enum Kind { case open, attention }
    var kind: Kind

    var body: some View {
        Circle()
            .fill(kind == .open ? Tone.fine : Tone.warn)
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
    }
}

/// A rounded tile with a symbol: the icon of a row.
struct IconTile: View {
    var symbol: String
    var size: CGFloat = 30
    var tint: Color = Tone.soft
    var background: Color = Tone.chosen

    var body: some View {
        Symbol(symbol, size: size * 0.43)
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).fill(background))
    }
}
