import AppKit

// PinManager and PinStore run unmodified. Replacing presentation and app preferences
// lets the tests exercise the real pin operations without opening windows or user data.
final class PinWindowController {
    var record: PinRecord
    var onChange: (() -> Void)?
    var captureWindowID: CGWindowID? { nil }
    private(set) var disposed = false
    private(set) var presented = false
    init(record: PinRecord) { self.record = record }
    func showIfVisible() { presented = !record.hidden }
    func setClickThrough(_ value: Bool) {}
    func setHidden(_ hidden: Bool) { record.hidden = hidden }
    func dispose() { disposed = true; presented = false }
}
enum SettingsManager { static var restorePins = true }
enum AppearanceSettings {
    struct Options { var pinOpacity = 1.0 }
    static let options = Options()
    static func font(size: CGFloat, weight: CGFloat = 0, name: String? = nil) -> NSFont {
        fatalError("No font lookup is expected")
    }
}
enum AppDialogs { static func error(_ message: String) { fatalError("Unexpected modal dialog: " + message) } }
enum ImageWorkspace { static func open(_ image: NSImage, title: String) { fatalError("Unexpected editor window") } }
