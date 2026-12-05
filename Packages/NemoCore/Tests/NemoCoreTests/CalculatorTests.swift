import Foundation
import Testing
@testable import NemoCore

struct CalculatorTests {
    let calc = SwiftCalculator()
    let rates = CurrencyRates(base: "EUR", rates: ["USD": 1.25, "GBP": 0.8, "JPY": 160, "INR": 100, "KRW": 1500])
    // 2024-06-12 10:00 UTC
    let now = Date(timeIntervalSince1970: 1_718_186_400)

    func ctx(defaultCurrency: String? = "USD") -> CalculatorContext {
        CalculatorContext(
            now: now,
            timeZone: TimeZone(identifier: "UTC")!,
            locale: Locale(identifier: "en_US"),
            rates: rates,
            defaultCurrency: defaultCurrency
        )
    }

    func eval(_ query: String, defaultCurrency: String? = "USD") -> CalculatorResult? {
        calc.evaluate(query, context: ctx(defaultCurrency: defaultCurrency))
    }

    @Test(arguments: [
        ("2+2", "4"),
        ("2 + 3 * 4", "14"),
        ("(2 + 3) * 4", "20"),
        ("10 / 4", "2.5"),
        ("2^10", "1,024"),
        ("2**3", "8"),
        ("-2^2", "-4"),
        ("0.1 + 0.2", "0.3"),
        ("7 mod 3", "1"),
        ("5!", "120"),
        ("sqrt(16)", "4"),
        ("sqrt 16 + 1", "5"),
        ("max(3, 9, 4)", "9"),
        ("2pi", "6.28318530718"),
        ("pi", "3.14159265359"),
        ("1,000 * 3", "3,000"),
        ("90,000 + 1", "90,001"),
        ("1,234,567.89 + 0.11", "1,234,568"),
        ("1,00,000 / 2", "50,000"),
        ("12,34,567 + 1", "1,234,568"),
        ("max(12,34)", "34"),
        ("min(3, 9, 4)", "3"),
        ("5k / 2", "2,500"),
        ("1e3 + 1", "1,001"),
        ("0xff + 1", "256"),
        ("3 × 4", "12"),
        ("2 x 2", "4"),
        ("2x2", "4"),
        ("2X3", "6"),
        ("1.5x4", "6"),
        ("(1+1)x3", "6"),
        ("2x(3+1)", "8"),
        ("12 ÷ 4", "3"),
        ("what is 6 * 7", "42"),
        ("6*7=", "42"),
        ("1/3", "0.333333333333"),
    ])
    func arithmetic(query: String, expected: String) {
        let result = eval(query)
        #expect(result?.output == expected, "\(query)")
        #expect(result?.kind == .math)
    }

    @Test(arguments: [
        ("20% of 50", "10"),
        ("50 + 20%", "60"),
        ("50 - 10%", "45"),
        ("25% off 80", "60"),
        ("10% * 200", "20"),
    ])
    func percentages(query: String, expected: String) {
        #expect(eval(query)?.output == expected, "\(query)")
    }

    @Test(arguments: [
        ("5 km to mi", "3.10685596119 mi"),
        ("5 km in mi", "3.10685596119 mi"),
        ("10 in to cm", "25.4 cm"),
        ("100 c to f", "212 °F"),
        ("32°f in °c", "0 °C"),
        ("1 kg to lb", "2.20462262185 lb"),
        ("60 mph to km/h", "96.56064 km/h"),
        ("2 hours to min", "120 min"),
        ("1 gb to mb", "1,000 MB"),
        ("1 sq ft to m2", "0.09290304 m²"),
        ("3 days in hours", "72 hr"),
        ("5 km + 300 m to m", "5,300 m"),
        ("1 mile + 1 km", "1.62137119224 mi"),
        ("5 ft 3 in to cm", "160.02 cm"),
        ("1h 30min to min", "90 min"),
        ("5 lb to kg", "2.26796185 kg"),
    ])
    func units(query: String, expected: String) {
        let result = eval(query)
        #expect(result?.output == expected, "\(query)")
        #expect(result?.kind == .unit)
    }

    @Test func unitNameLabel() {
        #expect(eval("5 km to mi")?.outputLabel == "Miles")
    }

    @Test(arguments: [
        ("100 usd to eur", "€80.00"),
        ("100 eur in gbp", "£80.00"),
        ("$50 to inr", "₹4,000.00"),
        ("10 euros to dollars", "$12.50"),
        ("100 usd", "$100.00"),
        ("20 eur", "$25.00"),
        ("£10 + 5 eur to usd", "$21.88"),
        ("$30 + 15%", "$34.50"),
        ("KRW 90,000 to usd", "$75.00"),
        ("90,000 KRW to USD", "$75.00"),
        ("USD 1,000.50 to EUR", "€800.40"),
        ("INR 1,00,000 to USD", "$1,250.00"),
    ])
    func currency(query: String, expected: String) {
        let result = eval(query)
        if query == "100 usd" {
            #expect(result == nil, "same-currency amount shouldn't show")
        } else {
            #expect(result?.output == expected, "\(query)")
            #expect(result?.kind == .currency)
        }
    }

    @Test func currencyCopyValueHasNoSymbol() {
        #expect(eval("100 usd to eur")?.copyValue == "80")
    }

    @Test func currencyRequiresRates() {
        let noRates = CalculatorContext(now: now, locale: Locale(identifier: "en_US"), rates: nil, defaultCurrency: "USD")
        #expect(calc.evaluate("100 eur to usd", context: noRates) == nil)
    }

    @Test(arguments: [
        "", "safari", "42", "3.14", "iphone 15", "1password", "7zip", "mp3", "5 km", "-3",
        "10%", "2 apps", "hello world", "10:30", "1 /", "(2 + 3", "5 km to kg", "e",
        "chrome", "in", "to", "x", "1 lb", "5 km 3",
    ])
    func notACalculation(query: String) {
        #expect(eval(query) == nil, "\(query)")
    }

    @Test func timeInCity() {
        let result = eval("time in tokyo")
        #expect(result?.kind == .time)
        #expect(result?.outputLabel == "Tokyo")
        #expect(result?.output.contains("7:00") == true)
    }

    @Test func timeConversionBetweenZones() {
        // 3pm in London (BST, UTC+1) on 12 June is 14:00 UTC → 10:00 AM in New York (EDT).
        let result = eval("3pm london in new york")
        #expect(result?.output.contains("10:00") == true)
        #expect(result?.outputLabel == "New York")
    }

    @Test func timeFromLocalZone() {
        // Local zone is UTC here: 9am UTC → 6pm JST.
        #expect(eval("9am to jst")?.output.contains("6:00") == true)
        #expect(eval("9:30 in india")?.output.contains("3:00") == true)
    }

    @Test func parsesECBFeed() throws {
        let xml = """
        <gesmes:Envelope><Cube><Cube time='2024-06-12'>
        <Cube currency='USD' rate='1.0812'/><Cube currency='JPY' rate='169.79'/>
        </Cube></Cube></gesmes:Envelope>
        """
        let parsed = try #require(CurrencyRates.parseECB(xml))
        #expect(parsed.base == "EUR")
        #expect(parsed.date == "2024-06-12")
        #expect(parsed.rates["USD"] == 1.0812)
        #expect(parsed.convert(1, from: "EUR", to: "JPY") == 169.79)
        #expect(CurrencyRates.parseECB("<html>nope</html>") == nil)
    }
}
