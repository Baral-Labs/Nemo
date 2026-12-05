import AppKit
import SwiftUI
@preconcurrency import EventKit
import OSLog
import NemoCore

/// The app's EventKit store, access requests and change notifications, shared by Calendar and Reminders.
@MainActor
final class AgendaStore {
    static let shared = AgendaStore()

    nonisolated(unsafe) let store = EKEventStore()
    private var observers: [@MainActor () -> Void] = []
    private var changeObserver: (any NSObjectProtocol)?
    let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Agenda")

    static let calendarPrivacyURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
    static let remindersPrivacyURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders"

    private init() {
        changeObserver = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.observers.forEach { $0() } }
        }
    }

    func onChange(_ handler: @escaping @MainActor () -> Void) {
        observers.append(handler)
    }

    func ensureAccess(to type: EKEntityType) async -> Bool {
        switch EKEventStore.authorizationStatus(for: type) {
        case .fullAccess:
            return true
        case .notDetermined:
            do {
                let granted = type == .event
                    ? try await store.requestFullAccessToEvents()
                    : try await store.requestFullAccessToReminders()
                if granted { store.reset() }
                return granted
            } catch {
                logger.error("EventKit access request failed: \(error.localizedDescription, privacy: .public)")
                return false
            }
        default:
            return false
        }
    }

    static func accessItem(for type: EKEntityType) -> SearchItem {
        let name = type == .event ? "Calendars" : "Reminders"
        return SearchItem(
            stableKey: "agenda.access.\(name)",
            title: "Allow Nemo to Access \(name)",
            subtitle: "Open Privacy & Security settings",
            subtype: .systemCommand,
            target: .url(type == .event ? calendarPrivacyURL : remindersPrivacyURL),
            symbolName: "exclamationmark.lock"
        )
    }

    nonisolated static func hex(_ color: CGColor?) -> String? {
        guard let color, let rgb = NSColor(cgColor: color)?.usingColorSpace(.sRGB) else { return nil }
        return HexColor.string(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
    }
}

/// Calendar and list colors for result-row icons, keyed by item stable key.
@MainActor
final class AgendaColors {
    static let shared = AgendaColors()
    private var colors: [String: String] = [:]

    func set(_ hex: String?, for key: String) { colors[key] = hex }

    func icon(for item: SearchItem) -> NSImage {
        let color = colors[item.stableKey].flatMap(NSColor.init(hex:)) ?? .systemGray
        let isReminder = item.subtype == .reminder
        return NSImage(size: NSSize(width: 22, height: 22), flipped: false) { rect in
            if isReminder {
                let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 4, dy: 4))
                ring.lineWidth = 1.6
                color.setStroke()
                ring.stroke()
            } else {
                color.setFill()
                NSBezierPath(roundedRect: NSRect(x: 9, y: 3, width: 4, height: 16), xRadius: 2, yRadius: 2).fill()
            }
            return true
        }
    }
}

extension NSColor {
    convenience init?(hex: String) {
        guard let c = HexColor.components(hex) else { return nil }
        self.init(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1)
    }
}

extension Color {
    init(hex: String?, fallback: Color = .secondary) {
        if let hex, let c = HexColor.components(hex) {
            self.init(.sRGB, red: c.red, green: c.green, blue: c.blue)
        } else {
            self = fallback
        }
    }
}

/// A labeled detail row: icon, small caption and value; clicking opens `link`, hovering (or keyboard focus)
/// shows a copy button.
struct DetailRow: View {
    let label: String
    let value: String
    let symbol: String
    var link: String?
    let context: ScopeActionContext
    var isFocused = false
    @State private var isHovered = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .padding(.top, 15)
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 13))
                    .foregroundStyle(link == nil ? Color.primary : Color.accentColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 4)
            Button {
                context.copy(value)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .help("Copy \(label)")
            .opacity(isHovered || isFocused ? 1 : 0)
            .padding(.top, 15)
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(isFocused ? LauncherTheme.selection : isHovered ? Color.primary.opacity(0.06) : .clear))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { if let link { context.open(link) } }
    }
}
