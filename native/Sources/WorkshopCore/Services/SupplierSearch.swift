// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import Foundation

// MARK: - Results

/// A single product returned by a supplier search.
public struct SupplierSearchResult: Identifiable, Sendable {
    /// `"{supplierSlug}-{sku}"`
    public let id: String
    /// Matches ``Supplier/slug`` (e.g. `"mouser"`).
    public let supplierSlug: String
    public let supplierName: String
    public let sku: String
    public let title: String
    /// Unit price when buying ``minQuantity``, or nil when the supplier gives none.
    public let price: Double?
    /// ISO 4217 code of ``price``.
    public let currency: String
    /// Smallest quantity sold at ``price``; above 1 for parts sold only by the reel.
    public let minQuantity: Int
    public let inStock: Bool
    public let stockQty: Int?
    public let url: URL?

    public var priceString: String {
        price.map { Money.format($0, currency: currency) } ?? "No price"
    }
}

/// Results plus a readable note for each supplier that failed, so the UI can
/// tell "no results" from "the search failed".
public struct SupplierSearchOutcome: Sendable {
    public let results: [SupplierSearchResult]
    public let failures: [String]
    public init(results: [SupplierSearchResult], failures: [String]) {
        self.results  = results
        self.failures = failures
    }
}

enum SupplierSearchError: LocalizedError {
    case httpStatus(Int)
    case api(String)
    case unreadable

    var errorDescription: String? {
        switch self {
        case .httpStatus(401): "The API key was rejected. Check it in Settings."
        // Mouser uses 403 both for bad keys and for used-up call limits.
        case .httpStatus(403): "The request was refused. Check the API key in Settings; the call limit may also be reached."
        case .httpStatus(429): "Too many requests. Try again later."
        case .httpStatus(let code): "The server answered with error \(code)."
        case .api(let message): message
        case .unreadable: "The answer could not be read."
        }
    }
}

// MARK: - SupplierSearchService

/// Searches every supplier that offers a usable search API. Today that is
/// Mouser only: Tayda, Love My Switches and Mammoth block scripted access.
public struct SupplierSearchService: Sendable {
    public static let shared = SupplierSearchService()

    private let mouser = MouserSearcher()

    /// Priced parts come first, then parts sold singly, then the lowest price.
    /// An empty key skips Mouser.
    public func searchAll(query: String, mouserKey: String) async -> SupplierSearchOutcome {
        do {
            let found = try await mouser.search(query: query, apiKey: mouserKey)
            return SupplierSearchOutcome(results: Self.sorted(found), failures: [])
        } catch {
            return SupplierSearchOutcome(results: [], failures: ["Mouser: \(error.localizedDescription)"])
        }
    }

    static func sorted(_ results: [SupplierSearchResult]) -> [SupplierSearchResult] {
        func rank(_ r: SupplierSearchResult) -> (Int, Int, Double) {
            (r.price == nil ? 1 : 0, r.minQuantity > 1 ? 1 : 0, r.price ?? 0)
        }
        return results.sorted { rank($0) < rank($1) }
    }
}

// MARK: - MouserSearcher

/// Mouser Search API v1. Needs a free key from https://www.mouser.com/api-hub/
struct MouserSearcher: Sendable {
    // Ephemeral, because the request URL contains the API key.
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest  = 15
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config)
    }()

    func search(query: String, apiKey: String) async throws -> [SupplierSearchResult] {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !keyword.isEmpty else { return [] }

        let (data, response) = try await session.data(for: Self.request(keyword: keyword, key: key))
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        return try Self.results(from: data, status: status, key: key)
    }

    static func request(keyword: String, key: String) throws -> URLRequest {
        var components = URLComponents(string: "https://api.mouser.com/api/v1/search/keyword")!
        components.queryItems = [URLQueryItem(name: "apiKey", value: key)]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(MouserRequest(SearchByKeywordRequest: .init(keyword: keyword)))
        return request
    }

    /// Mouser reports problems in an `Errors` list, sometimes with status 200.
    static func results(from data: Data, status: Int, key: String) throws -> [SupplierSearchResult] {
        let response = try? JSONDecoder().decode(MouserResponse.self, from: data)
        if let error = response?.Errors?.first {
            var message = error.Message ?? "Mouser reported an error."
            // Error texts can quote the key.
            for secret in [key, key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key]
            where !secret.isEmpty {
                message = message.replacingOccurrences(of: secret, with: "(key)", options: .caseInsensitive)
            }
            throw SupplierSearchError.api(message)
        }
        guard status == 200 else { throw SupplierSearchError.httpStatus(status) }
        guard let response else { throw SupplierSearchError.unreadable }

        var seen = Set<String>()
        return (response.SearchResults?.Parts ?? []).compactMap(\.value).compactMap { part in
            // "N/A" marks parts Mouser lists but doesn't sell.
            guard let sku = part.MouserPartNumber?.trimmingCharacters(in: .whitespaces),
                  !sku.isEmpty, sku.uppercased() != "N/A", seen.insert(sku).inserted
            else { return nil }
            return result(for: part, sku: sku)
        }
    }

    private static func result(for part: MouserPart, sku: String) -> SupplierSearchResult {
        let prices = (part.PriceBreaks ?? []).compactMap { tier -> (quantity: Int, price: Double, currency: String)? in
            let currency = tier.Currency?.nilIfEmpty ?? "USD"
            guard let quantity = tier.Quantity,
                  let price = tier.Price.flatMap({ Money.parse($0, currency: currency) }), price > 0
            else { return nil }
            return (quantity, price, currency)
        }
        let smallest = prices.min { $0.quantity < $1.quantity }
        let available = part.AvailabilityInStock.flatMap { Int($0) } ?? 0

        // A part number may contain "/", which would split the path.
        let pathSafe = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        let fallbackURL = sku.addingPercentEncoding(withAllowedCharacters: pathSafe)
            .flatMap { URL(string: "https://www.mouser.com/ProductDetail/\($0)") }
        let productURL = webURL(from: part.ProductDetailUrl).flatMap { $0.scheme == "https" ? $0 : nil }

        return SupplierSearchResult(
            id:           "mouser-\(sku)",
            supplierSlug: "mouser",
            supplierName: "Mouser Electronics",
            sku:          sku,
            title:        part.Description?.nilIfEmpty ?? part.ManufacturerPartNumber?.nilIfEmpty ?? sku,
            price:        smallest?.price,
            currency:     smallest?.currency ?? "USD",
            minQuantity:  max(1, smallest?.quantity ?? 1),
            inStock:      available > 0,
            stockQty:     available,
            url:          productURL ?? fallbackURL
        )
    }
}

// MARK: - Mouser JSON (property names follow the API)

private struct MouserRequest: Encodable {
    struct Keyword: Encodable {
        let keyword: String
        var records = 8
        var startingRecord = 0
        var searchOptions = "string"
        var searchWithYourSignUpLanguage = "false"
    }
    let SearchByKeywordRequest: Keyword
}

// Everything is optional, and an unreadable part is skipped, so one odd part
// can't hide the others.
private struct MouserResponse: Decodable {
    struct APIError: Decodable { let Message: String? }
    struct Results: Decodable { let Parts: [Lossy<MouserPart>]? }
    let Errors: [APIError]?
    let SearchResults: Results?
}

private struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) { value = try? T(from: decoder) }
}

private struct MouserPart: Decodable {
    struct PriceBreak: Decodable {
        let Quantity: Int?
        let Price: String?
        let Currency: String?
    }
    let ManufacturerPartNumber: String?
    let MouserPartNumber: String?
    let Description: String?
    let AvailabilityInStock: String?
    let ProductDetailUrl: String?
    let PriceBreaks: [PriceBreak]?
}
