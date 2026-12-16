// RecipeHalftone.swift
// The creative halftone: the picture re-drawn as a print, in ink dots on paper.
//
// It lives in `look` beside the creative grain for the grain's reason: it is intent
// about a set of frames, not a fact about this one, so a saved look carries it.
// The renderer is `HalftoneScreen`; this file is only the wire form and the mapping
// from slider numbers to what they move.

import Foundation

/// A halftone print of the formed picture.
///
/// Switched ON, the picture IS the print: two colours in Mono — one ink, one paper —
/// and nothing of the photograph shows through except what the dots draw. The first
/// version blended the print over the photograph through Amount, and every setting
/// short of 100 read as a texture laid over a colour picture, which is not a halftone.
///
///   · **enabled** is the switch. Off renders nothing and costs nothing.
///   · **Mix** 0…100 (`mix` on the wire) fades the print back toward the photograph.
///     Defaults to 100, where it is a print and nothing else. No panel draws it: it is
///     what a Look applied at part strength fades, and a slider for it invited exactly
///     the photograph-with-a-texture look the switch exists to end.
///   · **Mode**: Mono (one ink on one paper) or CMYK (four process inks on the paper,
///     at the press's 15/75/0/45 angles, so the cells form rosettes).
///   · **Ink** and **Paper** are the two colours of a Mono print; CMYK uses the paper.
///     Any pair works, light ink on dark paper included: the dot area is solved
///     between the two, so the darkest tone lands on whichever is darker.
///   · **Shape**: Round, Diamond (a checkerboard at 50%), Line.
///   · **Size** is the cell pitch as a fraction of the frame's long edge, geometric:
///     `(1/480)·20^(size/100)`, so 0 is 480 cells across, 50 about 107, 100 is 24.
///     Anchored to the frame, so a preview and a full-size export carry the same print.
///   · **Angle** in degrees. In CMYK it turns all four screens together.
///   · **Contrast** −100…100 is an S-curve on the tone the dots are cut from, about
///     mid-grey. A halftone has two colours to describe a face with; contrast is how
///     the features survive the trip.
///   · **Softness** blurs the dot's edge, up to a third of a cell.
///   · **Texture**: ragged ink edges, dot gain that varies cell to cell, slightly
///     mottled ink and paper tooth. 0 is a mathematically clean screen.
///
/// Dot area follows PERCEIVED lightness, not linear light: a dot covering half its cell
/// draws a mid-grey, which is how a reader judges a print whose dots they can see.
/// Linear light is physically exact and clogs every midtone into a dense mesh.
public struct CreativeHalftone: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable, CaseIterable {
        case mono, cmyk
    }

    public enum Shape: String, Codable, Sendable, CaseIterable {
        case round, diamond, line
    }

    /// The ink of a Mono print. Colours are sRGB-encoded, the way a swatch is named.
    public enum Ink: String, Codable, Sendable, CaseIterable {
        case black, blue, red, green, pink, sepia, white

        public var name: String {
            switch self {
            case .black: return "Black"
            case .blue: return "Riso Blue"
            case .red: return "Riso Red"
            case .green: return "Riso Green"
            case .pink: return "Fluoro Pink"
            case .sepia: return "Sepia"
            case .white: return "White"
            }
        }

        public var colour: RGB {
            switch self {
            case .black: return RGB(0.07, 0.07, 0.08)
            case .blue: return RGB(0.0, 0.47, 0.75)
            case .red: return RGB(0.95, 0.31, 0.38)
            case .green: return RGB(0.0, 0.66, 0.36)
            case .pink: return RGB(1.0, 0.28, 0.69)
            case .sepia: return RGB(0.36, 0.23, 0.13)
            case .white: return RGB(0.97, 0.96, 0.94)
            }
        }
    }

    /// The paper, sRGB-encoded.
    public enum Paper: String, Codable, Sendable, CaseIterable {
        case white, newsprint, cream, kraft, black

        public var name: String {
            switch self {
            case .white: return "White"
            case .newsprint: return "Newsprint"
            case .cream: return "Cream"
            case .kraft: return "Kraft"
            case .black: return "Black"
            }
        }

        public var colour: RGB {
            switch self {
            case .white: return RGB(0.98, 0.98, 0.97)
            case .newsprint: return RGB(0.90, 0.87, 0.79)
            case .cream: return RGB(0.96, 0.92, 0.82)
            case .kraft: return RGB(0.76, 0.62, 0.45)
            case .black: return RGB(0.07, 0.07, 0.08)
            }
        }
    }

    public var enabled: Bool
    public var amount: Double      // Mix, 0…100
    public var mode: Mode
    public var ink: Ink
    public var paper: Paper
    public var shape: Shape
    public var size: Double        // 0…100 → 480…24 cells across the long edge
    public var angle: Double       // −90…90 degrees
    public var contrast: Double    // −100…100
    public var softness: Double    // 0…100
    public var texture: Double     // 0…100

    public static let amountDefault: Double = 100
    public static let angleDefault: Double = 45
    public static let sizeDefault: Double = 50
    public static let contrastDefault: Double = 20
    public static let textureDefault: Double = 25

    public init(enabled: Bool = false,
                amount: Double = CreativeHalftone.amountDefault,
                mode: Mode = .mono, ink: Ink = .black, paper: Paper = .white,
                shape: Shape = .round,
                size: Double = CreativeHalftone.sizeDefault,
                angle: Double = CreativeHalftone.angleDefault,
                contrast: Double = CreativeHalftone.contrastDefault,
                softness: Double = 0,
                texture: Double = CreativeHalftone.textureDefault) {
        self.enabled = enabled
        self.amount = amount
        self.mode = mode
        self.ink = ink
        self.paper = paper
        self.shape = shape
        self.size = size
        self.angle = angle
        self.contrast = contrast
        self.softness = softness
        self.texture = texture
    }

    /// True when nothing is printed.
    public var isIdentity: Bool { !enabled || !(amount > 0) }

    /// The cell pitch as a fraction of the frame's long edge.
    public var cellFraction: Double {
        let s = Num.clamp(size, 0, 100) / 100
        return (1.0 / 480.0) * pow(20.0, s)
    }

    /// The slot after an edit: nil whenever the value is back at its defaults, for the
    /// reason `CreativeGrain.normalized` gives — one spelling of off, one fingerprint.
    public static func normalized(_ halftone: CreativeHalftone?) -> CreativeHalftone? {
        guard let halftone, halftone != CreativeHalftone() else { return nil }
        return halftone
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, amount = "mix", mode, ink, paper, shape, size, angle, contrast,
             softness, texture
    }

    /// The first version's key: an Amount that was both the switch and the blend.
    private enum LegacyKeys: String, CodingKey { case amount }

    /// Tolerant of a partial block: each absent key decodes to its default, and an
    /// unknown name decodes to the default rather than failing the whole recipe.
    ///
    /// A block written before the switch had one key, `amount`, that was both: above 0
    /// WAS on, and it blended the print over the photograph. A legacy `amount` reads
    /// only as the switch — and only when there is no `enabled` key — and the block
    /// comes in as a full print. Carrying its blend across as the Mix brought back the
    /// exact look the switch was made to end: a photograph with a texture on it. A
    /// current block never writes `amount`, so dropping `enabled` from one reads as
    /// off, the memberwise default, like every other key.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            .decodeIfPresent(Double.self, forKey: .amount)
        self.amount = try c.decodeIfPresent(Double.self, forKey: .amount)
            ?? CreativeHalftone.amountDefault
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled)
            ?? ((legacy ?? 0) > 0)
        self.mode = (try c.decodeIfPresent(String.self, forKey: .mode))
            .flatMap(Mode.init(rawValue:)) ?? .mono
        self.ink = (try c.decodeIfPresent(String.self, forKey: .ink))
            .flatMap(Ink.init(rawValue:)) ?? .black
        self.paper = (try c.decodeIfPresent(String.self, forKey: .paper))
            .flatMap(Paper.init(rawValue:)) ?? .white
        self.shape = (try c.decodeIfPresent(String.self, forKey: .shape))
            .flatMap(Shape.init(rawValue:)) ?? .round
        self.size = try c.decodeIfPresent(Double.self, forKey: .size)
            ?? CreativeHalftone.sizeDefault
        self.angle = try c.decodeIfPresent(Double.self, forKey: .angle)
            ?? CreativeHalftone.angleDefault
        self.contrast = try c.decodeIfPresent(Double.self, forKey: .contrast)
            ?? CreativeHalftone.contrastDefault
        self.softness = try c.decodeIfPresent(Double.self, forKey: .softness) ?? 0
        self.texture = try c.decodeIfPresent(Double.self, forKey: .texture)
            ?? CreativeHalftone.textureDefault
    }
}
