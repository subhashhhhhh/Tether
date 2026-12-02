//
//  CompanionPeerAuthenticator.swift
//  TetherMessagingShared
//
//  Cryptographic local IPC peer validation using kernel audit_token_t
//  (LOCAL_PEERTOKEN) + getpeereid + Security.framework code signing identity.
//  Works with both "Tether Self-Signed" certificates and ad-hoc CI builds
//  without requiring an Apple Developer Team ID.
//

import Darwin
import Foundation
import Security

nonisolated public struct CompanionPeerIdentity: Equatable, Sendable {
    public let euid: uid_t
    public let bundleIdentifier: String?
    public let leafCertificate: Data?
    public let cdHash: Data?
    public let isValidCode: Bool

    public init(
        euid: uid_t,
        bundleIdentifier: String?,
        leafCertificate: Data?,
        cdHash: Data?,
        isValidCode: Bool
    ) {
        self.euid = euid
        self.bundleIdentifier = bundleIdentifier
        self.leafCertificate = leafCertificate
        self.cdHash = cdHash
        self.isValidCode = isValidCode
    }
}

nonisolated public struct CompanionCodeInfo: Equatable, Sendable {
    public let bundleIdentifier: String?
    public let leafCertificate: Data?
    public let cdHash: Data?
    public let isValidCode: Bool
}

nonisolated public struct CompanionPeerPolicy: Sendable {
    public typealias SocketValidator = @Sendable (Int32) -> Bool

    public let expectedUID: uid_t
    public let allowedBundleIdentifiers: Set<String>
    public let expectedLeafCertificate: Data?
    public let expectedCDHashes: Set<Data>
    public let customValidator: SocketValidator?

    public init(
        expectedUID: uid_t = geteuid(),
        allowedBundleIdentifiers: Set<String>,
        expectedLeafCertificate: Data?,
        expectedCDHashes: Set<Data>,
        customValidator: SocketValidator? = nil
    ) {
        self.expectedUID = expectedUID
        self.allowedBundleIdentifiers = allowedBundleIdentifiers
        self.expectedLeafCertificate = expectedLeafCertificate
        self.expectedCDHashes = expectedCDHashes
        self.customValidator = customValidator
    }

    public func isAuthorized(fileDescriptor fd: Int32) -> Bool {
        if let customValidator {
            return customValidator(fd)
        }
        guard let identity = CompanionPeerAuthenticator.inspectPeer(fileDescriptor: fd) else {
            return false
        }
        return matches(identity: identity)
    }

    public func matches(identity: CompanionPeerIdentity) -> Bool {
        guard identity.euid == expectedUID else { return false }
        guard identity.isValidCode else { return false }
        guard let bundleId = identity.bundleIdentifier,
              allowedBundleIdentifiers.contains(bundleId) else {
            return false
        }

        if let expectedLeafCertificate {
            return identity.leafCertificate == expectedLeafCertificate
        }

        if !expectedCDHashes.isEmpty, let cdHash = identity.cdHash {
            return expectedCDHashes.contains(cdHash)
        }

        return false
    }

    public static func backendAcceptingCompanion(
        bundleURL: URL = Bundle.main.bundleURL,
        customValidator: SocketValidator? = nil
    ) -> CompanionPeerPolicy {
        let selfInfo = CompanionPeerAuthenticator.inspectSelf()
        var expectedCDHashes = Set<Data>()
        let companionURL = CompanionIPCPaths.embeddedCompanionAppURL(in: bundleURL)
        if let companionInfo = CompanionPeerAuthenticator.inspectBundle(at: companionURL),
           companionInfo.isValidCode,
           let cdHash = companionInfo.cdHash {
            expectedCDHashes.insert(cdHash)
        }

        return CompanionPeerPolicy(
            allowedBundleIdentifiers: [CompanionIPCProtocol.companionBundleIdentifier],
            expectedLeafCertificate: selfInfo?.leafCertificate,
            expectedCDHashes: expectedCDHashes,
            customValidator: customValidator
        )
    }

    public static func companionConnectingToBackend(
        bundleURL: URL = Bundle.main.bundleURL,
        explicitBackendURL: URL? = nil,
        customValidator: SocketValidator? = nil
    ) -> CompanionPeerPolicy {
        let selfInfo = CompanionPeerAuthenticator.inspectSelf()
        var expectedCDHashes = Set<Data>()
        if let backendURL = explicitBackendURL ?? CompanionIPCPaths.enclosingBackendAppURL(from: bundleURL),
           let backendInfo = CompanionPeerAuthenticator.inspectBundle(at: backendURL),
           backendInfo.isValidCode,
           let cdHash = backendInfo.cdHash {
            expectedCDHashes.insert(cdHash)
        }

        return CompanionPeerPolicy(
            allowedBundleIdentifiers: [CompanionIPCProtocol.backendBundleIdentifier],
            expectedLeafCertificate: selfInfo?.leafCertificate,
            expectedCDHashes: expectedCDHashes,
            customValidator: customValidator
        )
    }
}

nonisolated public enum CompanionPeerAuthenticator {
    public static func inspectSelf() -> CompanionCodeInfo? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        return inspect(secCode: code)
    }

    public static func inspectBundle(at url: URL) -> CompanionCodeInfo? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else {
            return nil
        }
        return inspect(staticCode: staticCode)
    }

    public static func inspectPeer(fileDescriptor fd: Int32) -> CompanionPeerIdentity? {
        var euid: uid_t = 0
        var egid: gid_t = 0
        guard getpeereid(fd, &euid, &egid) == 0 else {
            return nil
        }

        var token = audit_token_t()
        var tokenLen = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &tokenLen) == 0,
              Int(tokenLen) == MemoryLayout<audit_token_t>.size else {
            return nil
        }

        let tokenData = withUnsafeBytes(of: &token) { Data($0) }
        let attributes = [kSecGuestAttributeAudit as String: tokenData] as CFDictionary
        var guestCode: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guestCode) == errSecSuccess,
              let guestCode else {
            return nil
        }

        guard let info = inspect(secCode: guestCode) else {
            return nil
        }

        return CompanionPeerIdentity(
            euid: euid,
            bundleIdentifier: info.bundleIdentifier,
            leafCertificate: info.leafCertificate,
            cdHash: info.cdHash,
            isValidCode: info.isValidCode
        )
    }

    private static func inspect(secCode: SecCode) -> CompanionCodeInfo? {
        let validity = SecCodeCheckValidity(secCode, [], nil)
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(secCode, [], &staticCode) == errSecSuccess,
              let staticCode else {
            return nil
        }
        return extractSigningInfo(from: staticCode, runtimeValid: validity == errSecSuccess)
    }

    private static func inspect(staticCode: SecStaticCode) -> CompanionCodeInfo? {
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures)
        let validity = SecStaticCodeCheckValidity(staticCode, flags, nil)
        return extractSigningInfo(from: staticCode, runtimeValid: validity == errSecSuccess)
    }

    private static func extractSigningInfo(
        from staticCode: SecStaticCode,
        runtimeValid: Bool
    ) -> CompanionCodeInfo? {
        var rawInfo: CFDictionary?
        let infoFlags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, infoFlags, &rawInfo) == errSecSuccess,
              let dict = rawInfo as? [String: Any] else {
            return nil
        }

        let bundleId = dict[kSecCodeInfoIdentifier as String] as? String
        let certificates = dict[kSecCodeInfoCertificates as String] as? [SecCertificate]
        let leafCert = certificates?.first.map { SecCertificateCopyData($0) as Data }
        let cdHash = dict[kSecCodeInfoUnique as String] as? Data

        return CompanionCodeInfo(
            bundleIdentifier: bundleId,
            leafCertificate: leafCert,
            cdHash: cdHash,
            isValidCode: runtimeValid
        )
    }
}
