import Foundation

/// Vehicle identification number decoding for VW group cars.
public struct VINInfo: Hashable, Sendable {
    public var vin: String
    public var isValidFormat: Bool
    public var manufacturer: String?
    public var brand: VAGBrand?
    /// VW group model code from positions 7–8 (e.g. `AU` = Golf 7).
    public var modelCode: String
    public var modelName: String?
    public var modelYear: Int?
    public var plantCode: String
    public var serial: String
    public var platform: VehiclePlatform

    public var title: String {
        [modelYear.map(String.init), brand?.displayName, modelName].compactMap { $0 }.joined(separator: " ")
    }
}

public enum VAGBrand: String, Codable, Hashable, Sendable, CaseIterable {
    case volkswagen, volkswagenCommercial, audi, skoda, seat, cupra, porsche, bentley, lamborghini

    public var displayName: String {
        switch self {
        case .volkswagen: return "Volkswagen"
        case .volkswagenCommercial: return "Volkswagen Commercial"
        case .audi: return "Audi"
        case .skoda: return "Škoda"
        case .seat: return "SEAT"
        case .cupra: return "CUPRA"
        case .porsche: return "Porsche"
        case .bentley: return "Bentley"
        case .lamborghini: return "Lamborghini"
        }
    }
}

/// Electrical platform: decides which diagnostic protocol the car mostly speaks.
public enum VehiclePlatform: String, Codable, Hashable, Sendable {
    /// PQ24/25/35/46 etc. — KWP2000 over TP2.0 (some UDS units on late models).
    case pq
    /// MQB, MLB, MSB, MEB — UDS over ISO-TP.
    case mqb
    case unknown

    public var displayName: String {
        switch self {
        case .pq: return "PQ (KWP2000 / TP2.0)"
        case .mqb: return "MQB / MLB / MEB (UDS)"
        case .unknown: return "Unknown"
        }
    }
}

public enum VINDecoder {
    static let wmi: [String: (String, VAGBrand)] = [
        "WVW": ("Volkswagen AG (passenger cars)", .volkswagen),
        "WV1": ("Volkswagen Commercial Vehicles", .volkswagenCommercial),
        "WV2": ("Volkswagen Commercial Vehicles (bus)", .volkswagenCommercial),
        "WV3": ("Volkswagen Commercial Vehicles (truck)", .volkswagenCommercial),
        "WVG": ("Volkswagen AG (SUV / MPV)", .volkswagen),
        "1VW": ("Volkswagen USA", .volkswagen),
        "3VW": ("Volkswagen de México", .volkswagen),
        "3VV": ("Volkswagen de México (SUV)", .volkswagen),
        "1V2": ("Volkswagen USA (SUV)", .volkswagen),
        "9BW": ("Volkswagen do Brasil", .volkswagen),
        "8AW": ("Volkswagen Argentina", .volkswagen),
        "AAV": ("Volkswagen South Africa", .volkswagen),
        "LSV": ("SAIC Volkswagen", .volkswagen),
        "LFV": ("FAW-Volkswagen", .volkswagen),
        "VWV": ("Volkswagen Navarra", .volkswagen),
        "WAU": ("Audi AG", .audi),
        "WA1": ("Audi AG (SUV)", .audi),
        "TRU": ("Audi Hungaria", .audi),
        "WUA": ("Audi Sport GmbH", .audi),
        "LFA": ("FAW-Audi", .audi),
        "TMB": ("Škoda Auto", .skoda),
        "TMP": ("Škoda Auto", .skoda),
        "VSS": ("SEAT S.A.", .seat),
        "VSZ": ("SEAT S.A. (CUPRA)", .cupra),
        "WP0": ("Porsche AG", .porsche),
        "WP1": ("Porsche AG (SUV)", .porsche),
        "SCB": ("Bentley Motors", .bentley),
        "ZHW": ("Automobili Lamborghini", .lamborghini),
    ]

    /// VW group model codes (VIN positions 7–8).
    static let models: [String: (String, VehiclePlatform)] = [
        "1K": ("Golf 5 / Jetta 5", .pq), "5K": ("Golf 6", .pq), "1T": ("Touran 1", .pq), "5M": ("Golf Plus", .pq),
        "AU": ("Golf 7", .mqb), "5G": ("Golf 7", .mqb), "BA": ("Golf 7", .mqb), "BV": ("Golf 7 Variant", .mqb),
        "CD": ("Golf 8", .mqb), "CG": ("Golf 8 Variant", .mqb), "3C": ("Passat B6 / B7", .pq), "36": ("Passat B7 (US)", .pq),
        "3G": ("Passat B8", .mqb), "CB": ("Passat B9", .mqb), "6R": ("Polo 5", .pq), "6C": ("Polo 5 facelift", .pq),
        "AW": ("Polo 6", .mqb), "5N": ("Tiguan 1", .pq), "AD": ("Tiguan 2", .mqb), "BW": ("Tiguan Allspace", .mqb),
        "CT": ("Tiguan 3", .mqb), "1C": ("Touran 2", .mqb), "5T": ("Touran 2", .mqb), "7N": ("Sharan 2", .pq),
        "7P": ("Touareg 2", .pq), "CR": ("Touareg 3", .mqb), "13": ("Scirocco 3", .pq), "16": ("Jetta 6", .pq),
        "17": ("Jetta 7", .mqb), "BU": ("Jetta 7", .mqb), "A1": ("T-Roc", .mqb), "D1": ("T-Roc", .mqb), "C1": ("T-Cross", .mqb),
        "CA": ("Atlas / Teramont", .mqb), "CP": ("Atlas Cross Sport", .mqb), "E1": ("ID.3", .mqb), "E2": ("ID.4 / ID.5", .mqb),
        "EB": ("ID. Buzz", .mqb), "SH": ("Arteon", .mqb), "3H": ("Arteon", .mqb), "7H": ("Transporter T5", .pq),
        "7E": ("Transporter T5", .pq), "SG": ("Multivan T7", .mqb), "2K": ("Caddy 3", .pq), "SB": ("Caddy 5", .mqb),
        "2H": ("Amarok 1", .pq), "8P": ("A3 8P", .pq), "8V": ("A3 8V", .mqb), "8Y": ("A3 8Y", .mqb), "8X": ("A1 8X", .pq),
        "GB": ("A1 GB", .mqb), "8K": ("A4 B8", .pq), "8W": ("A4 B9", .mqb), "8T": ("A5 8T", .pq), "F5": ("A5 F5", .mqb),
        "4G": ("A6 / A7 C7", .mqb), "4K": ("A6 / A7 C8", .mqb), "4H": ("A8 D4", .mqb), "4N": ("A8 D5", .mqb),
        "8U": ("Q3 8U", .pq), "F3": ("Q3 F3", .mqb), "8R": ("Q5 8R", .pq), "FY": ("Q5 FY", .mqb), "4L": ("Q7 4L", .pq),
        "4M": ("Q7 / Q8 4M", .mqb), "8S": ("TT 8S", .mqb), "8J": ("TT 8J", .pq), "GE": ("e-tron", .mqb), "FZ": ("Q4 e-tron", .mqb),
        "1Z": ("Octavia 2", .pq), "5E": ("Octavia 3", .mqb), "NX": ("Octavia 4", .mqb), "3T": ("Superb 2", .pq),
        "3V": ("Superb 3", .mqb), "NS": ("Kodiaq", .mqb), "NU": ("Karoq", .mqb), "5J": ("Fabia 2 / Roomster", .pq),
        "NJ": ("Fabia 3", .pq), "PJ": ("Fabia 4", .mqb), "KJ": ("Kamiq / Scala", .mqb), "NW": ("Scala", .mqb),
        "NH": ("Rapid", .pq), "5L": ("Yeti", .pq), "NY": ("Enyaq", .mqb), "1P": ("Leon 2", .pq), "5F": ("Leon 3 / Ibiza", .mqb),
        "KL": ("Leon 4", .mqb), "6J": ("Ibiza 4", .pq), "6F": ("Ibiza 5 / Arona", .mqb), "KH": ("Ateca / Tarraco", .mqb),
        "5P": ("Altea / Toledo 3", .pq), "KM": ("Formentor", .mqb),
    ]

    static let yearLetters: [Character: Int] = [
        "A": 2010, "B": 2011, "C": 2012, "D": 2013, "E": 2014, "F": 2015, "G": 2016, "H": 2017, "J": 2018, "K": 2019,
        "L": 2020, "M": 2021, "N": 2022, "P": 2023, "R": 2024, "S": 2025, "T": 2026, "V": 2027, "W": 2028, "X": 2029,
        "Y": 2000, "1": 2001, "2": 2002, "3": 2003, "4": 2004, "5": 2005, "6": 2006, "7": 2007, "8": 2008, "9": 2009,
    ]

    public static func isPlausible(_ vin: String) -> Bool {
        let v = vin.uppercased()
        guard v.count == 17 else { return false }
        return v.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) && !"IOQ".contains($0) }
    }

    public static func decode(_ raw: String, referenceYear: Int? = nil) -> VINInfo {
        let vin = raw.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let chars = Array(vin)
        func slice(_ from: Int, _ to: Int) -> String {
            guard chars.count >= to else { return "" }
            return String(chars[from..<to])
        }
        let wmiCode = slice(0, 3)
        let (manufacturer, brand) = wmi[wmiCode].map { ($0.0 as String?, $0.1 as VAGBrand?) } ?? (nil, nil)
        let modelCode = slice(6, 8)
        let model = models[modelCode]
        var year: Int?
        if chars.count >= 10, let y = yearLetters[chars[9]] {
            year = y
            let now = referenceYear ?? Calendar(identifier: .gregorian).component(.year, from: Date())
            while let current = year, current + 30 <= now + 1 { year = current + 30 }
        }
        var platform = model?.1 ?? .unknown
        if platform == .unknown, let year {
            platform = year >= 2015 ? .mqb : (year <= 2008 ? .pq : .unknown)
        }
        return VINInfo(
            vin: vin,
            isValidFormat: isPlausible(vin),
            manufacturer: manufacturer,
            brand: brand,
            modelCode: modelCode,
            modelName: model?.0,
            modelYear: year,
            plantCode: slice(10, 11),
            serial: slice(11, 17),
            platform: platform)
    }
}
