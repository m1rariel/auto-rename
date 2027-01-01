import AppKit
import Vision
import UniformTypeIdentifiers

enum RenameError: String, LocalizedError {
    case empty = "Подходящий текст не найден."
    case changed = "Файл был заменён или изменён."
    case taken = "Имя уже занято."
    var errorDescription: String? { rawValue }
}

struct Stamp: Equatable, Sendable {
    let inode: UInt64
    let modified: Date
    let size: UInt64
    init(_ url: URL) throws {
        let a = try FileManager.default.attributesOfItem(atPath: url.path)
        guard a[.type] as? FileAttributeType == .typeRegular,
              let number = a[.systemFileNumber] as? NSNumber,
              let date = a[.modificationDate] as? Date,
              let bytes = a[.size] as? NSNumber else { throw RenameError.changed }
        inode = number.uint64Value
        modified = date
        size = bytes.uint64Value
    }
}

func clean(_ value: String) -> String {
    let words = value.split { !$0.isLetter && !$0.isNumber }.prefix(8)
    var result = ""
    for c in words.joined(separator: " ").prefix(64) {
        if result.utf8.count + c.utf8.count > 160 { break }
        result.append(c)
    }
    return result.trimmingCharacters(in: .whitespaces)
}

func suggest(_ url: URL) throws -> String {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["ru-RU", "en-US"]
    request.usesLanguageCorrection = true
    try VNImageRequestHandler(url: url).perform([request])
    let candidates = (request.results ?? []).compactMap { observation -> (String, CGFloat)? in
        guard let text = observation.topCandidates(1).first, text.confidence > 0.45 else { return nil }
        let title = clean(text.string)
        guard title.count >= 3, title.contains(where: \.isLetter) else { return nil }
        return (title, observation.boundingBox.height * (1 + 0.3 * observation.boundingBox.midY))
    }
    guard let title = candidates.max(by: { $0.1 < $1.1 })?.0 else { throw RenameError.empty }
    return title
}

struct Change {
    let source: URL
    let target: URL
    let stamp: Stamp
    func undo() throws {
        guard try Stamp(target) == stamp else { throw RenameError.changed }
        guard renamex_np(target.path, source.path, UInt32(RENAME_EXCL)) == 0 else { throw RenameError.taken }
    }
}

func renameImage(_ source: URL, _ title: String, _ stamp: Stamp) throws -> Change? {
    let base = clean(title)
    guard !base.isEmpty else { throw RenameError.empty }
    guard try Stamp(source) == stamp else { throw RenameError.changed }
    for i in 1...999 {
        let name = i == 1 ? base : "\(base) \(i)"
        let target = source.deletingLastPathComponent().appendingPathComponent(name).appendingPathExtension(source.pathExtension)
        if target.path == source.path { return nil }
        if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 {
            return Change(source: source, target: target, stamp: stamp)
        }
        if errno != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    throw RenameError.taken
}

@MainActor
final class App: NSObject, NSApplicationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let watch = NSMenuItem()
    let undo = NSMenuItem()
    var changes = [Change]()
    var directory: URL?
    private var watchSession = UUID()
    var seen = Set<String>()
    var pending = [String: Stamp]()
    var timer: Timer?
    var busy = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        item.button?.image = NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: "AutoRename")
        let menu = NSMenu()
        menu.addItem(withTitle: "Выбрать снимки…", action: #selector(choose), keyEquivalent: "o").target = self
        watch.title = "Автоматически переименовывать в папке…"
        watch.target = self
        watch.action = #selector(toggleWatch)
        menu.addItem(watch)
        undo.title = "Отменить переименование"
        undo.target = self
        undo.action = #selector(revert)
        undo.isHidden = true
        menu.addItem(undo)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Завершить AutoRename", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        choose()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        choose()
        return false
    }

    @objc func choose() {
        guard !busy else { return }
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff]
        panel.allowsMultipleSelection = true
        panel.message = "Распознавание на Mac. Перед переименованием можно изменить имя."
        panel.prompt = "Распознать"
        if panel.runModal() == .OK { process(panel.urls, automatic: false) }
    }

    func files(in folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]).filter { file in
                ["png", "jpg", "jpeg", "heic", "tiff"].contains(file.pathExtension.lowercased()) &&
                ["Screenshot ", "Screen Shot ", "Снимок экрана "].contains { file.lastPathComponent.hasPrefix($0) }
            }
    }

    @objc func toggleWatch() {
        watchSession = UUID()
        if directory != nil {
            timer?.invalidate()
            directory = nil
            pending.removeAll()
            watch.title = "Автоматически переименовывать в папке…"
            return
        }
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Начать"
        panel.message = "Только новые снимки с именем Screenshot, Screen Shot или Снимок экрана. Текст с экрана попадёт в имя файла без подтверждения."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do { seen = Set(try files(in: folder).map(\.path)) }
        catch { NSAlert(error: error).runModal(); return }
        directory = folder
        watch.title = "Остановить • " + folder.lastPathComponent
        timer = Timer.scheduledTimer(timeInterval: 3, target: self, selector: #selector(scan), userInfo: nil, repeats: true)
    }

    @objc func scan() {
        guard !busy, let directory else { return }
        do {
            let list = try files(in: directory)
            let names = Set(list.map(\.path))
            seen.formIntersection(names)
            pending = pending.filter { names.contains($0.key) }
            var ready = [URL]()
            for file in list where !seen.contains(file.path) {
                guard let stamp = try? Stamp(file), stamp.size > 0 else { continue }
                if pending[file.path] == stamp {
                    ready.append(file)
                    seen.insert(file.path)
                    pending[file.path] = nil
                } else { pending[file.path] = stamp }
            }
            if !ready.isEmpty { process(ready, automatic: true) }
        } catch {
            toggleWatch()
            NSAlert(error: error).runModal()
        }
    }

    func process(_ files: [URL], automatic: Bool) {
        busy = true
        let session = watchSession
        Task {
            defer { busy = false; item.button?.title = "" }
            for (index, url) in files.enumerated() {
                if automatic && (directory == nil || session != watchSession) { break }
                item.button?.title = " \(index + 1)/\(files.count)"
                do {
                    let stamp = try Stamp(url)
                    var name = try await Task.detached { try suggest(url) }.value
                    if automatic && session != watchSession { break }
                    if !automatic {
                        let alert = NSAlert()
                        alert.messageText = "Новое имя снимка"
                        alert.informativeText = url.lastPathComponent + "\nРасширение сохранится. В имени останутся буквы, цифры и пробелы."
                        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 26))
                        field.stringValue = name
                        alert.accessoryView = field
                        alert.window.initialFirstResponder = field
                        alert.addButton(withTitle: "Переименовать")
                        alert.addButton(withTitle: "Пропустить")
                        alert.addButton(withTitle: "Остановить")
                        let response = alert.runModal()
                        if response == .alertThirdButtonReturn { break }
                        if response != .alertFirstButtonReturn { continue }
                        name = field.stringValue
                    }
                    if let change = try renameImage(url, name, stamp) {
                        changes.append(change)
                        seen.insert(change.target.path)
                        updateUndo()
                    }
                } catch {
                    if automatic { item.button?.toolTip = error.localizedDescription }
                    else { NSAlert(error: error).runModal() }
                }
            }
        }
    }

    func updateUndo() {
        undo.isHidden = changes.isEmpty
        if let change = changes.last { undo.title = "Отменить • " + change.target.lastPathComponent }
    }

    @objc func revert() {
        guard !busy, let change = changes.last else { return }
        do {
            try change.undo()
            seen.insert(change.source.path)
            changes.removeLast()
            updateUndo()
        } catch { NSAlert(error: error).runModal() }
    }
}

if CommandLine.arguments.dropFirst().first == "--test" {
    do {
        let url = URL(fileURLWithPath: CommandLine.arguments[2])
        let name = try suggest(url)
        print(name)
        guard let change = try renameImage(url, name, Stamp(url)) else { exit(1) }
        print(change.target.lastPathComponent)
        try change.undo()
    } catch { print(error.localizedDescription); exit(1) }
    exit(0)
}
let app = NSApplication.shared
let delegate = App()
if CommandLine.arguments.dropFirst().first == "--watch-test", CommandLine.arguments.count == 3 {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let existing = folder.appendingPathComponent("Screenshot Existing.png")
    let incoming = folder.appendingPathComponent("Screenshot New.png")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[2]), to: existing)
    delegate.directory = folder
    delegate.seen = Set(try delegate.files(in: folder).map(\.path))
    try FileManager.default.copyItem(at: existing, to: incoming)
    delegate.scan()
    precondition(!delegate.busy)
    delegate.scan()
    let deadline = Date(timeIntervalSinceNow: 15)
    while delegate.busy && Date() < deadline {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    let renamed = delegate.changes.count == 1 && FileManager.default.fileExists(atPath: existing.path)
    delegate.revert()
    delegate.scan()
    delegate.scan()
    let restored = !delegate.busy && FileManager.default.fileExists(atPath: incoming.path)
    try FileManager.default.removeItem(at: folder)
    exit(renamed && restored ? 0 : 1)
}
app.delegate = delegate
app.run()
