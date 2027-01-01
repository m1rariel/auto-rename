import AppKit

let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: folder) }
for title in ["Project Notes", "План работы"] {
    let image = NSImage(size: NSSize(width: 900, height: 200))
    image.lockFocus()
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: 900, height: 200).fill()
    (title as NSString).draw(at: NSPoint(x: 50, y: 65), withAttributes: [
        .font: NSFont.systemFont(ofSize: 68, weight: .bold), .foregroundColor: NSColor.black
    ])
    image.unlockFocus()
    let bytes = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
    let source = folder.appendingPathComponent("Screenshot 1.png")
    let existing = folder.appendingPathComponent(title + ".png")
    try bytes.write(to: source)
    try Data("keep".utf8).write(to: existing)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "build/AutoRename.app/Contents/MacOS/AutoRename")
    process.arguments = ["--test", source.path]
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    process.waitUntilExit()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    print(output)
    let restored = try Data(contentsOf: source)
    let untouched = try Data(contentsOf: existing)
    guard output.contains(title + " 2.png"), process.terminationStatus == 0,
          restored == bytes, untouched == Data("keep".utf8) else { exit(1) }
    let watcher = Process()
    watcher.executableURL = process.executableURL
    watcher.arguments = ["--watch-test", source.path]
    try watcher.run()
    watcher.waitUntilExit()
    guard watcher.terminationStatus == 0 else { exit(1) }
}
print("OCR, collision, folder monitoring and undo checks passed")
