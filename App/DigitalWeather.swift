import AppKit
import SwiftUI

/// "Digital Weather": the load of the Mac told as weather in the menu bar icon, and as the states of an
/// abstract nebula (their names) in the popover.
/// CPU is the sun's heat, used memory the clouds, disk activity the rain and network traffic the wind.
/// A hot CPU together with heavy clouds or rain makes a storm.
enum WeatherCondition: Int, CaseIterable {
    case clear, partlyCloudy, cloudy, drizzle, rain, heavyRain, heat, storm

    var symbol: String {
        switch self {
        case .clear: "sun.max"
        case .partlyCloudy: "cloud.sun"
        case .cloudy: "cloud"
        case .drizzle: "cloud.drizzle"
        case .rain: "cloud.rain"
        case .heavyRain: "cloud.heavyrain"
        case .heat: "sun.max.trianglebadge.exclamationmark"
        case .storm: "cloud.bolt.rain"
        }
    }

    /// Symbol of the nebula state, for the popover. The menu bar icon keeps the weather `symbol`.
    var nebulaSymbol: String {
        switch self {
        case .clear: "moon.stars"
        case .partlyCloudy: "hurricane"
        case .cloudy: "aqi.medium"
        case .drizzle: "sparkle"
        case .rain: "sparkles"
        case .heavyRain: "burst"
        case .heat: "flame"
        case .storm: "rays"
        }
    }

    /// Colour of the nebula state, matching the nebula's own colours.
    var nebulaColor: Color {
        switch self {
        case .clear: Color(red: 0.3, green: 0.55, blue: 1)
        case .partlyCloudy: Color(red: 0.55, green: 0.4, blue: 1)
        case .cloudy: .purple
        case .drizzle, .rain, .heavyRain: Color(red: 0.4, green: 0.75, blue: 1)
        case .heat: .orange
        case .storm: Color(red: 1, green: 0.35, blue: 0.15)
        }
    }

    var title: String {
        switch self {
        case .clear: String(localized: "Tichá mlhovina")
        case .partlyCloudy: String(localized: "Mírný vír")
        case .cloudy: String(localized: "Hustá mlhovina")
        case .drizzle: String(localized: "Jiskření")
        case .rain: String(localized: "Sprška jisker")
        case .heavyRain: String(localized: "Jiskrová bouře")
        case .heat: String(localized: "Žhnoucí jádro")
        case .storm: String(localized: "Supernova")
        }
    }

    var summary: String {
        switch self {
        case .clear: String(localized: "Mac odpočívá.")
        case .partlyCloudy: String(localized: "Mírná zátěž.")
        case .cloudy: String(localized: "Paměť je hodně zaplněná.")
        case .drizzle: String(localized: "Disk trochu pracuje.")
        case .rain: String(localized: "Disk čte nebo zapisuje.")
        case .heavyRain: String(localized: "Disk jede naplno.")
        case .heat: String(localized: "Procesor je vytížený.")
        case .storm: String(localized: "Procesor je vytížený a k tomu paměť nebo disk.")
        }
    }
}

/// One reading of the weather, smoothed over the last few seconds so the icon doesn't flicker.
struct WeatherReading: Equatable {
    /// Sun's heat: total CPU 0...1.
    var heat: Double = 0
    /// Clouds 0...1: used memory above 65 % of RAM (macOS keeps memory well used, so below that the sky
    /// stays clear), more under memory pressure or with swap.
    var clouds: Double = 0
    /// Rain 0...1: disk throughput on a log scale, 500 MB/s and more is a downpour.
    var rain: Double = 0
    /// Wind 0...1: network throughput on a log scale, 100 MB/s and more is a gale.
    var wind: Double = 0

    var cpu: Double = 0
    var memUsed: UInt64 = 0
    var memTotal: UInt64 = 0
    var memPressure = 1
    var swapUsed: UInt64 = 0
    var diskRate: Double = 0
    var netRate: Double = 0
    var cpuTemp: Double?

    /// How many seconds of samples one reading averages.
    static let window: TimeInterval = 6

    init() {}

    init(history: [MetricsSnapshot], current: MetricsSnapshot) {
        let cutoff = current.date.addingTimeInterval(-Self.window)
        var recent = history.filter { $0.date > cutoff }
        if recent.isEmpty { recent = [current] }
        func avg(_ f: (MetricsSnapshot) -> Double) -> Double { recent.reduce(0) { $0 + f($1) } / Double(recent.count) }

        cpu = avg(\.cpu)
        diskRate = avg { $0.diskRead + $0.diskWrite }
        netRate = avg { $0.netIn + $0.netOut }
        memUsed = current.memUsed
        memTotal = current.memTotal
        memPressure = current.memPressure ?? 1
        swapUsed = current.swapUsed
        cpuTemp = current.cpuTemp

        heat = min(max(cpu, 0), 1)
        let memFraction = memTotal > 0 ? Double(memUsed) / Double(memTotal) : 0
        var c = min(max((memFraction - 0.65) / 0.33, 0), 1)
        if memPressure >= 4 { c = 1 } else if memPressure >= 2 { c = max(c, 0.75) }
        if swapUsed > 1 << 30 { c = max(c, 0.5) }
        clouds = c
        rain = Self.logScale(diskRate, full: 500_000_000)
        wind = Self.logScale(netRate, full: 100_000_000)
    }

    /// 0 at 100 KB/s and less, 1 at `full`, logarithmic in between.
    private static func logScale(_ rate: Double, full: Double) -> Double {
        let low = 100_000.0
        guard rate > low else { return 0 }
        return min(log10(rate / low) / log10(full / low), 1)
    }

    var condition: WeatherCondition {
        if heat >= 0.85 && (rain >= 0.45 || clouds >= 0.6) { return .storm }
        if heat >= 0.85 { return .heat }
        if rain >= 0.8 { return .heavyRain }   // ~100 MB/s
        if rain >= 0.55 { return .rain }       // ~10 MB/s
        if rain >= 0.3 { return .drizzle }     // ~1 MB/s
        if clouds >= 0.6 { return .cloudy }
        if clouds >= 0.25 || heat >= 0.4 { return .partlyCloudy }
        return .clear
    }

    /// The number next to the icon: CPU temperature where the Mac reports it, otherwise CPU load.
    var label: String {
        cpuTemp.map { "\(Int($0.rounded()))°" } ?? Fmt.percent(cpu)
    }
}

/// Whether the weather has its own status bar item (off by default).
enum WeatherItem {
    static let key = "menuBarWeather"
}

extension StatusImage {
    /// Weather symbol with the CPU temperature (or load) after it. A template image, like the other items.
    static func weather(_ r: WeatherReading) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        let symbol = NSImage(systemSymbolName: r.condition.symbol, accessibilityDescription: r.condition.title)?
            .withSymbolConfiguration(config) ?? NSImage()
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        // Fixed width for the text, so the item doesn't move as the value changes.
        let textWidth = ceil(NSAttributedString(string: r.cpuTemp == nil ? "100%" : "100°", attributes: attrs).size().width)
        // Symbols differ in width (sun vs. cloud with a bolt): reserve the widest.
        let symbolWidth: CGFloat = 22
        let gap: CGFloat = 3
        let size = NSSize(width: symbolWidth + gap + textWidth, height: height)
        let img = NSImage(size: size, flipped: false) { _ in
            let s = symbol.size
            symbol.draw(in: NSRect(x: (symbolWidth - s.width) / 2, y: ((height - s.height) / 2).rounded(), width: s.width, height: s.height))
            let text = NSAttributedString(string: r.label, attributes: attrs)
            let baseline = ((height - font.capHeight) / 2).rounded()
            text.draw(at: NSPoint(x: symbolWidth + gap + textWidth - text.size().width, y: baseline + font.descender))
            return true
        }
        img.isTemplate = true
        return img
    }
}
