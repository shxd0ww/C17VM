import Foundation

/// The virtual phone's panel. The numbers describe the OPPO Find X9 panel as
/// measured: 19.8:9, active area 71.68 mm x 157.7 mm.
struct DisplayProfile: Codable {
    let name: String
    let widthPixels: Int
    let heightPixels: Int
    let densityDPI: Int
    let activeWidthMM: Double
    let activeHeightMM: Double

    var aspectRatio: Double { Double(widthPixels) / Double(heightPixels) }
    var aspectLabel: String { String(format: "1:%.3f", 1 / aspectRatio) }
    var diagonalMM: Double { (activeWidthMM * activeWidthMM + activeHeightMM * activeHeightMM).squareRoot() }
    var diagonalInches: Double { diagonalMM / 25.4 }
    /// Pixels per inch implied by the active area, to sanity-check the density.
    var derivedDPI: Double { Double(widthPixels) / (activeWidthMM / 25.4) }
    var mmPerPixel: Double { activeWidthMM / Double(widthPixels) }
}

enum PhoneProfiles {
    /// 1256 x 2760 at 445 dpi. 1256/2760 = 0.4551, and 71.68/157.7 = 0.4546,
    /// so the pixel grid and the active area describe the same shape.
    static let findX9 = DisplayProfile(
        name: "OPPO Find X9",
        widthPixels: 1256,
        heightPixels: 2760,
        densityDPI: 445,
        activeWidthMM: 71.68,
        activeHeightMM: 157.7
    )

    static var current: DisplayProfile { findX9 }
}
