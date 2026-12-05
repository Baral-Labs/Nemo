import Foundation

/// Names (lowercased) → Foundation units. Foundation's `Dimension` handles the conversion math.
enum CalcUnits {
    static func lookup(_ name: String) -> Dimension? {
        table[name.lowercased()]
    }

    static func isUnit(_ name: String) -> Bool {
        table[name.lowercased()] != nil
    }

    static func compatible(_ a: Dimension, _ b: Dimension) -> Bool {
        // Foundation's built-in units can be private subclasses, so compare base units instead of types.
        type(of: a).baseUnit().symbol == type(of: b).baseUnit().symbol
    }

    static func convert(_ value: Double, from: Dimension, to: Dimension) -> Double {
        to.converter.value(fromBaseUnitValue: from.converter.baseUnitValue(fromValue: value))
    }

    private static let table: [String: Dimension] = {
        var t: [String: Dimension] = [:]
        func add(_ unit: Dimension, _ names: String...) {
            for name in names { t[name] = unit }
        }

        // Length
        add(UnitLength.meters, "m", "meter", "meters", "metre", "metres")
        add(UnitLength.kilometers, "km", "kilometer", "kilometers", "kilometre", "kilometres", "kms")
        add(UnitLength.centimeters, "cm", "centimeter", "centimeters", "centimetre", "centimetres")
        add(UnitLength.millimeters, "mm", "millimeter", "millimeters", "millimetre", "millimetres")
        add(UnitLength.micrometers, "µm", "um", "micrometer", "micrometers", "micron", "microns")
        add(UnitLength.nanometers, "nm", "nanometer", "nanometers")
        add(UnitLength.miles, "mi", "mile", "miles")
        add(UnitLength.yards, "yd", "yard", "yards", "yds")
        add(UnitLength.feet, "ft", "foot", "feet")
        add(UnitLength.inches, "in", "inch", "inches")
        add(UnitLength.nauticalMiles, "nmi", "nautical mile", "nautical miles")
        add(UnitLength.lightyears, "ly", "lightyear", "lightyears", "light year", "light years")

        // Mass
        add(UnitMass.grams, "g", "gram", "grams", "gramme", "grammes", "gm")
        add(UnitMass.kilograms, "kg", "kilogram", "kilograms", "kilo", "kilos", "kgs")
        add(UnitMass.milligrams, "mg", "milligram", "milligrams")
        add(UnitMass.micrograms, "µg", "mcg", "microgram", "micrograms")
        add(UnitMass.metricTons, "t", "tonne", "tonnes", "metric ton", "metric tons")
        add(UnitMass.shortTons, "ton", "tons", "short ton", "short tons")
        add(UnitMass(symbol: "lb", converter: UnitConverterLinear(coefficient: 0.45359237)), "lb", "lbs", "pound", "pounds")
        add(UnitMass(symbol: "oz", converter: UnitConverterLinear(coefficient: 0.028349523125)), "oz", "ounce", "ounces")
        add(UnitMass.stones, "st", "stone", "stones")

        // Temperature
        add(UnitTemperature.celsius, "°c", "c", "celsius", "degc", "centigrade")
        add(UnitTemperature.fahrenheit, "°f", "f", "fahrenheit", "degf")
        add(UnitTemperature.kelvin, "kelvin", "°k")

        // Volume
        add(UnitVolume.liters, "l", "liter", "liters", "litre", "litres", "ltr")
        add(UnitVolume.milliliters, "ml", "milliliter", "milliliters", "millilitre", "millilitres")
        add(UnitVolume.centiliters, "cl", "centiliter", "centiliters")
        add(UnitVolume.cubicMeters, "m3", "m³", "cubic meter", "cubic meters")
        add(UnitVolume.gallons, "gal", "gallon", "gallons")
        add(UnitVolume.imperialGallons, "imperial gallon", "imperial gallons")
        add(UnitVolume.quarts, "qt", "quart", "quarts")
        add(UnitVolume.pints, "pt", "pint", "pints")
        add(UnitVolume.cups, "cup", "cups")
        add(UnitVolume.fluidOunces, "floz", "fl oz", "fluid ounce", "fluid ounces")
        add(UnitVolume.tablespoons, "tbsp", "tablespoon", "tablespoons")
        add(UnitVolume.teaspoons, "tsp", "teaspoon", "teaspoons")

        // Area
        add(UnitArea.squareMeters, "m2", "m²", "sqm", "sq m", "square meter", "square meters", "square metre", "square metres")
        add(UnitArea.squareKilometers, "km2", "km²", "sq km", "square kilometer", "square kilometers")
        add(UnitArea.squareFeet, "ft2", "ft²", "sqft", "sq ft", "square foot", "square feet")
        add(UnitArea.squareMiles, "mi2", "mi²", "sq mi", "square mile", "square miles")
        add(UnitArea.acres, "acre", "acres", "ac")
        add(UnitArea.hectares, "ha", "hectare", "hectares")

        // Speed
        add(UnitSpeed(symbol: "km/h", converter: UnitConverterLinear(coefficient: 1 / 3.6)), "km/h", "kmh", "kph", "kmph")
        add(UnitSpeed(symbol: "mph", converter: UnitConverterLinear(coefficient: 0.44704)), "mph", "mi/h")
        add(UnitSpeed.metersPerSecond, "m/s", "mps")
        add(UnitSpeed.knots, "kn", "kt", "knot", "knots")

        // Duration
        add(UnitDuration.milliseconds, "ms", "millisecond", "milliseconds")
        add(UnitDuration.seconds, "s", "sec", "secs", "second", "seconds")
        add(UnitDuration.minutes, "min", "mins", "minute", "minutes")
        add(UnitDuration.hours, "h", "hr", "hrs", "hour", "hours")
        add(UnitDuration(symbol: "d", converter: UnitConverterLinear(coefficient: 86_400)), "d", "day", "days")
        add(UnitDuration(symbol: "wk", converter: UnitConverterLinear(coefficient: 604_800)), "wk", "week", "weeks")
        add(UnitDuration(symbol: "yr", converter: UnitConverterLinear(coefficient: 31_557_600)), "yr", "year", "years")

        // Digital storage (lowercase names map to bytes; "bit" names stay explicit)
        add(UnitInformationStorage.bits, "bit", "bits")
        add(UnitInformationStorage.bytes, "b", "byte", "bytes")
        add(UnitInformationStorage.kilobytes, "kb", "kilobyte", "kilobytes")
        add(UnitInformationStorage.megabytes, "mb", "megabyte", "megabytes")
        add(UnitInformationStorage.gigabytes, "gb", "gigabyte", "gigabytes")
        add(UnitInformationStorage.terabytes, "tb", "terabyte", "terabytes")
        add(UnitInformationStorage.kibibytes, "kib", "kibibyte", "kibibytes")
        add(UnitInformationStorage.mebibytes, "mib", "mebibyte", "mebibytes")
        add(UnitInformationStorage.gibibytes, "gib", "gibibyte", "gibibytes")
        add(UnitInformationStorage.tebibytes, "tib", "tebibyte", "tebibytes")
        add(UnitInformationStorage.megabits, "mbit", "megabit", "megabits")
        add(UnitInformationStorage.gigabits, "gbit", "gigabit", "gigabits")

        // Energy & power
        add(UnitEnergy.joules, "j", "joule", "joules")
        add(UnitEnergy.kilojoules, "kj", "kilojoule", "kilojoules")
        add(UnitEnergy.calories, "cal", "calorie", "calories")
        add(UnitEnergy.kilocalories, "kcal", "kilocalorie", "kilocalories")
        add(UnitEnergy.kilowattHours, "kwh", "kilowatt hour", "kilowatt hours")
        add(UnitPower.watts, "w", "watt", "watts")
        add(UnitPower.kilowatts, "kw", "kilowatt", "kilowatts")
        add(UnitPower.horsepower, "hp", "horsepower")

        // Pressure
        add(UnitPressure.kilopascals, "kpa", "kilopascal", "kilopascals")
        add(UnitPressure.bars, "bar", "bars")
        add(UnitPressure.poundsForcePerSquareInch, "psi")

        // Angle & frequency
        add(UnitAngle.degrees, "deg", "degree", "degrees", "°")
        add(UnitAngle.radians, "rad", "radian", "radians")
        add(UnitFrequency.hertz, "hz", "hertz")
        add(UnitFrequency.kilohertz, "khz", "kilohertz")
        add(UnitFrequency.megahertz, "mhz", "megahertz")
        add(UnitFrequency.gigahertz, "ghz", "gigahertz")

        // Fuel efficiency
        add(UnitFuelEfficiency.milesPerGallon, "mpg")
        add(UnitFuelEfficiency.litersPer100Kilometers, "l/100km")
        return t
    }()
}

/// Currency symbols and words that resolve to ISO codes.
enum CalcCurrencies {
    static let symbols: [Character: String] = [
        "$": "USD", "€": "EUR", "£": "GBP", "¥": "JPY", "₹": "INR", "₩": "KRW", "₺": "TRY", "₪": "ILS", "₱": "PHP", "฿": "THB",
    ]

    static let words: [String: String] = [
        "dollar": "USD", "dollars": "USD", "usd": "USD", "bucks": "USD",
        "euro": "EUR", "euros": "EUR",
        "yen": "JPY",
        "rupee": "INR", "rupees": "INR",
        "yuan": "CNY", "rmb": "CNY",
        "franc": "CHF", "francs": "CHF",
        "won": "KRW",
    ]

    /// Resolves an identifier to a currency code that the rate table knows about.
    static func code(for ident: String, rates: CurrencyRates?) -> String? {
        guard let rates else { return nil }
        let lower = ident.lowercased()
        if let code = words[lower], rates.contains(code) { return code }
        if lower.count == 3, rates.contains(lower) { return lower.uppercased() }
        return nil
    }
}
