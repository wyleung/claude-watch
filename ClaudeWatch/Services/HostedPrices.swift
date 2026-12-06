import Foundation

/// What hosted models would have charged for work a local model did: an estimate, never spend.
///
/// `Resources/hosted.json` is a word-for-word copy of `prices/hosted.json` in wyleung/tokenbank
/// (TB-9), the table tokenbank prices local work from, so the two agree.
/// Copy it again when tokenbank adds a row. Rows are never changed: a new price is a new row with
/// its own `validFrom`, so an entry priced at ingest by the row valid on its day stays right. A new
/// *model* is another matter: stored days were priced without it, so bump
/// `ParsedFileCursor.currentIngestVersion` with the copy; days whose logs are gone show "n/a" for it.
struct HostedPrice: Decodable, Sendable {
    struct Rates: Decodable, Sendable {
        let input: Double
        let cacheWrite5m: Double?
        let cacheRead: Double?
        let output: Double
    }

    /// A request whose whole prompt, cached part included, is longer than `promptTokens` is
    /// billed at these rates instead, all of it.
    struct Above: Decodable, Sendable {
        let promptTokens: Int
        let rates: Rates

        enum CodingKeys: String, CodingKey { case promptTokens }
        init(from decoder: Decoder) throws {
            promptTokens = try decoder.container(keyedBy: CodingKeys.self).decode(Int.self, forKey: .promptTokens)
            rates = try Rates(from: decoder)
        }
    }

    let model: String
    let name: String
    let provider: String
    let validFrom: String
    let readOn: String
    let source: String
    let rates: Rates
    let above: Above?

    enum CodingKeys: String, CodingKey { case model, name, provider, validFrom, readOn, source, above }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        model = try c.decode(String.self, forKey: .model)
        name = try c.decode(String.self, forKey: .name)
        provider = try c.decode(String.self, forKey: .provider)
        validFrom = try c.decode(String.self, forKey: .validFrom)
        readOn = try c.decode(String.self, forKey: .readOn)
        source = try c.decode(String.self, forKey: .source)
        rates = try Rates(from: decoder)
        above = try c.decodeIfPresent(Above.self, forKey: .above)
    }

    /// One request, in US dollars. Priced as tokenbank prices it: fresh input as a 5-minute
    /// cache write where the model has one (Claude Code marks its prompts for caching, so a
    /// hosted model would have written them), cached input at the cache-read price, and a price
    /// the page does not give falls back to plain input.
    func cost(input: Int, cacheCreation: Int, cacheRead: Int, output: Int) -> Double {
        let prompt = input + cacheCreation + cacheRead
        let r = above.flatMap { prompt > $0.promptTokens ? $0.rates : nil } ?? rates
        return (Double(input + cacheCreation) * (r.cacheWrite5m ?? r.input)
            + Double(cacheRead) * (r.cacheRead ?? r.input)
            + Double(output) * r.output) / 1_000_000
    }
}

struct HostedPrices: Sendable {
    let rows: [HostedPrice]

    private struct Document: Decodable { let rows: [HostedPrice] }

    /// Throws on anything malformed: half a table gives a confidently wrong estimate.
    init(json: Data) throws { rows = try JSONDecoder().decode(Document.self, from: json).rows }

    /// The table built into the app. A missing or broken copy is a build defect, so it stops
    /// the app loudly rather than showing estimates of nothing.
    static let bundled: HostedPrices = {
        guard let url = Bundle.main.url(forResource: "hosted", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let table = try? HostedPrices(json: data) else {
            fatalError("Resources/hosted.json is missing or malformed")
        }
        return table
    }()

    /// Claude Code's own models are Claude's; anything else ran on a local server.
    static func isLocal(_ model: String) -> Bool { !model.hasPrefix("claude") }

    /// Each model's newest row, in the table's order: what the reference picker offers.
    var models: [HostedPrice] {
        var seen = Set<String>()
        return Array(rows.reversed().filter { seen.insert($0.model).inserted }.reversed())
    }

    /// The row that held for a model on a day (`yyyy-MM-dd`): its newest valid by then. Before
    /// its first, the first, since no older price is known.
    func row(_ model: String, day: String) -> HostedPrice? {
        let mine = rows.filter { $0.model == model }.sorted { $0.validFrom < $1.validFrom }
        return mine.last { $0.validFrom <= day } ?? mine.first
    }

    /// One request on every model in the table, keyed by model id.
    func asIfCosts(day: String, input: Int, cacheCreation: Int, cacheRead: Int, output: Int) -> [String: Double] {
        var out: [String: Double] = [:]
        for model in Set(rows.map(\.model)) {
            out[model] = row(model, day: day)?.cost(
                input: input, cacheCreation: cacheCreation, cacheRead: cacheRead, output: output
            )
        }
        return out
    }
}
