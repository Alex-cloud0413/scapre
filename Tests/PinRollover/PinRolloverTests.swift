import AppKit
import ImageIO
import UniformTypeIdentifiers

@main
struct PinRolloverTests {
    @MainActor static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let frame = CGRect(x: 10, y: 10, width: 2, height: 2)
        let image = PixelRaster(width: 2, height: 2, bytes: Array(repeating: 255, count: 16)).image()!
        let buffer = NSMutableData()
        let destination = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        precondition(CGImageDestinationFinalize(destination))
        let png = buffer as Data
        let incoming = try ImageInputs.decode(png)
        func check(_ condition: @autoclosure () throws -> Bool, _ name: String) rethrows {
            guard try condition() else { fatalError("FAIL: " + name) }; print("PASS: " + name)
        }
        func rejects(_ block: () throws -> Void, _ name: String) {
            do { try block(); fatalError("FAIL: " + name) } catch { print("PASS: " + name) }
        }
        func record(_ title: String) -> PinRecord {
            PinRecord(title: title, imageData: png, frame: frame, hidden: true)
        }
        func fixture(_ name: String, _ count: Int) throws -> (PinStore, PinManager) {
            let store = PinStore(url: root.appendingPathComponent(name).appendingPathComponent("Pins.json"))
            try store.write((0..<count).map { record("old-\($0)") })
            let manager = PinManager(store: store)
            manager.restore()
            check(manager.controllers.count == count, "Restored \(name) fixture")
            return (store, manager)
        }

        let (store, manager) = try fixture("single", 99)
        let oldest = manager.controllers
        try manager.addImage(incoming, frame: frame, originalData: png)
        manager.saveNow()
        check(manager.controllers.count == 100 && oldest.allSatisfy { !$0.disposed }, "The 100th pin is retained alongside the first 99")
        let oldIDs = manager.controllers.map(\.record.id)
        let oldWindows = manager.controllers
        let previouslyVisible = oldWindows.filter(\.presented)
        check(previouslyVisible.count == 1, "The full collection contains a visible pin as well as hidden pins")
        rejects({ try manager.addImage(incoming, frame: frame, originalData: Data([0])) }, "An invalid 101st image is rejected")
        try manager.addFiles([])
        try check(manager.controllers.map(\.record.id) == oldIDs && (try store.read().map(\.id)) == oldIDs,
                  "Invalid and empty input leave the old generation intact")
        check(manager.add(incoming, frame: frame, originalData: png, sourceText: "new"), "Screenshot add succeeds without the capacity alert")
        let newIDs = manager.controllers.map(\.record.id)
        check(newIDs.count == 1 && !oldIDs.contains(newIDs[0]) && manager.controllers[0].record.sourceText == "new",
              "The 101st pin starts the next generation")
        check(oldWindows.allSatisfy(\.disposed), "Every old window including hidden windows was disposed")
        check(previouslyVisible.allSatisfy { $0.disposed && !$0.presented }, "The visibly presented old pin is dismissed")
        try check(store.read().map(\.id) == newIDs, "Current archive contains only the new pin")
        let backup = try PinStore.decode(Data(contentsOf: store.backupURL))
        check(backup.map(\.id) == newIDs, "Fallback archive contains only the new pin")
        try Data("invalid primary".utf8).write(to: store.url)
        let restored = PinManager(store: store)
        restored.restore()
        check(restored.controllers.map(\.record.id) == newIDs, "A fresh manager restores only the new generation after primary corruption")

        let (_, batch) = try fixture("batch", 99)
        let file1 = root.appendingPathComponent("first.png")
        let file2 = root.appendingPathComponent("second.png")
        try png.write(to: file1); try Data([0]).write(to: file2)
        rejects({ try batch.addFiles([file1, file2]) }, "An invalid second item rejects the whole batch")
        check(batch.controllers.count == 99, "A partially valid batch preserves all old pins")
        rejects({ try batch.addFiles(Array(repeating: file1, count: 101)) }, "An oversized batch is rejected")
        try png.write(to: file2)
        try batch.addFiles([file1, file2])
        check(batch.controllers.count == 2 && batch.controllers.allSatisfy { $0.record.imageData == png }, "A crossing batch is accepted in full")

        let (blocked, failingManager) = try fixture("failure", 100)
        let original = try Data(contentsOf: blocked.url)
        let oldControllers = failingManager.controllers
        try FileManager.default.createDirectory(at: blocked.backupURL, withIntermediateDirectories: false)
        try Data([0]).write(to: blocked.backupURL.appendingPathComponent("keep"))
        rejects({ try failingManager.importData(JSONEncoder().encode(PinArchive(pins: [record("new")]))) }, "An unwritable fallback aborts the rollover")
        try check(Data(contentsOf: blocked.url) == original && failingManager.controllers.map(\.record.id) == oldControllers.map(\.record.id)
                  && oldControllers.allSatisfy { !$0.disposed }, "Disk failure preserves both the old primary and old windows")

        let (damaged, afterDamage) = try fixture("primary-write-failure", 100)
        let originalFallback = try Data(contentsOf: damaged.url)
        try FileManager.default.moveItem(at: damaged.url, to: damaged.backupURL)
        try FileManager.default.createDirectory(at: damaged.url, withIntermediateDirectories: false)
        try Data([0]).write(to: damaged.url.appendingPathComponent("keep"))
        let previouslyRestored = afterDamage.controllers
        rejects({ try afterDamage.addImage(incoming, frame: frame, originalData: png) }, "A failed primary write aborts the rollover")
        try check(Data(contentsOf: damaged.backupURL) == originalFallback && previouslyRestored.allSatisfy { !$0.disposed }
                  && afterDamage.controllers.map(\.record.id) == previouslyRestored.map(\.record.id),
                  "A failed primary write rolls back the fallback and preserves all loaded records")

        let (disabled, transient) = try fixture("no-persistence", 100)
        SettingsManager.restorePins = false
        try transient.importData(JSONEncoder().encode(PinArchive(pins: [record("session only")])))
        let fallback = try PinStore.decode(Data(contentsOf: disabled.backupURL))
        try check(transient.controllers.count == 1 && (try disabled.read().isEmpty) && fallback.isEmpty,
                  "With persistence off, rollover clears old backups and keeps the new pin only in memory")
        // A separate old backup can exist while persistence is disabled at cold start.
        let coldStore = PinStore(url: root.appendingPathComponent("cold").appendingPathComponent("Pins.json"))
        let independentPin = record("saved in a previous session")
        try coldStore.write([independentPin])
        try FileManager.default.moveItem(at: coldStore.url, to: coldStore.backupURL)
        let coldBackup = try Data(contentsOf: coldStore.backupURL)
        let cold = PinManager(store: coldStore)
        cold.restore()
        let fullSet = try JSONEncoder().encode(PinArchive(pins: (0..<100).map { record("session \($0)") }))
        try cold.importData(fullSet)
        try cold.addImage(incoming, frame: frame, originalData: png)
        cold.saveNow()
        try check(cold.controllers.count == 1 && !FileManager.default.fileExists(atPath: coldStore.url.path)
                  && (try Data(contentsOf: coldStore.backupURL)) == coldBackup,
                  "An unpersisted cold session rolls over only its own pins and preserves an independent fallback")
        SettingsManager.restorePins = true
        let fallbackOnly = PinManager(store: coldStore)
        fallbackOnly.restore()
        check(fallbackOnly.controllers.map(\.record.id) == [independentPin.id], "A fallback-only library restores when the primary is missing")

        let corrupt = PinStore(url: root.appendingPathComponent("corrupt").appendingPathComponent("Pins.json"))
        try FileManager.default.createDirectory(at: corrupt.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let badPrimary = Data("damaged primary".utf8), badBackup = Data("damaged backup".utf8)
        try badPrimary.write(to: corrupt.url)
        try badBackup.write(to: corrupt.backupURL)
        let protected = PinManager(store: corrupt)
        protected.restore()
        let originalError = protected.lastSaveError
        check(originalError != nil && protected.controllers.isEmpty, "Both damaged archives are recognized before adding any session pins")
        try protected.importData(fullSet)
        try protected.addImage(incoming, frame: frame, originalData: png)
        protected.saveNow()
        try check(protected.controllers.count == 1 && protected.lastSaveError == originalError
                  && (try Data(contentsOf: corrupt.url)) == badPrimary && (try Data(contentsOf: corrupt.backupURL)) == badBackup,
                  "Rollover and later save preserve both original corrupt files and the recovery warning")
        print("Pin rollover checks passed")
    }
}
