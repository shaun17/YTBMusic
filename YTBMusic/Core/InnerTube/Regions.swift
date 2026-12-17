import Foundation

/// The countries the app offers: one whose catalogue it browses, and any
/// whose charts Home shows besides.
enum Regions {
    /// What Settings offers as the catalogue's country.
    static let catalogue: [String] = ["JP", "US", "HK", "TW", "KR", "SG", "GB"]

    /// YouTube's code for its worldwide charts.
    static let worldwide = "ZZ"

    private static let names: [String: String] = [
        "ZZ": "全球", "JP": "日本", "US": "美国", "HK": "香港", "TW": "台湾",
        "KR": "韩国", "SG": "新加坡", "GB": "英国",
    ]

    static func name(_ code: String) -> String {
        names[code] ?? Locale(identifier: "zh-Hans").localizedString(forRegionCode: code) ?? code
    }

    // MARK: Charts

    /// Where the countries whose charts Home shows are kept, as codes
    /// joined by commas, in the order they were chosen.
    static let chartsKey = "chartCountries"

    /// What can be chosen for charts: the worldwide ones, the catalogue's
    /// countries, and the region set, if it is none of these.
    static func chartChoices(region: String) -> [String] {
        let all = [worldwide] + catalogue
        return all.contains(region) ? all : all + [region]
    }

    /// The countries whose charts Home shows, in the order chosen; the
    /// region's alone until any are.
    static func charts(_ stored: String, region: String) -> [String] {
        var seen = Set<String>()
        let codes = stored.split(separator: ",").map(String.init).filter { !$0.isEmpty && seen.insert($0).inserted }
        return codes.isEmpty ? [region] : codes
    }

    /// The choice with code added at the end, or taken out; the last one
    /// left stays.
    static func toggling(_ code: String, in chosen: [String]) -> [String] {
        guard chosen.contains(code) else { return chosen + [code] }
        return chosen == [code] ? chosen : chosen.filter { $0 != code }
    }
}
