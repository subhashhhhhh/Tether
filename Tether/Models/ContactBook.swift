//
//  ContactBook.swift
//  Tether
//
//  The phone's contacts, as vCards from KDE Connect's contacts plugin, for
//  showing names and photos instead of bare numbers.
//

import Foundation

nonisolated struct Contact: Sendable, Equatable {
    let name: String
    let numbers: [String]
    /// JPEG or PNG, when the contact has a photo.
    let photo: Data?
}

nonisolated struct ContactBook: Sendable, Equatable {
    private(set) var contacts: [String: Contact] = [:]
    /// Each number's last digits (see `indexKey(for:)`) to the contacts
    /// with a number ending that way.
    private var byNumber: [String: [Entry]] = [:]

    private struct Entry: Sendable, Equatable {
        let id: String
        let number: String
    }

    init(_ contacts: [String: Contact] = [:]) {
        for (id, contact) in contacts { set(contact, for: id) }
    }

    var isEmpty: Bool { contacts.isEmpty }

    mutating func set(_ contact: Contact?, for id: String) {
        if let old = contacts[id] {
            for number in old.numbers {
                guard let key = Self.indexKey(for: number) else { continue }
                byNumber[key]?.removeAll { $0.id == id }
                if byNumber[key]?.isEmpty == true { byNumber[key] = nil }
            }
        }
        contacts[id] = contact
        for number in contact?.numbers ?? [] {
            guard let key = Self.indexKey(for: number) else { continue }
            byNumber[key, default: []].append(Entry(id: id, number: number))
        }
    }

    /// People and numbers matching `query` by name or number, for picking a
    /// recipient. One entry per number.
    func search(_ query: String, limit: Int = 8) -> [(name: String, number: String)] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        let digits = query.filter(\.isWholeNumber)
        var results: [(name: String, number: String)] = []
        for contact in contacts.values.sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) {
            let nameMatches = contact.name.localizedCaseInsensitiveContains(query)
            for number in contact.numbers
            where nameMatches || (digits.count >= 3 && number.filter(\.isWholeNumber).contains(digits)) {
                results.append((contact.name, number))
                if results.count == limit { return results }
            }
        }
        return results
    }

    /// The contact with this phone number, however it's written.
    func contact(for number: String) -> Contact? {
        guard let key = Self.indexKey(for: number), let entries = byNumber[key] else { return nil }
        // Where several contacts could match ("612 345 678" is the end of a
        // French and a Spanish number), the one sharing the most digits wins.
        let best = entries
            .filter { Self.isSameNumber($0.number, number) }
            .map { (entry: $0, shared: Self.sharedDigits($0.number, number)) }
            .sorted { $0.shared != $1.shared ? $0.shared > $1.shared : $0.entry.id < $1.entry.id }
            .first
        return best.flatMap { contacts[$0.entry.id] }
    }

    /// Fewer digits than this is a short code (banks, carriers), which only
    /// matches exactly. Android compares caller IDs the same way.
    static let minimumMatchingDigits = 7

    /// Whether `number` is a phone number or short code, rather than a sender
    /// name such as "AX-HDFCBK".
    static func isPhoneNumber(_ number: String) -> Bool {
        digits(of: number) != nil
    }

    /// Whether two numbers reach the same phone, however each is written.
    ///
    /// The phone's messages and its contacts often write a number
    /// differently: "+33 6 12 34 56 78" in a text, "06 12 34 56 78" in the
    /// contact. Leading zeros (a trunk prefix such as 0, or 00 before a
    /// country code) are dropped, and then one number has to end with the
    /// other, so a country code on only one side still matches. Comparing the
    /// last ten digits, as before, only worked where national numbers have
    /// ten digits (North America, India); in France, Australia, Brazil and
    /// most other countries no name was ever found.
    static func isSameNumber(_ a: String, _ b: String) -> Bool {
        guard let digitsA = digits(of: a), let digitsB = digits(of: b) else { return false }
        if digitsA.count < minimumMatchingDigits || digitsB.count < minimumMatchingDigits {
            return digitsA == digitsB
        }
        let significantA = withoutLeadingZeros(digitsA)
        let significantB = withoutLeadingZeros(digitsB)
        let (shorter, longer) = significantA.count <= significantB.count ? (significantA, significantB) : (significantB, significantA)
        return shorter.count >= minimumMatchingDigits && longer.hasSuffix(shorter)
    }

    /// How many trailing digits two numbers have in common.
    private static func sharedDigits(_ a: String, _ b: String) -> Int {
        let digitsA = Array(a.filter(\.isWholeNumber).reversed())
        let digitsB = Array(b.filter(\.isWholeNumber).reversed())
        return zip(digitsA, digitsB).prefix { $0 == $1 }.count
    }

    /// The number's digits, or nil when it's a name rather than a number.
    private static func digits(of number: String) -> String? {
        let digits = number.filter(\.isWholeNumber)
        guard !digits.isEmpty, digits.count * 2 >= number.filter({ !$0.isWhitespace }).count else { return nil }
        return digits
    }

    private static func withoutLeadingZeros(_ digits: String) -> String {
        String(digits.drop { $0 == "0" })
    }

    /// Numbers that can match share this key: a short code's digits, or the
    /// last seven digits of a longer number.
    private static func indexKey(for number: String) -> String? {
        guard let digits = digits(of: number) else { return nil }
        if digits.count < minimumMatchingDigits { return "short:" + digits }
        return String(withoutLeadingZeros(digits).suffix(minimumMatchingDigits))
    }
}

// MARK: - vCard

nonisolated enum VCard {
    /// Reads the parts Tether shows. Android writes vCard 2.1 or 3.0, folding
    /// long lines (a photo is thousands of characters) onto lines that start
    /// with a space.
    static func parse(_ text: String) -> Contact? {
        var lines: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            if let first = raw.first, first == " " || first == "\t", !lines.isEmpty {
                lines[lines.count - 1] += raw.dropFirst()
            } else if !raw.isEmpty {
                lines.append(raw)
            }
        }

        var formattedName: String?
        var structuredName: String?
        var numbers: [String] = []
        var photo: Data?

        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let head = line[..<colon]
            let value = String(line[line.index(after: colon)...])
            let parts = head.split(separator: ";")
            guard let property = parts.first?.uppercased() else { continue }
            let parameters = parts.dropFirst().map { $0.uppercased() }
            let decoded = parameters.contains("ENCODING=QUOTED-PRINTABLE") ? quotedPrintable(value) : unescape(value)

            switch property {
            case "FN":
                formattedName = decoded
            case "N":
                // Family;Given;Middle;Prefix;Suffix
                let fields = decoded.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
                let given = fields.count > 1 ? fields[1] : ""
                let family = fields.first ?? ""
                structuredName = [given, family].filter { !$0.isEmpty }.joined(separator: " ")
            case "TEL":
                let number = decoded.hasPrefix("tel:") ? String(decoded.dropFirst(4)) : decoded
                if !number.isEmpty { numbers.append(number) }
            case "PHOTO":
                photo = photoData(value)
            default:
                continue
            }
        }

        guard let name = [formattedName, structuredName].compactMap({ $0?.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty }) else {
            return nil
        }
        return Contact(name: name, numbers: numbers, photo: photo)
    }

    /// Base64 (vCard 2.1 and 3.0) or a data: URI (4.0).
    private static func photoData(_ value: String) -> Data? {
        var base64 = value
        if value.hasPrefix("data:"), let comma = value.firstIndex(of: ",") {
            base64 = String(value[value.index(after: comma)...])
        }
        base64.removeAll { $0.isWhitespace }
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters), !data.isEmpty else { return nil }
        return data
    }

    private static func unescape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\,", with: ",")
            .replacingOccurrences(of: "\\;", with: ";")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    /// vCard 2.1 writes non-ASCII names as quoted-printable UTF-8.
    private static func quotedPrintable(_ value: String) -> String {
        var bytes: [UInt8] = []
        var index = value.startIndex
        while index < value.endIndex {
            let character = value[index]
            if character == "=", let end = value.index(index, offsetBy: 3, limitedBy: value.endIndex),
               let byte = UInt8(value[value.index(after: index)..<end], radix: 16) {
                bytes.append(byte)
                index = end
            } else {
                bytes.append(contentsOf: Array(String(character).utf8))
                index = value.index(after: index)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
