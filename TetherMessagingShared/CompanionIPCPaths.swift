//
//  CompanionIPCPaths.swift
//  TetherMessagingShared
//
//  Secure user-only path resolution for the Tether companion IPC Unix socket
//  and embedded companion / enclosing backend bundle discovery.
//

import Darwin
import Foundation

nonisolated public enum CompanionIPCPathError: Error, Equatable, Sendable {
    case symlinkDetected(String)
    case wrongOwnership(String)
    case directoryCreationFailed(String)
    case permissionFailed(String)
    case socketPathTooLong(Int)
}

nonisolated public enum CompanionIPCPaths {
    public static let socketFileName = "m.sock"
    public static let maxSunPathBytes = 100

    public static func defaultSocketURL(
        fileManager: FileManager = .default,
        uid: uid_t = geteuid()
    ) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let preferred = appSupport
            .appendingPathComponent("Tether", isDirectory: true)
            .appendingPathComponent("ipc", isDirectory: true)
            .appendingPathComponent(socketFileName, isDirectory: false)
        if preferred.path.utf8.count < maxSunPathBytes {
            return preferred
        }
        return URL(fileURLWithPath: "/private/tmp/tether-ipc-\(uid)", isDirectory: true)
            .appendingPathComponent(socketFileName, isDirectory: false)
    }

    public static func prepareSecureSocketDirectory(
        for socketURL: URL,
        fileManager: FileManager = .default,
        expectedUID: uid_t = geteuid()
    ) throws {
        let pathBytes = socketURL.path.utf8.count
        guard pathBytes < 103 else {
            throw CompanionIPCPathError.socketPathTooLong(pathBytes)
        }

        let directoryURL = socketURL.deletingLastPathComponent()
        let parentURL = directoryURL.deletingLastPathComponent()

        if !fileManager.fileExists(atPath: parentURL.path) {
            do {
                try fileManager.createDirectory(
                    at: parentURL,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: NSNumber(value: Int16(0o700))]
                )
            } catch {
                throw CompanionIPCPathError.directoryCreationFailed(parentURL.path)
            }
        }

        // Verify the socket directory itself via lstat so attacker symlinks at directoryURL
        // are rejected without failing on system parent symlinks like macOS /tmp -> private/tmp.
        try verifyNotSymlinkAndOwned(directoryURL: directoryURL, expectedUID: expectedUID, mustExist: false)

        if !fileManager.fileExists(atPath: directoryURL.path) {
            do {
                try fileManager.createDirectory(
                    at: directoryURL,
                    withIntermediateDirectories: false,
                    attributes: [.posixPermissions: NSNumber(value: Int16(0o700))]
                )
            } catch {
                throw CompanionIPCPathError.directoryCreationFailed(directoryURL.path)
            }
        }

        try verifyNotSymlinkAndOwned(directoryURL: directoryURL, expectedUID: expectedUID, mustExist: true)

        if chmod(directoryURL.path, 0o700) != 0 {
            throw CompanionIPCPathError.permissionFailed(directoryURL.path)
        }
    }

    private static func verifyNotSymlinkAndOwned(
        directoryURL: URL,
        expectedUID: uid_t,
        mustExist: Bool
    ) throws {
        var st = stat()
        if lstat(directoryURL.path, &st) != 0 {
            if errno == ENOENT && !mustExist {
                return
            }
            throw CompanionIPCPathError.directoryCreationFailed(directoryURL.path)
        }
        let isSymlink = (st.st_mode & S_IFMT) == S_IFLNK
        let isDir = (st.st_mode & S_IFMT) == S_IFDIR
        if isSymlink || !isDir {
            throw CompanionIPCPathError.symlinkDetected(directoryURL.path)
        }
        if st.st_uid != expectedUID {
            throw CompanionIPCPathError.wrongOwnership(directoryURL.path)
        }
    }

    public static func embeddedCompanionAppURL(in backendBundleURL: URL) -> URL {
        backendBundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent("Tether Messages.app", isDirectory: true)
    }

    /// Resolves `Tether.app` when running from `Tether.app/Contents/Applications/Tether Messages.app`.
    public static func enclosingBackendAppURL(from companionBundleURL: URL) -> URL? {
        let parent = companionBundleURL.deletingLastPathComponent() // Applications
        let contents = parent.deletingLastPathComponent() // Contents
        let backend = contents.deletingLastPathComponent() // Tether.app
        guard parent.lastPathComponent == "Applications",
              contents.lastPathComponent == "Contents",
              backend.pathExtension == "app" else {
            return nil
        }
        return backend
    }

    public static func userApplicationsAliasURL(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent("Tether Messages.app", isDirectory: false)
    }
}
