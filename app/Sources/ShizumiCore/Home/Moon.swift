import Foundation

/// The Moon as seen from Earth at an instant: how much of it is lit, whether it is growing, and, only
/// when the place is known, where it stands in the sky.
public struct MoonSky: Equatable, Sendable {
    /// 0 new, 1 full.
    public var illumination: Double
    /// Lit part growing (crescente) or shrinking (minguante). The same everywhere on Earth.
    public var isWaxing: Bool
    /// Degrees above the horizon and from north towards east, topocentric and without refraction.
    /// Nil when the place is unknown: then the scene shows a stylised phase and claims no position.
    public var altitude: Double?
    public var azimuth: Double?
    /// Latitude below zero turns the lit side around, as it is seen from the southern hemisphere.
    public var isSouthern: Bool?

    public var isPlaced: Bool { altitude != nil }

    /// Which limb is lit, looking at the Moon: a waxing Moon is lit on the right from the northern
    /// hemisphere and on the left from the southern. An unknown hemisphere uses the northern view.
    public var isLitOnRight: Bool { isWaxing != (isSouthern == true) }

    public init(
        illumination: Double, isWaxing: Bool, altitude: Double? = nil, azimuth: Double? = nil, isSouthern: Bool? = nil
    ) {
        self.illumination = illumination
        self.isWaxing = isWaxing
        self.altitude = altitude
        self.azimuth = azimuth
        self.isSouthern = isSouthern
    }
}

/// Low-precision lunar ephemeris: the main periodic terms of Meeus, *Astronomical Algorithms*, ch. 47,
/// and the Sun of ch. 25. Good to a few tenths of a degree. The tests check it against published phase times and the
/// geometry of a full Moon seen from both hemispheres.
public enum MoonEngine {
    public static func sky(at date: Date, latitude: Double? = nil, longitude: Double? = nil) -> MoonSky {
        let moon = geocentric(at: date)
        let sun = sunLongitude(at: date)
        // Elongation from the Sun gives the lit fraction (Meeus 48.2 to 48.4).
        let elongation = acos(cos(rad(moon.latitude)) * cos(rad(moon.longitude - sun.longitude)))
        let phaseAngle = atan2(
            sun.distance * sin(elongation), moon.distance - sun.distance * cos(elongation))
        let illumination = (1 + cos(phaseAngle)) / 2
        let isWaxing = normalized(moon.longitude - sun.longitude) < 180
        var sky = MoonSky(illumination: illumination, isWaxing: isWaxing)
        guard let latitude, let longitude, (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            return sky
        }
        let horizontal = horizontalPosition(moon, at: date, latitude: latitude, longitude: longitude)
        sky.altitude = horizontal.altitude
        sky.azimuth = horizontal.azimuth
        sky.isSouthern = latitude < 0
        return sky
    }

    struct Ecliptic {
        var longitude: Double
        var latitude: Double
        /// Kilometres.
        var distance: Double
    }

    static func julianCenturies(_ date: Date) -> Double {
        (julianDay(date) - 2_451_545.0) / 36525
    }

    static func julianDay(_ date: Date) -> Double {
        date.timeIntervalSince1970 / 86400 + 2_440_587.5
    }

    static func geocentric(at date: Date) -> Ecliptic {
        let t = julianCenturies(date)
        let meanLongitude = 218.3164477 + 481_267.88123421 * t
        let d = rad(297.8501921 + 445_267.1114034 * t)
        let m = rad(357.5291092 + 35999.0502909 * t)
        let mp = rad(134.9633964 + 477_198.8675055 * t)
        let f = rad(93.2720950 + 483_202.0175233 * t)
        let longitude =
            meanLongitude + 6.288774 * sin(mp) + 1.274027 * sin(2 * d - mp) + 0.658314 * sin(2 * d)
            + 0.213618 * sin(2 * mp) - 0.185116 * sin(m) - 0.114332 * sin(2 * f)
            + 0.058793 * sin(2 * d - 2 * mp) + 0.057066 * sin(2 * d - m - mp) + 0.053322 * sin(2 * d + mp)
            + 0.045758 * sin(2 * d - m) - 0.040923 * sin(m - mp) - 0.034720 * sin(d) - 0.030383 * sin(m + mp)
        let latitude =
            5.128122 * sin(f) + 0.280602 * sin(mp + f) + 0.277693 * sin(mp - f) + 0.173237 * sin(2 * d - f)
            + 0.055413 * sin(2 * d - mp + f) + 0.046271 * sin(2 * d - mp - f) + 0.032573 * sin(2 * d + f)
            + 0.017198 * sin(2 * mp + f)
        let distance =
            385_000.56 - 20905.355 * cos(mp) - 3699.111 * cos(2 * d - mp) - 2955.968 * cos(2 * d)
            - 569.925 * cos(2 * mp) + 48.888 * cos(m) - 3.149 * cos(2 * f) + 246.158 * cos(2 * d - 2 * mp)
            - 152.138 * cos(2 * d - m - mp) - 170.733 * cos(2 * d + mp) - 204.586 * cos(2 * d - m)
            - 129.620 * cos(m - mp) + 108.743 * cos(d) + 104.755 * cos(m + mp)
        return Ecliptic(longitude: normalized(longitude), latitude: latitude, distance: distance)
    }

    static func sunLongitude(at date: Date) -> Ecliptic {
        let t = julianCenturies(date)
        let mean = 280.46646 + 36000.76983 * t
        let anomaly = rad(357.52911 + 35999.05029 * t)
        let center = 1.914602 * sin(anomaly) + 0.019993 * sin(2 * anomaly)
        // Distance in kilometres from the eccentricity of Earth's orbit (Meeus 25.5), enough for the phase.
        let eccentricity = 0.016708634
        let trueAnomaly = anomaly + rad(center)
        let au = 1.000001018 * (1 - eccentricity * eccentricity) / (1 + eccentricity * cos(trueAnomaly))
        return Ecliptic(longitude: normalized(mean + center), latitude: 0, distance: au * 149_597_870.7)
    }

    static func horizontalPosition(_ moon: Ecliptic, at date: Date, latitude: Double, longitude: Double)
        -> (altitude: Double, azimuth: Double)
    {
        let t = julianCenturies(date)
        let obliquity = rad(23.439291 - 0.0130042 * t)
        let lambda = rad(moon.longitude)
        let beta = rad(moon.latitude)
        let rightAscension = atan2(
            sin(lambda) * cos(obliquity) - tan(beta) * sin(obliquity), cos(lambda))
        let declination = asin(sin(beta) * cos(obliquity) + cos(beta) * sin(obliquity) * sin(lambda))
        let days = julianDay(date) - 2_451_545.0
        let sidereal = normalized(280.46061837 + 360.98564736629 * days + 0.000387933 * t * t + longitude)
        let hourAngle = rad(sidereal) - rightAscension
        let phi = rad(latitude)
        let geocentricAltitude = asin(sin(phi) * sin(declination) + cos(phi) * cos(declination) * cos(hourAngle))
        // Seen from the surface, the Moon sits up to a degree lower than from the centre of the Earth.
        let parallax = asin(6378.14 / moon.distance)
        let altitude = geocentricAltitude - parallax * cos(geocentricAltitude)
        let azimuth = atan2(sin(hourAngle), cos(hourAngle) * sin(phi) - tan(declination) * cos(phi))
        return (deg(altitude), normalized(deg(azimuth) + 180))
    }

    static func rad(_ degrees: Double) -> Double { degrees * .pi / 180 }
    static func deg(_ radians: Double) -> Double { radians * 180 / .pi }

    static func normalized(_ degrees: Double) -> Double {
        let value = degrees.truncatingRemainder(dividingBy: 360)
        return value < 0 ? value + 360 : value
    }
}
