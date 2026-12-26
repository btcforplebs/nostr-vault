import Foundation

/// A NIP-99 classified listing (kind 30402) as the Sell composer writes it.
/// Kept apart from the view so the tags can be tested, and so a listing we
/// publish reads back through `MarketListing` exactly as it was entered.
struct ListingDraft {
    var title: String
    var summary: String
    var description: String
    var price: String
    var currency: String
    var category: MarketCategory
    var location: String
    var imageURLs: [URL]
    /// Reused when editing, so the listing keeps its address.
    var dTag: String?

    /// Currencies offered in the composer. "SATS" is what Shopstr and
    /// Plebeian write for bitcoin prices; the rest are ISO 4217.
    static let currencies = ["SATS", "USD", "EUR", "CAD", "GBP"]

    private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// How this phone's region writes decimals ("." or ",").
    var decimalMark: String = Locale.current.decimalSeparator ?? "."

    /// The price as the listing carries it: digits and at most one decimal
    /// point. Sats are whole. Nil when it can't be read for sure.
    var normalizedPrice: String? {
        if currency == "SATS" {
            return TypedAmount.normalized(price) == "0" ? "0" : TypedAmount.sats(price, max: 2_100_000_000_000_000).map(String.init)
        }
        return TypedAmount.price(price, decimalMark: decimalMark)
    }

    /// The line under the price: what buyers will see, or why Publish is off.
    var priceNote: String? {
        guard !trimmed(price).isEmpty else { return nil }
        guard let normalizedPrice else {
            return currency == "SATS" ? "Type a whole number of sats, like 21000." : "Can't tell what price this is. Type it like 1250 or 45.50."
        }
        return normalizedPrice == trimmed(price) ? nil : "Listed as \(normalizedPrice) \(currency == "SATS" ? "sats" : currency)."
    }

    /// What the composer needs before Publish is enabled. `MarketListing`
    /// drops listings without a title or a photo, so these are required here
    /// too; a listing the grid would hide is not worth publishing.
    var isComplete: Bool {
        !trimmed(title).isEmpty && normalizedPrice != nil && !imageURLs.isEmpty
    }

    /// Anything filled in or changed, so closing the form asks first.
    var hasInput: Bool {
        ![title, summary, description, price, location].allSatisfy { trimmed($0).isEmpty }
            || !imageURLs.isEmpty || category != .other || currency != Self.currencies[0]
    }

    func content() -> String { trimmed(description) }

    func tags(publishedAt: Int, newDTag: () -> String = { UUID().uuidString.lowercased() }) -> [[String]] {
        var tags: [[String]] = [
            ["d", dTag ?? newDTag()],
            ["title", trimmed(title)],
        ]
        let summary = trimmed(self.summary)
        if !summary.isEmpty { tags.append(["summary", summary]) }
        tags.append(["published_at", String(publishedAt)])
        if let price = normalizedPrice { tags.append(["price", price, currency]) }
        let location = trimmed(self.location)
        if !location.isEmpty { tags.append(["location", location]) }
        for url in imageURLs { tags.append(["image", url.absoluteString]) }
        // Shopstr and MyNostrSpace file listings by these exact names, and
        // `MarketCategory.classify` reads them back to the same category.
        if category != .other { tags.append(["t", category.rawValue]) }
        tags.append(["status", "active"])
        return tags
    }
}
