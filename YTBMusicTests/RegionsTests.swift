import Testing
@testable import YTBMusic

struct ChartCountriesTests {
    @Test func theRegionsOwnUntilAnyAreChosen() {
        #expect(Regions.charts("", region: "US") == ["US"])
        #expect(Regions.charts(",", region: "JP") == ["JP"])
    }

    @Test func keepsTheOrderChosenOnceEach() {
        #expect(Regions.charts("US,JP", region: "US") == ["US", "JP"])
        #expect(Regions.charts("JP,US,JP", region: "US") == ["JP", "US"])
    }

    @Test func aCountryTickedGoesLast() {
        #expect(Regions.toggling("JP", in: ["US"]) == ["US", "JP"])
        #expect(Regions.toggling("ZZ", in: ["US", "JP"]) == ["US", "JP", "ZZ"])
    }

    @Test func aCountryUntickedLeavesTheRestInOrder() {
        #expect(Regions.toggling("US", in: ["US", "JP", "KR"]) == ["JP", "KR"])
    }

    @Test func theLastOneStays() {
        #expect(Regions.toggling("JP", in: ["JP"]) == ["JP"])
    }

    @Test func aRegionNotOfferedCanStillBeChosen() {
        #expect(Regions.chartChoices(region: "US").first == Regions.worldwide)
        #expect(!Regions.chartChoices(region: "US").contains("CA"))
        #expect(Regions.chartChoices(region: "CA").last == "CA")
    }

    @Test func namesInChinese() {
        #expect(Regions.name("ZZ") == "全球")
        #expect(Regions.name("JP") == "日本")
        #expect(Regions.name("CA") == "加拿大")
    }
}
