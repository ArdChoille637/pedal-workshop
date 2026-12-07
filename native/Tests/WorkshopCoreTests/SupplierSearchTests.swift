// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import Foundation
import Testing
@testable import WorkshopCore

@Suite struct SupplierSearchTests {

    @Test(arguments: [
        ("$1,234.50", "USD", 1234.5), ("$0.125", "USD", 0.125), ("£0.39", "GBP", 0.39), ("0,49 €", "EUR", 0.49),
        ("0,036 €", "EUR", 0.036), ("1.234,50 €", "EUR", 1234.5), ("1,234", "USD", 1234), ("1,234", "EUR", 1.234),
        ("0,125", "USD", 0.125), ("1,234,567", "USD", 1_234_567), ("kr. 12,50", "SEK", 12.5), ("$.50", "USD", 0.5),
        ("1 234,50", "EUR", 1234.5), ("125", "USD", 125),
        ("1,234,567.50", "USD", 1_234_567.5), ("12,34,567", "INR", 1_234_567), ("1.234.567,5", "EUR", 1_234_567.5),
    ])
    func readsPrices(text: String, currency: String, expected: Double) {
        #expect(Money.parse(text, currency: currency) == expected)
    }

    @Test(arguments: ["", "call", "-5", "$-5", "12 or 15", "15.0.0", "1.2.3", "0.1.2", "1,2.50", "1.234,567,890"])
    func rejectsOtherText(text: String) {
        #expect(Money.parse(text, currency: "USD") == nil)
    }

    @Test func smallPricesDoNotShowAsZero() {
        #expect(Money.format(0.004, currency: "USD").contains("004"))
    }

    private func results(_ json: String, status: Int = 200) throws -> [SupplierSearchResult] {
        try MouserSearcher.results(from: Data(json.utf8), status: status, key: "SECRET-1")
    }

    @Test func incompletePartsDoNotHideTheOthers() throws {
        let found = try results("""
        {"Errors": [], "SearchResults": {"Parts": [
          {"MouserPartNumber": "N/A", "ManufacturerPartNumber": "A"},
          {"MouserPartNumber": 7},
          {"MouserPartNumber": "1-REEL", "AvailabilityInStock": "9",
           "PriceBreaks": [{"Quantity": 10000, "Price": "$0.003"}, {"Quantity": 5000, "Price": "$0.004"}]},
          {"MouserPartNumber": "2-NOPRICE", "PriceBreaks": null},
          {"MouserPartNumber": "579-MCP3008-I/P", "Description": "ADC", "AvailabilityInStock": "5",
           "PriceBreaks": [{"Quantity": 1, "Price": "2,50 €", "Currency": "EUR"}]},
          {"MouserPartNumber": "579-MCP3008-I/P", "Description": "duplicate"}
        ]}}
        """)
        let sorted = SupplierSearchService.sorted(found)
        #expect(sorted.map(\.sku) == ["579-MCP3008-I/P", "1-REEL", "2-NOPRICE"])
        #expect(sorted.map(\.price) == [2.5, 0.004, nil])
        #expect(sorted.map(\.minQuantity) == [1, 5000, 1])
        #expect(sorted[0].currency == "EUR")
        #expect(sorted[0].url?.absoluteString.hasSuffix("/579-MCP3008-I%2FP") == true)
        #expect(sorted[2].priceString == "No price")
    }

    @Test func failuresAreNotEmptyResults() throws {
        #expect(throws: SupplierSearchError.self) { try results("", status: 503) }
        #expect(throws: SupplierSearchError.self) { try results("not json") }
        #expect(try results(#"{"Errors": [], "SearchResults": null}"#).isEmpty)
    }

    @Test(arguments: [200, 403])
    func apiErrorIsShownWithoutTheKey(status: Int) {
        let error = #expect(throws: SupplierSearchError.self) {
            try results(#"{"Errors": [{"Message": "Bad key secret-1"}], "SearchResults": null}"#, status: status)
        }
        #expect(error?.localizedDescription == "Bad key (key)")
    }

    @Test func keyIsEncodedInTheRequest() throws {
        let url = try #require(try MouserSearcher.request(keyword: "x", key: "a#b&c").url)
        #expect(url.query(percentEncoded: true) == "apiKey=a%23b%26c")
    }

    @Test func onlyWebLinksOpen() {
        #expect(webURL(from: "https://www.mouser.com/x") != nil)
        for bad in ["file:///etc/hosts", "custom://x", "https://", "", nil] { #expect(webURL(from: bad) == nil) }
    }
}

/// Uses a throwaway defaults suite and a fake keychain.
@Suite struct KeyMigrationTests {

    private func migrate(stored: Bool?, writeFails: Bool = false) throws -> (written: String?, leftInDefaults: Bool) {
        let name = "pw-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("old", forKey: "k")
        var written: String?
        KeychainHelper.migrateFromDefaults(
            key: "k", defaults: defaults,
            exists: { _ in
                guard let stored else { throw KeychainError(status: -1) }
                return stored
            },
            set: { value, _ in
                if writeFails { throw KeychainError(status: -1) }
                written = value
            })
        return (written, defaults.string(forKey: "k") != nil)
    }

    @Test func oldKeyIsMovedOnlyWhenNoneIsStored() throws {
        #expect(try migrate(stored: false) == ("old", false))
        #expect(try migrate(stored: true) == (nil, false))
    }

    @Test func keychainProblemLeavesTheOldKey() throws {
        #expect(try migrate(stored: nil) == (nil, true))
        #expect(try migrate(stored: false, writeFails: true) == (nil, true))
    }
}
