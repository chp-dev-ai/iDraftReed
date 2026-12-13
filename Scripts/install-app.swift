import Darwin
import Foundation

func install(source: URL, destination: URL) throws {
    let identifier = "local.itypora.editor"
    let manager = FileManager.default
    guard Bundle(url: source)?.bundleIdentifier == identifier else {
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: source.path])
    }

    let stagingDirectory = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                           appropriateFor: destination.deletingLastPathComponent(), create: true)
    defer { try? manager.removeItem(at: stagingDirectory) }
    let stagedApp = stagingDirectory.appendingPathComponent(destination.lastPathComponent, isDirectory: true)
    try manager.copyItem(at: source, to: stagedApp)

    let verify = Process()
    verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    verify.arguments = ["--verify", "--deep", "--strict", stagedApp.path]
    try verify.run()
    verify.waitUntilExit()
    guard verify.terminationReason == .exit, verify.terminationStatus == 0 else {
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: source.path])
    }

    let exists = manager.fileExists(atPath: destination.path)
    if exists, Bundle(url: destination)?.bundleIdentifier != identifier {
        throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: destination.path])
    }
    // Keep the existing bundle in place until its signed replacement is ready on the same volume.
    let flags = UInt32(exists ? RENAME_SWAP : RENAME_EXCL)
    guard renamex_np(stagedApp.path, destination.path, flags) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: destination.path])
    }
}

guard CommandLine.arguments.count == 3 else {
    fputs("Usage: install-app.swift SOURCE_APP DESTINATION_APP\n", stderr)
    exit(EX_USAGE)
}

let source = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let destination = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
do {
    try install(source: source, destination: destination)
    print("Installed \(destination.path)")
} catch {
    fputs("Could not install iDraftReed: \(error.localizedDescription)\n", stderr)
    exit(EXIT_FAILURE)
}
