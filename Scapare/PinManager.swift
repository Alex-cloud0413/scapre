import AppKit

final class PinManager {
    static let shared = PinManager()
    private(set) var controllers: [PinWindowController] = []
    var captureWindowIDs: Set<CGWindowID> { Set(controllers.compactMap(\.captureWindowID)) }
    private enum ArchiveState { case untouched, inUse, unreadable }
    private var archiveState = ArchiveState.untouched
    private var saveTask: Task<Void, Never>?
    private(set) var lastSaveError: String?
    var onChange: (() -> Void)?
    private let store: PinStore

    init(store: PinStore? = nil) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.store = store ?? PinStore(url: base.appendingPathComponent("Scapare/Pins.json"))
    }

    @discardableResult
    func add(_ image: NSImage, frame: CGRect? = nil, originalData: Data? = nil, sourceText: String? = nil, sourceHTML: String? = nil,
             onError: (Error) -> Void = { AppDialogs.error($0.localizedDescription) }) -> Bool {
        do {
            try addImage(image, frame: frame, originalData: originalData, sourceText: sourceText, sourceHTML: sourceHTML)
            return true
        } catch {
            onError(error)
            return false
        }
    }

    func addImage(_ image: NSImage, frame: CGRect? = nil, originalData: Data? = nil,
                  sourceText: String? = nil, sourceHTML: String? = nil) throws {
        guard let data = originalData ?? image.pngData else { throw ImageError.decode }
        _ = try ImageInputs.decode(data)
        var record = try makeRecord(image, data: data, frame: frame)
        record.sourceText = sourceText
        record.sourceHTML = sourceHTML
        try accept([record])
    }

    func addFiles(_ urls: [URL]) throws {
        guard urls.count <= PinStore.capacity else { throw ImageError.tooLarge }
        let records = try urls.map { url in
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            return try makeRecord(ImageInputs.decode(data), data: data)
        }
        try accept(records)
    }

    private func makeRecord(_ image: NSImage, data: Data, frame: CGRect? = nil) throws -> PinRecord {
        let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1200, height: 800)
        let ratio = image.size.width / max(1, image.size.height)
        let w = min(600, screen.width * 0.7, image.size.width), h = min(screen.height * 0.7, w / ratio)
        let rect = frame ?? CGRect(x: screen.midX - h * ratio / 2, y: screen.midY - h / 2, width: h * ratio, height: h)
        guard [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite),
              rect.width > 0, rect.width < 60_000, rect.height > 0, rect.height < 60_000 else { throw ImageError.incompatible }
        var record = PinRecord(imageData: data, frame: rect)
        record.opacity = AppearanceSettings.options.pinOpacity
        return record
    }

    private func accept(_ records: [PinRecord]) throws {
        guard !records.isEmpty else { return }
        guard records.count <= PinStore.capacity else { throw ImageError.tooLarge }
        if controllers.count + records.count > PinStore.capacity {
            // Commit the new generation before releasing any visible or hidden pins.
            if archiveState != .unreadable && SettingsManager.restorePins {
                try store.write(records, replacingHistory: true)
                archiveState = .inUse
                lastSaveError = nil
            } else if archiveState == .inUse {
                // Persistence was disabled after this session loaded or saved the old pins.
                try store.write([], replacingHistory: true)
                archiveState = .untouched
                lastSaveError = nil
            }
            saveTask?.cancel()
            controllers.forEach { $0.dispose() }
            controllers.removeAll()
            records.forEach(install)
            onChange?()
        } else {
            records.forEach(install)
            changed()
        }
    }

    private func install(_ record: PinRecord) {
        let controller = PinWindowController(record: record)
        controller.onChange = { [weak self] in self?.changed() }
        controllers.append(controller); controller.showIfVisible()
    }
    func pasteClipboard() {
        do {
            let pb = NSPasteboard.general
            if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
                try addFiles(urls)
            } else {
                let image = try ImageInputs.clipboard()
                let isImage = pb.data(forType: .png) != nil || pb.data(forType: .tiff) != nil
                add(image, sourceText: isImage ? nil : pb.string(forType: .string).map { String($0.prefix(100_000)) }, sourceHTML: isImage ? nil : pb.string(forType: .html).map { String($0.prefix(300_000)) })
            }
        } catch { AppDialogs.error(error.localizedDescription) }
    }
    func restore() {
        guard SettingsManager.restorePins,
              FileManager.default.fileExists(atPath: store.url.path) || FileManager.default.fileExists(atPath: store.backupURL.path) else { return }
        do {
            for pin in try store.read() { install(pin) }
            archiveState = .inUse
            lastSaveError = nil
        } catch {
            archiveState = .unreadable
            lastSaveError = "贴图恢复失败，原始备份仍保留；可手动导出当前贴图：" + error.localizedDescription
        }
    }
    func changed() {
        onChange?(); saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
            self?.saveNow()
        }
    }
    func saveNow() {
        guard SettingsManager.restorePins, archiveState != .unreadable else { return }
        do {
            try store.write(controllers.map(\.record))
            archiveState = .inUse
            lastSaveError = nil
        }
        catch { lastSaveError = error.localizedDescription }
        onChange?()
    }
    func showAll() { controllers.forEach { $0.setHidden(false) }; changed() }
    func hideAll() { controllers.forEach { $0.setHidden(true) }; changed() }
    func restoreMouseInteraction() { controllers.forEach { $0.setClickThrough(false) } }
    func solo(_ selected: PinWindowController) { controllers.forEach { $0.setHidden($0 !== selected) }; changed() }
    func remove(_ ids: Set<UUID>) {
        controllers.filter { ids.contains($0.record.id) }.forEach { $0.dispose() }
        controllers.removeAll { ids.contains($0.record.id) }; changed()
    }
    func exportPins(_ pins: [PinRecord]? = nil) {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "Scapare 可编辑贴图备份.json"
        panel.message = "可编辑备份包含原图和标注。若要分享打码后的图片，请使用「保存为图片」。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try JSONEncoder().encode(PinArchive(pins: pins ?? controllers.map(\.record))).write(to: url, options: .atomic) }
        catch { AppDialogs.error(error.localizedDescription) }
    }
    func archiveData(group: String? = nil) throws -> Data {
        try JSONEncoder().encode(PinArchive(pins: controllers.map(\.record).filter { group == nil || $0.group == group }))
    }
    func importData(_ data: Data) throws {
        let records = try PinStore.decode(data).map { source in
            var record = source
            record.id = UUID()
            return record
        }
        try accept(records)
    }
    func importPins() {
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 180_000_000 else { throw ImageError.tooLarge }
            try importData(Data(contentsOf: url))
        } catch { AppDialogs.error(error.localizedDescription) }
    }
}
