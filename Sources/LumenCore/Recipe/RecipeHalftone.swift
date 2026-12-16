// RecipeHalftone.swift
// The creative halftone: a print screen laid over the formed picture.
//
// It lives in `look` beside the creative grain for the grain's reason: it is intent
// about a set of frames, not a fact about this one, so a saved look carries it.
// The renderer is `HalftoneScreen`; this file is only the wire form and the mapping
// from slider numbers to what they move.

import Foundation

/// A halftone screen over the formed picture.
///
/// What each control moves, stated once so the panel's help and the engine agree:
///
///   · **Amount** 0…100 is how much of the screened print replaces the picture. 0 is
///     off and the stage is skipped outright.
///   · **Mode** is Mono (one black screen off luminance) or CMYK (four screens at the
///     classic 15/75/0/45 degree angles, full grey-component replacement, so the cells
///     beat into rosettes the way a press sheet does).
///   · **Shape** is the dot: Round grows until neighbours merge and leaves shrinking
///     holes at the corners; Diamond closes to an exact checkerboard at 50%; Line is a
///     line screen.
///   · **Size** is the cell pitch as a fraction of the frame's long edge, geometric:
///     `(1/480)·20^(size/100)`, so 0 is 480 cells across, 50 about 107, 100 is 24.
///     Anchored to the frame, so a preview and a full-size export carry the same screen.
///   · **Angle** is the screen angle in degrees. In CMYK it turns all four screens
///     together, keeping their relative angles, so 45 is the press's own set.
///   · **Softness** blurs the dot's edge from crisp to a soft, out-of-register look,
///     up to a third of a cell.
///   · **Texture** is what makes it look printed rather than computed: ragged ink edges,
///     a little dot gain that varies cell to cell, mottled ink density and paper tooth.
///     0 is a mathematically clean screen.
///
/// Dot area is solved exactly per shape, so the screen averages back to the picture's
/// own brightness: what changes is structure, not tone.
///
/// Defaults are Amount 0 (off), so an untouched recipe is byte-identical to one written
/// before this struct existed and `normalized` keeps nil the only spelling of off.
public struct CreativeHalftone: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable, CaseIterable {
        case mono, cmyk
    }

    public enum Shape: String, Codable, Sendable, CaseIterable {
        case round, diamond, line
    }

    public var amount: Double      // 0…100, 0 = off
    public var mode: Mode
    public var shape: Shape
    public var size: Double        // 0…100 → 480…24 cells across the long edge
    public var angle: Double       // −90…90 degrees
    public var softness: Double    // 0…100
    public var texture: Double     // 0…100

    public static let angleDefault: Double = 45
    public static let sizeDefault: Double = 50
    public static let textureDefault: Double = 35

    public init(amount: Double = 0, mode: Mode = .mono, shape: Shape = .round,
                size: Double = CreativeHalftone.sizeDefault,
                angle: Double = CreativeHalftone.angleDefault,
                softness: Double = 0,
                texture: Double = CreativeHalftone.textureDefault) {
        self.amount = amount
        self.mode = mode
        self.shape = shape
        self.size = size
        self.angle = angle
        self.softness = softness
        self.texture = texture
    }

    /// True when the screen lays nothing down.
    public var isIdentity: Bool { !(amount > 0) }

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
        case amount, mode, shape, size, angle, softness, texture
    }

    /// Tolerant of a partial block: each absent key decodes to its default, and an
    /// unknown mode or shape name decodes to the default rather than failing the whole
    /// recipe.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.amount = try c.decodeIfPresent(Double.self, forKey: .amount) ?? 0
        let mode = try c.decodeIfPresent(String.self, forKey: .mode)
        self.mode = mode.flatMap(Mode.init(rawValue:)) ?? .mono
        let shape = try c.decodeIfPresent(String.self, forKey: .shape)
        self.shape = shape.flatMap(Shape.init(rawValue:)) ?? .round
        self.size = try c.decodeIfPresent(Double.self, forKey: .size)
            ?? CreativeHalftone.sizeDefault
        self.angle = try c.decodeIfPresent(Double.self, forKey: .angle)
            ?? CreativeHalftone.angleDefault
        self.softness = try c.decodeIfPresent(Double.self, forKey: .softness) ?? 0
        self.texture = try c.decodeIfPresent(Double.self, forKey: .texture)
            ?? CreativeHalftone.textureDefault
    }
}
