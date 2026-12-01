//
//  PrivacyHardeningTests.swift
//  TetherTests
//
//  The log, clipboard, link and download protections from issue #14.
//

import AppKit
import Foundation
import Testing
@testable import Tether

struct LogFileTests {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("TetherLogTests-\(UUID().uuidString)", isDirectory: true)
    }

    private func permissions(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
    }

    @Test func onlyTheUserCanReadTheLog() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = LogFile(url: directory.appendingPathComponent("Logs/Tether.log"))
        log.append("first\n")
        log.append("second\n")

        #expect(try String(contentsOf: log.url, encoding: .utf8) == "first\nsecond\n")
        #expect(permissions(log.url) == 0o600)
        #expect(permissions(log.url.deletingLastPathComponent()) == 0o700)
    }

    @Test func tightensALogLeftReadableByAnOlderBuild() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("Tether.log")
        FileManager.default.createFile(atPath: url.path, contents: Data("old\n".utf8), attributes: [.posixPermissions: 0o644])

        LogFile(url: url).append("new\n")
        #expect(permissions(url) == 0o600)
    }

    @Test func startsANewFileWhenFull() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = LogFile(url: directory.appendingPathComponent("Tether.log"), maximumSize: 10)
        log.append("0123456789\n")
        log.append("next\n")

        #expect(log.rotatedURL.lastPathComponent == "Tether.old.log")
        #expect(try String(contentsOf: log.rotatedURL, encoding: .utf8) == "0123456789\n")
        #expect(try String(contentsOf: log.url, encoding: .utf8) == "next\n")
    }

    @Test func deletesTheOldWorldReadableLog() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = directory.appendingPathComponent("tether.log")
        FileManager.default.createFile(atPath: legacy.path, contents: Data("secret\n".utf8))

        LogFile(url: directory.appendingPathComponent("Logs/Tether.log"), legacyURL: legacy).append("line\n")
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
    }
}

struct ClipboardPrivacyTests {
    @Test func keepsPasswordManagerCopiesOnTheMac() {
        #expect(ClipboardPlugin.isPrivate([.string, NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")]))
        #expect(ClipboardPlugin.isPrivate([.string, NSPasteboard.PasteboardType("org.nspasteboard.TransientType")]))
        #expect(ClipboardPlugin.isPrivate([.string, NSPasteboard.PasteboardType("com.agilebits.onepassword")]))
    }

    @Test func sharesOrdinaryCopies() {
        #expect(!ClipboardPlugin.isPrivate([.string]))
        #expect(!ClipboardPlugin.isPrivate([.string, .html, NSPasteboard.PasteboardType("org.nspasteboard.source")]))
    }
}

struct SharedLinkTests {
    @Test(arguments: ["https://example.com/page", "http://example.com", "HTTPS://EXAMPLE.COM"])
    func opensWebLinks(_ link: String) throws {
        #expect(SharePlugin.opensAutomatically(try #require(URL(string: link))))
    }

    @Test(arguments: [
        "file:///Applications/Calculator.app",
        "x-apple.systempreferences:com.apple.preference.security",
        "ssh://example.com",
        "tel:+15550100",
        "someapp://do-something?now=1",
        "https:///no-host",
    ])
    func onlyShowsOtherLinks(_ link: String) throws {
        #expect(!SharePlugin.opensAutomatically(try #require(URL(string: link))))
    }
}

struct QuarantineTests {
    @Test func marksReceivedFiles() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("TetherQuarantine-\(UUID().uuidString).sh")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("echo hi\n".utf8).write(to: url)
        #expect(!Quarantine.isSet(on: url))

        Quarantine.mark(url)
        #expect(Quarantine.isSet(on: url))
    }
}
