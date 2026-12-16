// HalftoneScreenTests.swift
// The creative halftone on the LumenCore side: wire format, the two-colour print, the
// perceptual tone contract, any ink on any paper, CMYK separation, clean paper and
// solid ink under full texture, the small-cell fade, and the plan's off switch.

import XCTest
@testable import LumenCore

final class HalftoneScreenTests: XCTestCase {

    /// A print that is on, with everything else at its defaults unless stated.
    private func on(mode: CreativeHalftone.Mode = .mono,
                    ink: CreativeHalftone.Ink = .black,
                    paper: CreativeHalftone.Paper = .white,
                    shape: CreativeHalftone.Shape = .round,
                    amount: Double = 100, size: Double = CreativeHalftone.sizeDefault,
                    angle: Double = 45, contrast: Double = 0, softness: Double = 0,
                    texture: Double = 0) -> CreativeHalftone {
        CreativeHalftone(enabled: true, amount: amount, mode: mode, ink: ink, paper: paper,
                         shape: shape, size: size, angle: angle, contrast: contrast,
                         softness: softness, texture: texture)
    }

    private func screen(_ h: CreativeHalftone, white: Double = 1) -> HalftoneScreen {
        guard let s = HalftoneScreen(h, white: white) else {
            XCTFail("expected a live screen")
            fatalError()
        }
        return s
    }

    private func luminance(_ c: RGB) -> Double {
        HalftoneScreen.dot(c, HalftoneScreen.displayLumaWeights)
    }

    /// Mean of the screen over a flat patch spanning many cells.
    private func mean(_ s: HalftoneScreen, _ c: RGB, cell: Double = 24,
                      span: Int = 480) -> RGB {
        var sum = RGB.zero
        for y in 0..<span {
            for x in 0..<span {
                sum = sum + s.apply(c, x: Double(x) + 0.5, y: Double(y) + 0.5, cell: cell)
            }
        }
        let n = Double(span * span)
        return RGB(sum.r / n, sum.g / n, sum.b / n)
    }

    // MARK: Wire format

    func testDefaultLookHasNoHalftoneKey() throws {
        let text = String(decoding: try JSONEncoder().encode(Look()), as: UTF8.self)
        XCTAssertFalse(text.contains("halftone"))
        XCTAssertNil(CreativeHalftone.normalized(CreativeHalftone()))
        XCTAssertNotNil(CreativeHalftone.normalized(on()))
    }

    /// The first version had no switch: Amount above zero was on.
    func testABlockWrittenBeforeTheSwitchComesInAsAFullPrint() throws {
        let old = #"{"amount":60,"mode":"cmyk","shape":"sparkle"}"#
        let h = try JSONDecoder().decode(CreativeHalftone.self, from: Data(old.utf8))
        XCTAssertTrue(h.enabled, "a legacy Amount above 0 was on")
        XCTAssertEqual(h.amount, CreativeHalftone.amountDefault,
                       "the old blend is not carried over: that was the texture-on-a-photo look")
        XCTAssertEqual(h.mode, .cmyk)
        XCTAssertEqual(h.shape, .round, "an unknown shape falls back rather than failing")
        XCTAssertEqual(h.ink, .black)
        XCTAssertEqual(h.paper, .white)

        let off = #"{"size":90}"#
        let h2 = try JSONDecoder().decode(CreativeHalftone.self, from: Data(off.utf8))
        XCTAssertFalse(h2.enabled)
        XCTAssertEqual(h2.amount, CreativeHalftone.amountDefault)

        let written = String(decoding: try JSONEncoder().encode(h), as: UTF8.self)
        XCTAssertTrue(written.contains(#""mix":100"#), written)
        XCTAssertFalse(written.contains(#""amount""#), "the legacy key is read, never written")
    }

    func testLookRoundTripsTheHalftone() throws {
        var look = Look()
        look.halftone = on(mode: .cmyk, ink: .blue, paper: .kraft, shape: .diamond,
                           amount: 80, size: 30, angle: 15, contrast: -40, softness: 20,
                           texture: 70)
        let back = try JSONDecoder().decode(Look.self, from: JSONEncoder().encode(look))
        XCTAssertEqual(back.halftone, look.halftone)
    }

    func testOffIsOffEverywhere() {
        var recipe = Recipe()
        recipe.look.halftone = CreativeHalftone(enabled: false, size: 90)
        XCTAssertNil(HalftoneScreen(recipe.look.halftone, white: 1))
        XCTAssertNil(recipe.renderIdentity.look.halftone)
        recipe.look.halftone = on(amount: 0)
        XCTAssertNil(HalftoneScreen(recipe.look.halftone, white: 1))
        XCTAssertNil(recipe.renderIdentity.look.halftone)
    }

    func testSizeMapsGeometrically() {
        XCTAssertEqual(CreativeHalftone(size: 0).cellFraction, 1.0 / 480, accuracy: 1e-12)
        XCTAssertEqual(CreativeHalftone(size: 100).cellFraction, 1.0 / 24, accuracy: 1e-12)
    }

    /// Applying a look carries its print whole: the switch, the inks, the paper.
    func testALookCarriesTheSwitchAndTheInks() {
        var carried = Look()
        carried.halftone = on(ink: .red, paper: .cream, amount: 100)
        let partWay = LookSubset.blended(from: Look(), toward: carried, amount: 40)
        XCTAssertEqual(partWay.halftone?.enabled, true)
        XCTAssertEqual(partWay.halftone?.ink, .red)
        XCTAssertEqual(partWay.halftone?.paper, .cream)
        XCTAssertEqual(partWay.halftone?.amount ?? 0, 40, accuracy: 1e-9,
                       "a look part-way is part of a print, through Mix")
    }

    // MARK: Geometry

    func testRoundRadiusCoversExactlyTheAskedArea() {
        for a in stride(from: 0.80, through: 0.99, by: 0.01) {
            let r = HalftoneScreen.roundRadius(a)
            let c = acos(0.5 / r)
            let area = Double.pi * r * r - 4 * (r * r * c - 0.5 * (r * r - 0.25).squareRoot())
            XCTAssertEqual(area, a, accuracy: 2e-3, "a = \(a)")
        }
    }

    // MARK: The print

    /// On, at full Mix, the picture IS the print: every pixel is ink or paper, and
    /// only the anti-aliased rim of a dot sits between them. The first version blended
    /// over the photograph and read as a texture on a colour picture.
    func testMonoIsTwoColoursAndNothingOfThePhotograph() {
        let s = screen(on(ink: .blue, paper: .cream))
        let ink = s.inkWorking, paper = s.paperWorking
        var pure = 0, total = 0
        let photo = RGB(0.6, 0.25, 0.1)
        for y in 0..<240 {
            for x in 0..<240 {
                let c = RGB(photo.r * Double(x) / 240, photo.g, photo.b * Double(y) / 240)
                let v = s.apply(c, x: Double(x) + 0.5, y: Double(y) + 0.5, cell: 24)
                total += 1
                if v.maxAbsDifference(ink) < 0.01 || v.maxAbsDifference(paper) < 0.01 {
                    pure += 1
                } else {
                    // An edge pixel is a mix of the two colours and nothing else.
                    let t = (v.g - paper.g) / (ink.g - paper.g)
                    let expected = RGB(paper.r + (ink.r - paper.r) * t,
                                       paper.g + (ink.g - paper.g) * t,
                                       paper.b + (ink.b - paper.b) * t)
                    XCTAssertLessThan(v.maxAbsDifference(expected), 1e-6)
                }
            }
        }
        XCTAssertGreaterThan(Double(pure) / Double(total), 0.8)
    }

    /// Dot area follows perceived lightness: an 18% grey — mid-grey to the eye — is
    /// cut at about half coverage, not the 82% linear light would ask for.
    func testDotAreaFollowsPerceivedLightness() {
        let s = screen(on())
        let mid = s.monoCoverage(HalftoneScreen.encode(0.18))
        XCTAssertEqual(mid, 0.55, accuracy: 0.05)
        for level in [0.03, 0.18, 0.45, 0.8] {
            let a = s.monoCoverage(HalftoneScreen.encode(level))
            let expected = luminance(s.paperWorking) * (1 - a) + luminance(s.inkWorking) * a
            XCTAssertEqual(luminance(mean(s, RGB(gray: level))), expected, accuracy: 0.012,
                           "level \(level)")
        }
    }

    /// The darker of ink and paper takes the shadows, whichever it is.
    func testLightInkOnDarkPaperPrintsTheHighlights() {
        let s = screen(on(ink: .white, paper: .black))
        XCTAssertGreaterThan(s.monoCoverage(0.9), s.monoCoverage(0.1))
        XCTAssertLessThan(luminance(s.apply(RGB.zero, x: 12.5, y: 12.5, cell: 24)), 0.02)
        // The brightest highlight is the maximum dot of white ink, a little paper left.
        let top = HalftoneScreen.maxDotArea
        XCTAssertEqual(luminance(mean(s, RGB.one)),
                       luminance(s.paperWorking) * (1 - top) + luminance(s.inkWorking) * top,
                       accuracy: 0.012)
        XCTAssertGreaterThan(luminance(mean(s, RGB.one)), 0.75)
    }

    func testContrastIsAnSCurveThatKeepsItsEnds() {
        let g = pow(2.0, 2 * 0.6)
        XCTAssertEqual(HalftoneScreen.contrast(0, gain: g), 0, accuracy: 1e-12)
        XCTAssertEqual(HalftoneScreen.contrast(1, gain: g), 1, accuracy: 1e-12)
        XCTAssertEqual(HalftoneScreen.contrast(0.5, gain: g), 0.5, accuracy: 1e-12)
        XCTAssertLessThan(HalftoneScreen.contrast(0.3, gain: g), 0.3)
        XCTAssertGreaterThan(HalftoneScreen.contrast(0.7, gain: g), 0.7)
        XCTAssertGreaterThan(HalftoneScreen.contrast(0.3, gain: 1 / g), 0.3)
    }

    func testCMYKPrintsTheEncodedColourOnAverage() {
        let s = screen(on(mode: .cmyk))
        let toDisplay = HalftoneScreen.workingToDisplay
        for display in [RGB(0.6, 0.1, 0.05), RGB(0.05, 0.2, 0.5), RGB(0.2, 0.2, 0.2)] {
            let working = HalftoneScreen.displayToWorking.apply(display)
            let m = toDisplay.apply(mean(s, working, cell: 20, span: 400))
            for ch in 0..<3 {
                let expected = s.paperDisplay[ch] * HalftoneScreen.encode(display[ch])
                XCTAssertEqual(m[ch], expected, accuracy: 0.03, "\(display) ch \(ch)")
            }
        }
    }

    func testTextureChangesThePattern() {
        let clean = screen(on(texture: 0))
        let rough = screen(on(texture: 100))
        let grey = RGB(gray: 0.2)
        var differing = 0
        for i in 0..<400 {
            let x = Double(i % 20) * 3.1 + 0.5, y = Double(i / 20) * 2.7 + 0.5
            if abs(clean.apply(grey, x: x, y: y, cell: 24).g
                   - rough.apply(grey, x: x, y: y, cell: 24).g) > 0.02 {
                differing += 1
            }
        }
        XCTAssertGreaterThan(differing, 40, "texture should visibly change the dots")
    }

    /// Full texture must not speckle highlights or punch holes in solids.
    func testPaperStaysCleanUnderFullTexture() {
        let s = screen(on(texture: 100))
        let paper = luminance(s.paperWorking)
        for i in 0..<2000 {
            let x = Double(i % 50) * 1.37 + 0.5, y = Double(i / 50) * 1.91 + 0.5
            XCTAssertGreaterThan(luminance(s.apply(RGB.one, x: x, y: y, cell: 24)),
                                 paper * 0.92, "no ink specks on paper")
        }
    }

    /// The deepest shadow prints the press's maximum dot, not a slab: a little paper
    /// shows, and that is what keeps detail in hair and dark clothes.
    func testTheDeepestShadowPrintsTheMaximumDot() {
        XCTAssertEqual(HalftoneScreen.maxDot(1), HalftoneScreen.maxDotArea, accuracy: 1e-12)
        XCTAssertEqual(HalftoneScreen.maxDot(0.5), 0.5, "midtones are untouched")
        XCTAssertEqual(HalftoneScreen.maxDot(HalftoneScreen.maxDotKnee),
                       HalftoneScreen.maxDotKnee)
        var last = -1.0
        for i in 0...1000 {
            let v = HalftoneScreen.maxDot(Double(i) / 1000)
            XCTAssertGreaterThan(v, last, "every darker tone prints more ink")
            last = v
        }

        let s = screen(on())
        var sum = 0.0
        var paperPixels = 0
        let n = 96
        for j in 0..<n {
            for i in 0..<n {
                let g = s.apply(RGB.zero, x: Double(i) + 0.5, y: Double(j) + 0.5,
                                cell: 24).g
                sum += g
                if abs(g - s.paperWorking.g) < 1e-6 { paperPixels += 1 }
            }
        }
        let expected = s.paperWorking.g * (1 - HalftoneScreen.maxDotArea)
            + s.inkWorking.g * HalftoneScreen.maxDotArea
        XCTAssertEqual(sum / Double(n * n), expected, accuracy: 0.01)
        XCTAssertGreaterThan(paperPixels, n * n / 50, "paper shows through the shadow")
    }

    /// The pixel sitting exactly on a cell centre is where a sub-pixel dot's edge ramp
    /// used to leave half a pixel of ink on paper that asked for none.
    func testZeroCoverageLeavesNoInkAtCellCentres() {
        for shape in CreativeHalftone.Shape.allCases {
            let s = screen(on(shape: shape, angle: 0))
            for i in 0..<10 {
                let centre = (Double(i) + 0.5) * 24
                XCTAssertEqual(s.apply(RGB.one, x: centre, y: centre, cell: 24).g,
                               s.paperWorking.g, accuracy: 1e-9, "\(shape)")
                XCTAssertEqual(s.apply(RGB.zero, x: centre, y: centre,
                                       cell: 24).g, s.inkWorking.g, accuracy: 1e-9,
                               "\(shape)")
            }
        }
    }

    /// Below about 2.5 px a cell can only alias, so the stage prints the flat tone the
    /// dots average to — the same two colours, mixed.
    func testTinyCellsPrintTheFlatTone() {
        let s = screen(on(texture: 100))
        let grey = RGB(gray: 0.3)
        let a = s.monoCoverage(HalftoneScreen.encode(0.3))
        let expected = s.paperWorking.g * (1 - a) + s.inkWorking.g * a
        for i in 0..<100 {
            let v = s.apply(grey, x: Double(i) * 0.73 + 0.5, y: Double(i) * 0.41 + 0.5,
                            cell: 2)
            XCTAssertEqual(v.g, expected, accuracy: 0.01)
        }
    }

    func testMixBlendsTowardThePicture() {
        let full = screen(on())
        let half = screen(on(amount: 50))
        let c = RGB(0.6, 0.3, 0.2)
        let f = full.apply(c, x: 10.5, y: 7.5, cell: 24)
        let h = half.apply(c, x: 10.5, y: 7.5, cell: 24)
        XCTAssertEqual(h.r, (c.r + f.r) / 2, accuracy: 1e-12)
        XCTAssertEqual(h.b, (c.b + f.b) / 2, accuracy: 1e-12)
    }

    func testHDRWhiteIsThePaper() {
        let s = screen(on(), white: 2.5)
        let v = s.apply(RGB(gray: 2.5), x: 3.5, y: 3.5, cell: 24)
        XCTAssertEqual(v.g, s.paperWorking.g * 2.5, accuracy: 1e-9)
    }

    // MARK: Plan and reference renderer

    func testPlanCarriesTheScreenAndTheReferenceRendersIt() {
        var recipe = Recipe()
        recipe.look.halftone = on(size: 100)
        let plan = RenderPlan(recipe: recipe)
        XCTAssertNotNil(plan.halftone)
        let input = ImageBuffer(width: 480, height: 320) { _, _ in RGB(gray: 0.18) }
        let out = ReferenceRenderer.render(input, plan: plan)
        var lo = Double.infinity, hi = -Double.infinity
        for y in 0..<out.height {
            for x in 0..<out.width {
                lo = Swift.min(lo, out[x, y].g)
                hi = Swift.max(hi, out[x, y].g)
            }
        }
        XCTAssertLessThan(lo, 0.05, "ink")
        XCTAssertGreaterThan(hi, 0.9, "paper")
    }

    // MARK: Kernel source

    func testKernelSourcesAreBalancedAndFullyInterpolated() {
        for mode in CreativeHalftone.Mode.allCases {
            let src = HalftoneScreen.kernelSource(mode)
            XCTAssertFalse(src.contains("\\("), "uninterpolated Swift in \(mode)")
            XCTAssertFalse(src.contains("nan") || src.contains("inf"))
            XCTAssertEqual(src.filter { $0 == "{" }.count, src.filter { $0 == "}" }.count)
            XCTAssertEqual(src.filter { $0 == "(" }.count, src.filter { $0 == ")" }.count)
            XCTAssertTrue(src.contains("kernel vec4 lumenHalftone("))
        }
        XCTAssertEqual(screen(on()).kernelParameters(cell: 10).count, 5)
    }
}
