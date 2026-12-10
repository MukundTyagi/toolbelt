import Foundation

/// Daily reference rates (European Central Bank, via frankfurter.dev), cached on
/// disk so conversions keep working offline from the last rates.
struct CurrencyRates: Codable, Equatable {
    /// Units of each currency per 1 EUR.
    var perEUR: [String: Double]
    var date: String
    var fetched: Date

    func convert(_ amount: Double, from: String, to: String) -> Double? {
        guard let a = perEUR[from], let b = perEUR[to], a > 0 else { return nil }
        return amount / a * b
    }

    var codes: Set<String> { Set(perEUR.keys) }
}

final class CurrencyService: @unchecked Sendable {
    static let shared = CurrencyService()

    private let lock = NSLock()
    private var cached: CurrencyRates?
    private var fetching = false

    private var fileURL: URL {
        LauncherStore.defaultURL.deletingLastPathComponent().appendingPathComponent("currency-rates.json")
    }

    var rates: CurrencyRates? {
        lock.lock(); defer { lock.unlock() }
        if cached == nil, let data = try? Data(contentsOf: fileURL) {
            cached = try? JSONDecoder().decode(CurrencyRates.self, from: data)
        }
        return cached
    }

    /// Refreshes once the cached rates are more than 12 hours old.
    func refreshIfStale() {
        if let r = rates, Date().timeIntervalSince(r.fetched) < 12 * 3600 { return }
        lock.lock()
        if fetching { lock.unlock(); return }
        fetching = true
        lock.unlock()
        var request = URLRequest(url: URL(string: "https://api.frankfurter.dev/v1/latest?base=EUR")!)
        request.timeoutInterval = 10
        URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            guard let self else { return }
            defer { self.lock.lock(); self.fetching = false; self.lock.unlock() }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  var rates = json["rates"] as? [String: Double] else { return }
            rates["EUR"] = 1
            let fresh = CurrencyRates(perEUR: rates, date: json["date"] as? String ?? "", fetched: Date())
            self.lock.lock(); self.cached = fresh; self.lock.unlock()
            if let out = try? JSONEncoder().encode(fresh) { try? out.write(to: self.fileURL, options: .atomic) }
        }.resume()
    }

    /// Symbols and words people type for currencies.
    static let aliases: [String: String] = [
        "$": "USD", "us$": "USD", "dollar": "USD", "dollars": "USD", "bucks": "USD", "usd": "USD",
        "€": "EUR", "euro": "EUR", "euros": "EUR",
        "£": "GBP", "quid": "GBP", "sterling": "GBP",
        "¥": "JPY", "yen": "JPY",
        "₹": "INR", "rs": "INR", "rs.": "INR", "rupee": "INR", "rupees": "INR", "inr": "INR",
        "rp": "IDR", "rupiah": "IDR",
        "yuan": "CNY", "rmb": "CNY", "renminbi": "CNY",
        "₩": "KRW", "won": "KRW",
        "a$": "AUD", "c$": "CAD", "s$": "SGD", "hk$": "HKD", "nz$": "NZD",
        "฿": "THB", "baht": "THB", "ringgit": "MYR", "rm": "MYR", "peso": "MXN", "pesos": "MXN",
        "franc": "CHF", "francs": "CHF", "real": "BRL", "reais": "BRL", "lira": "TRY", "₺": "TRY",
        "zloty": "PLN", "krona": "SEK", "kronor": "SEK", "krone": "NOK",
    ]

    static func code(for token: String, in codes: Set<String>) -> String? {
        let t = token.trimmingCharacters(in: .whitespaces).lowercased()
        if let a = aliases[t], codes.contains(a) { return a }
        let up = t.uppercased()
        return codes.contains(up) && t.count == 3 ? up : nil
    }

    /// The currency conversions default to (the user's region, or USD).
    static var localCode: String {
        Locale.current.currency?.identifier ?? "USD"
    }
}
