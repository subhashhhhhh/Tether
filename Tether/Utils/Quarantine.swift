//
//  Quarantine.swift
//  Tether
//
//  Marks files that arrive from a phone the way browsers mark downloads, so
//  Gatekeeper checks an app, script or installer before it first opens.
//

import CoreServices
import Foundation

// Quarantine itself, and its isSet(on:) and clear(from:), are in
// UpdateInstaller.swift, where updates take the attribute off.
nonisolated extension Quarantine {
    /// Adds the com.apple.quarantine attribute to `url`. Failing to add it
    /// is logged, not fatal: the file is still the one the user asked for.
    static func mark(_ url: URL) {
        var values = URLResourceValues()
        var properties: [String: Any] = [
            kLSQuarantineAgentNameKey as String: "Tether",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
        ]
        if let bundleIdentifier = Bundle.main.bundleIdentifier {
            properties[kLSQuarantineAgentBundleIdentifierKey as String] = bundleIdentifier
        }
        values.quarantineProperties = properties
        var url = url
        do {
            try url.setResourceValues(values)
        } catch {
            TetherLog("[Quarantine] Couldn't mark a received file: \(error.localizedDescription)")
        }
    }
}
