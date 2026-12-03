//
//  TetherLog.swift
//  Tether
//

import os

nonisolated private let logger = Logger(subsystem: "com.subhashh.Tether", category: "app")

/// Read with: log stream --predicate 'subsystem == "com.subhashh.Tether"'
/// Messages are private: macOS redacts them unless private data logging is turned on.
nonisolated public func TetherLog(_ message: String) {
    logger.notice("\(message, privacy: .private)")
}
