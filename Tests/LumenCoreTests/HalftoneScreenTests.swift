// HalftoneScreenTests.swift
// The creative halftone on the LumenCore side: wire format, tone accuracy per shape,
// CMYK colour fidelity, clean paper and solid ink under full texture, the small-cell
// fade, and the plan's off switch.

import XCTest
@testable import LumenCore

final class HalftoneScreenTests: XCTestCase {

    private func screen(_ h: CreativeHalftone, white: Double = 1) -> HalftoneScreen {
        guard let s = HalftoneScreen(h, white: white) else {
            XCTFail("expected a live screen")
            fatalError()
        }
        return s
    }

    /// Mean of the screen over a flat patch spanning many cells.
    private func mean(_ s: HalftoneScreen, _ c: RGB, cell: Double = 24,
                      span: Int = 480) -> RGB {
        var sum = RGB.zero
        var n = 0.0
        for y in stride(from: 0, to: span, by: 1) {
            for x in stride(from: 0, to: span, by: 1) {
                let v = s.apply(c, x: Double(x) + 0.5, y: Double(y) + 0.5, cell: cell)
                sum = sum + v
                n += 1
            }
        }
        return RGB(sum.r / n, sum.g / n, sum.b / n)
    }

    // MARK: Wire format

    func testDefaultLookHasNoHalftoneKey() throws {
        let data = try JSONEncoder().encode(Look())
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("halftone"))
        XCTAssertNil(CreativeHalftone.normalized(CreativeHalftone()))
        XCTAssertNotNil(CreativeHalftone.normalized(CreativeHalftone(amount: 10)))
    }

    func testPartialBlockDecodesToDefaults() throws {
        let json = #"{"amount":60,"mode":"cmyk","shape":"sparkle"}"#
        let h = try JSONDecoder().decode(CreativeHalftone.self, from: Data(json.utf8))
        XCTAssertEqual(h.amount, 60)
        XCTAssertEqual(h.mode, .cmyk)
        XCTAssertEqual(h.shape, .round, "an unknown shape falls back rather than failing")
        XCTAssertEqual(h.size, CreativeHalftone.sizeDefault)
        XCTAssertEqual(h.angle, CreativeHalftone.angleDefault)
        XCTAssertEqual(h.texture, CreativeHalftone.textureDefault)
    }

    func testLookRoundTripsTheHalftone() throws {
        var look = Look()
        look.halftone = CreativeHalftone(amount: 80, mode: .cmyk, shape: .diamond,
                                         size: 30, angle: 15, softness: 20, texture: 70)
        let back = try JSONDecoder().decode(Look.self,
                                            from: JSONEncoder().encode(look))
        XCTAssertEqual(back.halftone, look.halftone)
    }

    func testAmountZeroIsOffEverywhere() {
        var recipe = Recipe()
        recipe.look.halftone = CreativeHalftone(amount: 0, size: 90)
        XCTAssertNil(HalftoneScreen(recipe.look.halftone, white: 1))
        XCTAssertNil(recipe.renderIdentity.look.halftone)
    }

    func testSizeMapsGeometrically() {
        XCTAssertEqual(CreativeHalftone(size: 0).cellFraction, 1.0 / 480, accuracy: 1e-12)
        XCTAssertEqual(CreativeHalftone(size: 100).cellFraction, 1.0 / 24, accuracy: 1e-12)
    }

    // MARK: Geometry

    func testRoundRadiusCoversExactlyTheAskedArea() {
        for a in stride(from: 0.80, through: 0.99, by: 0.01) {
            let r = HalftoneScreen.roundRadius(a)
            let c = acos(0.5 / r)
            let area = Double.pi * r * r - 4 * (r * r * c - 0.5 * (r * r - 0.25).squareRoot())
            XCTAssertEqual(area, a, accuracy: 2e-3, "a = \(a)")
        }
        XCTAssertEqual(HalftoneScreen.roundRadius(0.5), (0.5 / Double.pi).squareRoot(),
                       accuracy: 1e-12)
    }

    /// The tone contract: with a clean screen, the print averages back to the picture's
    /// own luminance, for every shape, across the range.
    func testMonoScreenPreservesToneForEveryShape() {
        for shape in CreativeHalftone.Shape.allCases {
            let s = screen(CreativeHalftone(amount: 100, shape: shape, angle: 45,
                                            texture: 0))
            for level in [0.05, 0.18, 0.4, 0.7, 0.9] {
                let m = mean(s, RGB(gray: level))
                XCTAssertEqual(m.g, level, accuracy: 0.012, "\(shape) at \(level)")
            }
        }
    }

    func testCMYKScreenHoldsColourOnAverage() {
        let s = screen(CreativeHalftone(amount: 100, mode: .cmyk, texture: 0))
        let toDisplay = HalftoneScreen.workingToDisplay
        for display in [RGB(0.8, 0.3, 0.2), RGB(0.2, 0.5, 0.7), RGB(0.5, 0.5, 0.5)] {
            let working = HalftoneScreen.displayToWorking.apply(display)
            let m = toDisplay.apply(mean(s, working, cell: 20, span: 400))
            XCTAssertEqual(m.r, display.r, accuracy: 0.03, "\(display)")
            XCTAssertEqual(m.g, display.g, accuracy: 0.03, "\(display)")
            XCTAssertEqual(m.b, display.b, accuracy: 0.03, "\(display)")
        }
    }

    func testTextureKeepsToneCloseAndChangesThePattern() {
        let clean = screen(CreativeHalftone(amount: 100, texture: 0))
        let rough = screen(CreativeHalftone(amount: 100, texture: 100))
        let grey = RGB(gray: 0.3)
        let m = mean(rough, grey)
        // Mottled ink and paper tooth lift and lower the tone a little; the screen still
        // reads as the same picture.
        XCTAssertEqual(m.g, 0.3, accuracy: 0.03)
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
    func testPaperAndSolidStayCleanUnderFullTexture() {
        let s = screen(CreativeHalftone(amount: 100, texture: 100))
        for i in 0..<2000 {
            let x = Double(i % 50) * 1.37 + 0.5, y = Double(i / 50) * 1.91 + 0.5
            let white = s.apply(RGB.one, x: x, y: y, cell: 24).g
            XCTAssertGreaterThan(white, 0.92, "no ink specks on paper")
            let black = s.apply(RGB.zero, x: x, y: y, cell: 24).g
            XCTAssertLessThan(black, 0.25, "solid ink stays solid")
        }
    }

    /// The pixel sitting exactly on a cell centre is where a sub-pixel dot's edge ramp
    /// used to leave half a pixel of ink on paper that asked for none.
    func testZeroCoverageLeavesNoInkAtCellCentres() {
        for shape in CreativeHalftone.Shape.allCases {
            let s = screen(CreativeHalftone(amount: 100, shape: shape, angle: 0,
                                            texture: 0))
            for i in 0..<10 {
                let centre = (Double(i) + 0.5) * 24
                XCTAssertEqual(s.apply(RGB.one, x: centre, y: centre, cell: 24).g, 1,
                               accuracy: 1e-9, "\(shape)")
                XCTAssertEqual(s.apply(RGB.zero, x: centre + 12, y: centre + 12,
                                       cell: 24).g, 0, accuracy: 1e-9, "\(shape)")
            }
        }
    }

    /// Below about 2.5 px a cell can only alias, so the stage returns continuous tone.
    func testTinyCellsFadeToContinuousTone() {
        let s = screen(CreativeHalftone(amount: 100, texture: 100))
        let grey = RGB(gray: 0.4)
        for i in 0..<100 {
            let v = s.apply(grey, x: Double(i) * 0.73 + 0.5, y: Double(i) * 0.41 + 0.5,
                            cell: 2)
            XCTAssertEqual(v.g, 0.4, accuracy: 1e-9)
        }
    }

    func testAmountBlendsTowardThePicture() {
        let full = screen(CreativeHalftone(amount: 100, texture: 0))
        let half = screen(CreativeHalftone(amount: 50, texture: 0))
        let c = RGB(0.6, 0.3, 0.2)
        let f = full.apply(c, x: 10.5, y: 7.5, cell: 24)
        let h = half.apply(c, x: 10.5, y: 7.5, cell: 24)
        XCTAssertEqual(h.r, (c.r + f.r) / 2, accuracy: 1e-12)
        XCTAssertEqual(h.b, (c.b + f.b) / 2, accuracy: 1e-12)
    }

    func testHDRWhiteIsThePaper() {
        let s = screen(CreativeHalftone(amount: 100, texture: 0), white: 2.5)
        let v = s.apply(RGB(gray: 2.5), x: 3.5, y: 3.5, cell: 24)
        XCTAssertEqual(v.g, 2.5, accuracy: 1e-9)
    }

    // MARK: Plan and reference renderer

    func testPlanCarriesTheScreenAndTheReferenceRendersIt() {
        var recipe = Recipe()
        recipe.look.halftone = CreativeHalftone(amount: 100, size: 100, texture: 0)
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
    }
}
