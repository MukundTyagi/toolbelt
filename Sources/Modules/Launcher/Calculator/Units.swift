import Foundation

/// Unit names the calculator understands, mapped to Foundation `Dimension`s.
enum Units {
    struct Entry { let unit: Dimension; let symbol: String }

    private static func d(_ symbol: String, _ seconds: Double) -> UnitDuration {
        UnitDuration(symbol: symbol, converter: UnitConverterLinear(coefficient: seconds))
    }

    static let table: [String: Entry] = {
        var t: [String: Entry] = [:]
        func add(_ unit: Dimension, _ symbol: String, _ names: [String]) {
            for n in names { t[n] = Entry(unit: unit, symbol: symbol) }
        }
        // Length
        add(UnitLength.meters, "m", ["m", "meter", "meters", "metre", "metres"])
        add(UnitLength.kilometers, "km", ["km", "kms", "kilometer", "kilometers", "kilometre", "kilometres"])
        add(UnitLength.centimeters, "cm", ["cm", "centimeter", "centimeters", "centimetre", "centimetres"])
        add(UnitLength.millimeters, "mm", ["mm", "millimeter", "millimeters", "millimetre", "millimetres"])
        add(UnitLength.micrometers, "µm", ["µm", "um", "micrometer", "micrometers", "micron", "microns"])
        add(UnitLength.nanometers, "nm", ["nanometer", "nanometers"])
        add(UnitLength.miles, "mi", ["mi", "mile", "miles"])
        add(UnitLength.yards, "yd", ["yd", "yds", "yard", "yards"])
        add(UnitLength.feet, "ft", ["ft", "foot", "feet", "'"])
        add(UnitLength.inches, "in", ["in", "inch", "inches", "\""])
        add(UnitLength.nauticalMiles, "nmi", ["nmi", "nautical mile", "nautical miles"])
        add(UnitLength.lightyears, "ly", ["ly", "lightyear", "lightyears", "light year", "light years"])
        // Mass
        add(UnitMass.kilograms, "kg", ["kg", "kgs", "kilo", "kilos", "kilogram", "kilograms"])
        add(UnitMass.grams, "g", ["g", "gram", "grams", "gm", "gms"])
        add(UnitMass.milligrams, "mg", ["mg", "milligram", "milligrams"])
        add(UnitMass.pounds, "lb", ["lb", "lbs", "pound", "pounds"])
        add(UnitMass.ounces, "oz", ["oz", "ounce", "ounces"])
        add(UnitMass.stones, "st", ["st", "stone", "stones"])
        add(UnitMass.metricTons, "t", ["t", "tonne", "tonnes", "ton", "tons"])
        add(UnitMass.carats, "ct", ["carat", "carats"])
        // Temperature
        add(UnitTemperature.celsius, "°C", ["c", "°c", "celsius", "centigrade", "degc"])
        add(UnitTemperature.fahrenheit, "°F", ["f", "°f", "fahrenheit", "degf"])
        add(UnitTemperature.kelvin, "K", ["k", "kelvin"])
        // Volume
        add(UnitVolume.liters, "L", ["l", "liter", "liters", "litre", "litres", "ltr"])
        add(UnitVolume.milliliters, "mL", ["ml", "milliliter", "milliliters", "millilitre", "millilitres"])
        add(UnitVolume.centiliters, "cL", ["cl", "centiliter", "centiliters"])
        add(UnitVolume.deciliters, "dL", ["dl", "deciliter", "deciliters"])
        add(UnitVolume.gallons, "gal", ["gal", "gallon", "gallons"])
        add(UnitVolume.imperialGallons, "imp gal", ["imperial gallon", "imperial gallons"])
        add(UnitVolume.quarts, "qt", ["qt", "quart", "quarts"])
        add(UnitVolume.pints, "pt", ["pt", "pint", "pints"])
        add(UnitVolume.cups, "cup", ["cup", "cups"])
        add(UnitVolume.fluidOunces, "fl oz", ["floz", "fl oz", "fluid ounce", "fluid ounces"])
        add(UnitVolume.tablespoons, "tbsp", ["tbsp", "tablespoon", "tablespoons"])
        add(UnitVolume.teaspoons, "tsp", ["tsp", "teaspoon", "teaspoons"])
        add(UnitVolume.cubicMeters, "m³", ["m3", "m³", "cubic meter", "cubic meters"])
        add(UnitVolume.cubicCentimeters, "cm³", ["cm3", "cm³", "cc"])
        // Area
        add(UnitArea.squareMeters, "m²", ["m2", "m²", "sqm", "sq m", "square meter", "square meters", "square metre", "square metres"])
        add(UnitArea.squareKilometers, "km²", ["km2", "km²", "sqkm", "sq km", "square kilometer", "square kilometers"])
        add(UnitArea.squareFeet, "ft²", ["ft2", "ft²", "sqft", "sq ft", "square foot", "square feet"])
        add(UnitArea.squareInches, "in²", ["in2", "in²", "sqin", "sq in", "square inch", "square inches"])
        add(UnitArea.squareMiles, "mi²", ["mi2", "mi²", "sqmi", "sq mi", "square mile", "square miles"])
        add(UnitArea.acres, "ac", ["acre", "acres", "ac"])
        add(UnitArea.hectares, "ha", ["ha", "hectare", "hectares"])
        // Speed
        add(UnitSpeed.kilometersPerHour, "km/h", ["km/h", "kmh", "kph", "kmph", "kilometers per hour"])
        add(UnitSpeed.milesPerHour, "mph", ["mph", "mi/h", "miles per hour"])
        add(UnitSpeed.metersPerSecond, "m/s", ["m/s", "mps", "meters per second"])
        add(UnitSpeed.knots, "kn", ["kn", "knot", "knots", "kt"])
        // Duration
        add(UnitDuration.seconds, "s", ["s", "sec", "secs", "second", "seconds"])
        add(UnitDuration.milliseconds, "ms", ["ms", "millisecond", "milliseconds"])
        add(UnitDuration.minutes, "min", ["min", "mins", "minute", "minutes"])
        add(UnitDuration.hours, "h", ["h", "hr", "hrs", "hour", "hours"])
        add(d("d", 86_400), "days", ["d", "day", "days"])
        add(d("wk", 604_800), "weeks", ["wk", "wks", "week", "weeks"])
        add(d("mo", 2_629_746), "months", ["mo", "month", "months"])
        add(d("yr", 31_556_952), "years", ["yr", "yrs", "year", "years"])
        // Data
        add(UnitInformationStorage.bits, "bit", ["bit", "bits"])
        add(UnitInformationStorage.bytes, "B", ["b", "byte", "bytes"])
        add(UnitInformationStorage.kilobytes, "KB", ["kb", "kilobyte", "kilobytes"])
        add(UnitInformationStorage.megabytes, "MB", ["mb", "megabyte", "megabytes"])
        add(UnitInformationStorage.gigabytes, "GB", ["gb", "gigabyte", "gigabytes"])
        add(UnitInformationStorage.terabytes, "TB", ["tb", "terabyte", "terabytes"])
        add(UnitInformationStorage.petabytes, "PB", ["pb", "petabyte", "petabytes"])
        add(UnitInformationStorage.kibibytes, "KiB", ["kib", "kibibyte", "kibibytes"])
        add(UnitInformationStorage.mebibytes, "MiB", ["mib", "mebibyte", "mebibytes"])
        add(UnitInformationStorage.gibibytes, "GiB", ["gib", "gibibyte", "gibibytes"])
        add(UnitInformationStorage.tebibytes, "TiB", ["tib", "tebibyte", "tebibytes"])
        add(UnitInformationStorage.megabits, "Mb", ["mbit", "mbits", "megabit", "megabits"])
        add(UnitInformationStorage.gigabits, "Gb", ["gbit", "gbits", "gigabit", "gigabits"])
        // Energy
        add(UnitEnergy.joules, "J", ["j", "joule", "joules"])
        add(UnitEnergy.kilojoules, "kJ", ["kj", "kilojoule", "kilojoules"])
        add(UnitEnergy.calories, "cal", ["cal", "calorie", "calories"])
        add(UnitEnergy.kilocalories, "kcal", ["kcal", "kilocalorie", "kilocalories"])
        add(UnitEnergy.kilowattHours, "kWh", ["kwh", "kilowatt hour", "kilowatt hours"])
        add(UnitEnergy(symbol: "Wh", converter: UnitConverterLinear(coefficient: 3600)), "Wh", ["wh", "watt hour", "watt hours"])
        // Power
        add(UnitPower.watts, "W", ["w", "watt", "watts"])
        add(UnitPower.kilowatts, "kW", ["kw", "kilowatt", "kilowatts"])
        add(UnitPower.megawatts, "MW", ["mw", "megawatt", "megawatts"])
        add(UnitPower.horsepower, "hp", ["hp", "horsepower"])
        // Pressure
        add(UnitPressure.bars, "bar", ["bar", "bars"])
        add(UnitPressure.millibars, "mbar", ["mbar", "millibar", "millibars"])
        add(UnitPressure.kilopascals, "kPa", ["kpa", "kilopascal", "kilopascals"])
        add(UnitPressure.hectopascals, "hPa", ["hpa", "hectopascal", "hectopascals"])
        add(UnitPressure.newtonsPerMetersSquared, "Pa", ["pa", "pascal", "pascals"])
        add(UnitPressure.poundsForcePerSquareInch, "psi", ["psi"])
        add(UnitPressure(symbol: "atm", converter: UnitConverterLinear(coefficient: 101_325)), "atm", ["atm", "atmosphere", "atmospheres"])
        add(UnitPressure.millimetersOfMercury, "mmHg", ["mmhg"])
        // Angle
        add(UnitAngle.degrees, "°", ["deg", "degree", "degrees", "°"])
        add(UnitAngle.radians, "rad", ["rad", "radian", "radians"])
        add(UnitAngle.revolutions, "rev", ["rev", "revolution", "revolutions", "turn", "turns"])
        // Frequency
        add(UnitFrequency.hertz, "Hz", ["hz", "hertz"])
        add(UnitFrequency.kilohertz, "kHz", ["khz", "kilohertz"])
        add(UnitFrequency.megahertz, "MHz", ["mhz", "megahertz"])
        add(UnitFrequency.gigahertz, "GHz", ["ghz", "gigahertz"])
        // Fuel
        add(UnitFuelEfficiency.litersPer100Kilometers, "L/100km", ["l/100km", "l/100 km"])
        add(UnitFuelEfficiency.milesPerGallon, "mpg", ["mpg"])
        return t
    }()

    static func lookup(_ name: String) -> Entry? {
        let key = name.trimmingCharacters(in: .whitespaces).lowercased()
        return table[key] ?? (key.hasSuffix(".") ? table[String(key.dropLast())] : nil)
    }

    static func sameDimension(_ a: Dimension, _ b: Dimension) -> Bool {
        type(of: a) == type(of: b)
    }

    static func convert(_ value: Double, from: Dimension, to: Dimension) -> Double {
        Measurement(value: value, unit: from).converted(to: to).value
    }

    /// The conversion shown when only a quantity is typed ("10 km").
    static let defaultTargets: [String: String] = [
        "km": "mi", "mi": "km", "m": "ft", "ft": "m", "cm": "in", "in": "cm", "mm": "in", "yd": "m",
        "kg": "lb", "lb": "kg", "g": "oz", "oz": "g", "st": "kg", "t": "lb",
        "°C": "°F", "°F": "°C", "K": "°C",
        "L": "gal", "gal": "L", "mL": "fl oz", "fl oz": "mL", "cup": "mL", "pt": "L", "qt": "L",
        "km/h": "mph", "mph": "km/h", "m/s": "km/h", "kn": "km/h",
        "m²": "ft²", "ft²": "m²", "ac": "ha", "ha": "ac", "km²": "mi²", "mi²": "km²",
        "kcal": "kJ", "kJ": "kcal", "kW": "hp", "hp": "kW", "bar": "psi", "psi": "bar",
        "L/100km": "mpg", "mpg": "L/100km",
        "GB": "GiB", "GiB": "GB", "TB": "TiB", "MB": "MiB",
    ]

    static func entry(forSymbol symbol: String) -> Entry? {
        table.values.first { $0.symbol == symbol }
    }
}
