//
//  TetherLog.swift
//  Tether
//
//  Tether's log, in ~/Library/Logs/Tether/Tether.log (Console shows it under
//  Log Reports). Only this user can read it, and it's capped in size. Log
//  lines say what happened, never what was in a text, clipboard or link.
//

import Foundation
import os.log

private let logQueue = DispatchQueue(label: "com.subhashh.tether.log", qos: .utility)
private let dateFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
}()
private let logFile = LogFile(
    url: FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Logs/Tether/Tether.log"),
    // Where Tether 1.9.1 and earlier logged. /tmp can be read by every
    // account on the Mac, so the old log is deleted.
    legacyURL: URL(fileURLWithPath: "/tmp/tether.log")
)

nonisolated public func TetherLog(_ message: String) {
    let timestamp = dateFormatter.string(from: Date())
    let formatted = "[\(timestamp)] \(message)\n"
    print(formatted, terminator: "")

    logQueue.async {
        logFile.append(formatted)
    }
}

/// An append-only log file that only its owner can read. When it grows past
/// `maximumSize`, it's renamed with `.old` before the name (Tether.old.log),
/// replacing the previous one, and a new file is started.
nonisolated final class LogFile: @unchecked Sendable {
    let url: URL
    let maximumSize: Int
    /// An old log elsewhere, deleted before the first write.
    let legacyURL: URL?
    private var isPrepared = false

    init(url: URL, maximumSize: Int = 5 * 1024 * 1024, legacyURL: URL? = nil) {
        self.url = url
        self.maximumSize = maximumSize
        self.legacyURL = legacyURL
    }

    var rotatedURL: URL {
        url.deletingPathExtension().appendingPathExtension("old").appendingPathExtension(url.pathExtension)
    }

    /// Not thread-safe: call from one queue.
    func append(_ line: String) {
        let fileManager = FileManager.default
        if !isPrepared {
            isPrepared = true
            try? fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                             attributes: [.posixPermissions: 0o700])
            if let legacyURL, legacyURL != url { try? fileManager.removeItem(at: legacyURL) }
            // A log left by an older build may have been readable by others.
            if fileManager.fileExists(atPath: url.path) {
                try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }

        if let size = (try? fileManager.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue, size >= maximumSize {
            try? fileManager.removeItem(at: rotatedURL)
            try? fileManager.moveItem(at: url, to: rotatedURL)
        }

        let data = Data(line.utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            fileManager.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
        }
    }
}
