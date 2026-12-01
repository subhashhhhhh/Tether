//
//  ContactBookTests.swift
//  TetherTests
//

import Foundation
import Testing
@testable import Tether

struct ContactBookTests {
    @Test func parsesAndroidVCard21() throws {
        let card = """
            BEGIN:VCARD
            VERSION:2.1
            N:Rivera;Alex;;;
            FN:Alex Rivera
            TEL;CELL:+91 98765 43210
            TEL;HOME:080-2345-6789
            PHOTO;ENCODING=BASE64;JPEG:/9j/4AAQSkZJRgABAQ
             AAAQABAAD/2wBDAA==
            X-KDECONNECT-TIMESTAMP:1729000000000
            END:VCARD
            """
        let contact = try #require(VCard.parse(card))
        #expect(contact.name == "Alex Rivera")
        #expect(contact.numbers == ["+91 98765 43210", "080-2345-6789"])
        #expect(contact.photo?.prefix(2) == Data([0xFF, 0xD8]))
    }

    @Test func decodesQuotedPrintableNames() throws {
        let card = """
            BEGIN:VCARD
            VERSION:2.1
            FN;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:=E0=A4=85=E0=A4=AE=E0=A4=BF=E0=A4=A4
            TEL;CELL:9876543210
            END:VCARD
            """
        #expect(try #require(VCard.parse(card)).name == "अमित")
    }

    @Test func fallsBackToStructuredName() throws {
        let card = "BEGIN:VCARD\nVERSION:3.0\nN:Kumar;Priya;;;\nTEL:+1 555 0100\nEND:VCARD"
        #expect(try #require(VCard.parse(card)).name == "Priya Kumar")
    }

    @Test func ignoresCardsWithoutAName() {
        #expect(VCard.parse("BEGIN:VCARD\nVERSION:3.0\nTEL:12345\nEND:VCARD") == nil)
    }

    @Test func matchesNumbersHoweverTheyAreWritten() {
        var book = ContactBook()
        book.set(Contact(name: "Alex", numbers: ["+91 98765 43210"], photo: nil), for: "1")
        book.set(Contact(name: "Bank", numbers: ["56767"], photo: nil), for: "2")
        #expect(book.contact(for: "9876543210")?.name == "Alex")
        #expect(book.contact(for: "+919876543210")?.name == "Alex")
        #expect(book.contact(for: "098765-43210")?.name == "Alex")
        #expect(book.contact(for: "56767")?.name == "Bank")
        #expect(book.contact(for: "156767") == nil)
        #expect(book.contact(for: "AX-HDFCBK") == nil)
    }

    /// Texts often carry the international form while the contact was saved
    /// with the national trunk prefix, or the other way round. Matching the
    /// last ten digits only worked for ten-digit national numbers (#11).
    @Test(arguments: [
        ("06 12 34 56 78", "+33612345678"),       // France
        ("0412 345 678", "+61 412 345 678"),      // Australia
        ("912 345 678", "+351912345678"),         // Portugal (no trunk prefix)
        ("(11) 98765-4321", "+55 11 98765-4321"), // Brazil
        ("030 1234567", "+49 30 1234567"),        // Germany
        ("07911 123456", "+44 7911 123456"),      // United Kingdom
        ("+1 (555) 123-4567", "5551234567"),      // North America
        ("0033 6 12 34 56 78", "06 12 34 56 78"), // 00 before the country code
    ])
    func matchesNationalAndInternationalForms(saved: String, inText: String) {
        var book = ContactBook()
        book.set(Contact(name: "Sam", numbers: [saved], photo: nil), for: "1")
        #expect(book.contact(for: inText)?.name == "Sam")
        #expect(ContactBook.isSameNumber(saved, inText))
        #expect(ContactBook.isSameNumber(inText, saved))
    }

    @Test func doesNotMatchDifferentNumbersThatEndAlike() {
        var book = ContactBook()
        book.set(Contact(name: "Sam", numbers: ["+33 6 12 34 56 78"], photo: nil), for: "1")
        // Same last seven digits, different numbers.
        #expect(book.contact(for: "+33 7 99 34 56 78") == nil)
        #expect(book.contact(for: "+44 20 1234 5678") == nil)
        #expect(!ContactBook.isSameNumber("+33 6 12 34 56 78", "+34 6 12 34 56 78"))
    }

    @Test func prefersTheContactSharingMostDigits() {
        var book = ContactBook()
        book.set(Contact(name: "France", numbers: ["+33 612 345 678"], photo: nil), for: "1")
        book.set(Contact(name: "Spain", numbers: ["+34 612 345 678"], photo: nil), for: "2")
        #expect(book.contact(for: "+34612345678")?.name == "Spain")
        #expect(book.contact(for: "+33612345678")?.name == "France")
    }

    @Test func updatesTheIndexWhenAContactChanges() {
        var book = ContactBook()
        book.set(Contact(name: "Sam", numbers: ["06 12 34 56 78"], photo: nil), for: "1")
        book.set(Contact(name: "Sam", numbers: ["06 99 88 77 66"], photo: nil), for: "1")
        #expect(book.contact(for: "+33612345678") == nil)
        #expect(book.contact(for: "+33699887766")?.name == "Sam")
    }

    @Test func tellsNumbersFromSenderNames() {
        #expect(ContactBook.isPhoneNumber("+33 6 12 34 56 78"))
        #expect(ContactBook.isPhoneNumber("56767"))
        #expect(!ContactBook.isPhoneNumber("AX-HDFCBK"))
        #expect(!ContactBook.isSameNumber("AX-HDFCBK", "AX-HDFCBK"))
    }

    @Test func forgetsRemovedContacts() {
        var book = ContactBook()
        book.set(Contact(name: "Alex", numbers: ["9876543210"], photo: nil), for: "1")
        book.set(nil, for: "1")
        #expect(book.contact(for: "9876543210") == nil)
        #expect(book.isEmpty)
    }
}

struct NowPlayingReaderTests {
    @Test func readsTheAdaptersPayload() throws {
        let state = try #require(NowPlayingReader.parse([
            "title": "Midnight City", "artist": "M83", "album": "Hurry Up, We're Dreaming",
            "playing": true, "duration": 241.5, "elapsedTime": 30.0, "timestamp": "2026-10-15T06:21:32Z",
        ]))
        #expect(state.title == "Midnight City")
        #expect(state.isPlaying)
        #expect(state.duration == 241.5)
        #expect(state.timestamp == ISO8601DateFormatter().date(from: "2026-10-15T06:21:32Z"))
    }

    @Test func ignoresNothingPlaying() {
        #expect(NowPlayingReader.parse([:]) == nil)
        #expect(NowPlayingReader.parse(["title": ""]) == nil)
    }
}
