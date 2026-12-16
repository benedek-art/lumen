// HalftoneScreen.swift
// The creative halftone stage: Swift reference and the GPU kernel's source, side by side
// so the two cannot drift apart without a diff showing both halves.
//
// Position in the chain: the very last thing on the formed picture, after the grain —
// a screen is how the picture was PRINTED, so it sees everything the picture became.
// On the export path it runs after the resize, beside the grain, on the delivered grid
// (`PipelineRenderer.exportedImage`), for the grain's reason: a pattern built at decode
// size and then resampled is not the pattern the preview showed.
//
// COORDINATES are the grain's: top-down pixels on the uncropped frame at the render's
// long edge, sampled at pixel centres. The cell pitch is a fraction of that long edge, so
// the screen is the same fraction of the picture at every render size, and the kernel
// receives the same affine map `RenderGraph.grainPlate` takes.
//
// TONE. Each shape's inked area as a function of its size is solved in closed form
// (Round's past the merge point by four Newton steps), and the area is cut from
// PERCEIVED lightness — the sRGB curve — through the contrast curve. Mono is two
// colours, ink and paper, with the area solved between their lightnesses; CMYK
// separates in encoded sRGB with full grey-component replacement and prints the inks
// multiplicatively on the paper in linear light, which is what overprinted transparent
// inks do.
// Every ink's area rolls off to a 90% maximum dot above 60%, as a plate is made, so
// the deepest shadows keep a little paper and with it their detail.
//
// TEXTURE is four imperfections, all frame-anchored value noise from the grain's own
// lattice hash (integer arithmetic below 2^24, so exact in float32 and in Double):
// ragged edges (two octaves in cell space, the fine one faded out below a pixel), dot
// gain that varies cell to cell, mottled ink density, and paper tooth. Each is gated so
// pure paper and solid ink stay clean, which is what keeps highlights from speckling.
//
// ALIASING. A cell under about 2.5 px cannot carry a dot, only moiré, so the screen
// fades to the continuous tone between 2.5 and 5 px. A thumbnail shows the tone the
// print averages to; the loupe shows the dots.

import Foundation

public struct HalftoneScreen: Equatable, Sendable {
    public let amount: Double          // 0…1
    public let mode: CreativeHalftone.Mode
    public let shape: CreativeHalftone.Shape
    public let cellFraction: Double    // cell pitch ÷ frame long edge
    public let angle: Double           // radians
    public let softCells: Double       // edge blur width, in cells
    public let texture: Double         // 0…1
    public let white: Double           // display white the picture is formed to
    /// The contrast curve's slope at mid-grey, `2^(2·contrast/100)`: 0.25…4.
    public let contrastGain: Double
    /// Mono: ink and paper in the WORKING space, linear, relative to white.
    public let inkWorking: RGB
    public let paperWorking: RGB
    /// CMYK: the paper in linear display (sRGB-primaries) space.
    public let paperDisplay: RGB
    /// Perceived lightness of paper and ink — the two ends the dot area is solved
    /// between.
    public let paperLightness: Double
    public let inkLightness: Double

    public init?(_ halftone: CreativeHalftone?, white: Double) {
        guard let halftone, !halftone.isIdentity else { return nil }
        self.amount = Num.saturate(halftone.amount / 100)
        self.mode = halftone.mode
        self.shape = halftone.shape
        self.cellFraction = halftone.cellFraction
        self.angle = Num.clamp(halftone.angle, -90, 90) * .pi / 180
        self.softCells = Num.saturate(halftone.softness / 100) / 3
        self.texture = Num.saturate(halftone.texture / 100)
        self.white = Swift.max(white, 1e-6)
        self.contrastGain = pow(2, 2 * Num.clamp(halftone.contrast, -100, 100) / 100)
        let ink = halftone.ink.colour.map(Self.decode)
        let paper = halftone.paper.colour.map(Self.decode)
        self.inkWorking = Self.displayToWorking.apply(ink)
        self.paperWorking = Self.displayToWorking.apply(paper)
        self.paperDisplay = paper
        self.paperLightness = Self.encode(Self.dot(paperWorking, Self.displayLumaWeights))
        self.inkLightness = Self.encode(Self.dot(inkWorking, Self.displayLumaWeights))
    }

    /// The dot area that draws perceived lightness `l` between paper and ink. The
    /// darker of the two takes the shadows whichever it is, so white ink on black paper
    /// prints the highlights.
    func monoCoverage(_ l: Double) -> Double {
        let span = paperLightness - inkLightness
        let safe = span >= 0 ? Swift.max(span, 0.05) : Swift.min(span, -0.05)
        return Self.maxDot(Num.saturate((paperLightness - l) / safe))
    }

    /// The press's maximum dot: coverage rolls off smoothly above `maxDotKnee` and lands
    /// on `maxDotArea` at full ink, so the deepest shadow still shows paper.
    ///
    /// Without it every tone below about 10% lightness printed solid, and a dark
    /// photograph lost its hair, its clothes and its background into one slab of ink.
    /// A real plate is made the same way — newsprint runs about 85–90% — which is why a
    /// newspaper's blacks have detail. Below the knee the area is untouched, so the
    /// midtones and highlights keep the tone they are solved for.
    static func maxDot(_ a: Double) -> Double {
        guard a > maxDotKnee else { return a }
        let d = a - maxDotKnee
        return a - maxDotCurve * d * d
    }

    static let maxDotKnee = 0.6
    static let maxDotArea = 0.9
    /// Chosen so the curve meets `maxDotArea` at 1 with the slope still positive (0.5).
    static let maxDotCurve = (1 - maxDotArea) / ((1 - maxDotKnee) * (1 - maxDotKnee))

    /// The sRGB curve, both ways — what "perceived" means here, and the encoding a
    /// swatch is named in.
    static func encode(_ x: Double) -> Double {
        let v = Num.saturate(x)
        return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
    }

    static func decode(_ x: Double) -> Double {
        let v = Num.saturate(x)
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    /// An S-curve about mid-grey with slope `gain` there, fixed at 0 and 1.
    static func contrast(_ l: Double, gain: Double) -> Double {
        let x = 2 * l - 1
        return 0.5 + 0.5 * x * gain / (1 + (gain - 1) * abs(x))
    }

    /// Cell pitch in pixels for a render whose uncropped frame is `longEdge` pixels.
    public func cellPixels(longEdge: Int) -> Double {
        cellFraction * Double(Swift.max(longEdge, 1))
    }

    // MARK: - Fixed constants (interpolated into the kernel)

    static let displayLumaWeights = RGBColorSpace.rec2020.luminanceWeights
    static let workingToDisplay: Mat3 = RGBColorSpace.rec2020.matrix(to: .srgb)
    static let displayToWorking: Mat3 = RGBColorSpace.srgb.matrix(to: .rec2020)
    /// Screen angles relative to the user's angle, K at 0: the press's 45/15/75/0 set.
    static let cyanOffset = -30.0 * Double.pi / 180
    static let magentaOffset = 30.0 * Double.pi / 180
    static let yellowOffset = -45.0 * Double.pi / 180

    // MARK: - Reference

    /// The stage over a whole buffer. `longEdge` is the uncropped frame's long edge in
    /// this buffer's pixels — the buffer itself, on the reference path.
    public func apply(_ image: ImageBuffer, longEdge: Int) -> ImageBuffer {
        let cell = cellPixels(longEdge: longEdge)
        var out = image
        for y in 0..<image.height {
            for x in 0..<image.width {
                out[x, y] = apply(image[x, y], x: Double(x) + 0.5, y: Double(y) + 0.5,
                                  cell: cell)
            }
        }
        return out
    }

    /// One pixel. `(x, y)` is the top-down frame position in pixels; `cell` the pitch.
    public func apply(_ c: RGB, x: Double, y: Double, cell: Double) -> RGB {
        let fade = Num.saturate((cell - 2.5) / 2.5)
        let u = x / cell
        let v = y / cell
        let t = texture
        let toothFine = Num.saturate(cell / 5 - 1)
        let paper = 1 - 0.07 * t * toothFine
            * (0.5 + 0.5 * Self.noise(u * 5, v * 5, 101))
        let n = RGB(c.r / white, c.g / white, c.b / white)
        let screened: RGB
        switch mode {
        case .mono:
            // Perceived lightness, through the contrast curve, into a dot area solved
            // between the paper and the ink. Two colours out: ink and paper, mixed
            // only along a dot's anti-aliased edge.
            let lum = Self.dot(n.clamped(), Self.displayLumaWeights)
            let l = Self.contrast(Self.encode(lum), gain: contrastGain)
            let a = monoCoverage(l)
            let ink = screen(u, v, angle, a, cell: cell, salt: 0)
            let printedInk = Num.mix(ink, a, 1 - fade)
            let p = paper * (1 - printedInk)
            screened = RGB((paperWorking.r * p + inkWorking.r * printedInk) * white,
                           (paperWorking.g * p + inkWorking.g * printedInk) * white,
                           (paperWorking.b * p + inkWorking.b * printedInk) * white)
        case .cmyk:
            // Separated in encoded sRGB, the way a separation is read, then printed in
            // linear light on the paper.
            let d = Self.workingToDisplay.apply(n).clamped()
            let e = RGB(Self.contrast(Self.encode(d.r), gain: contrastGain),
                        Self.contrast(Self.encode(d.g), gain: contrastGain),
                        Self.contrast(Self.encode(d.b), gain: contrastGain))
            let kRaw = 1 - e.maxComponent
            let denom = Swift.max(1 - kRaw, 1e-5)
            let k = Self.maxDot(kRaw)
            let cy = Self.maxDot(Num.saturate(1 - e.r / denom))
            let mg = Self.maxDot(Num.saturate(1 - e.g / denom))
            let ye = Self.maxDot(Num.saturate(1 - e.b / denom))
            let kInk = Num.mix(screen(u, v, angle, k, cell: cell, salt: 0), k, 1 - fade)
            let cInk = Num.mix(screen(u, v, angle + Self.cyanOffset, cy, cell: cell,
                                      salt: 37), cy, 1 - fade)
            let mInk = Num.mix(screen(u, v, angle + Self.magentaOffset, mg, cell: cell,
                                      salt: 74), mg, 1 - fade)
            let yInk = Num.mix(screen(u, v, angle + Self.yellowOffset, ye, cell: cell,
                                      salt: 111), ye, 1 - fade)
            let printed = RGB(paper * paperDisplay.r * (1 - cInk) * (1 - kInk),
                              paper * paperDisplay.g * (1 - mInk) * (1 - kInk),
                              paper * paperDisplay.b * (1 - yInk) * (1 - kInk))
            let back = Self.displayToWorking.apply(printed)
            screened = RGB(back.r * white, back.g * white, back.b * white)
        }
        return RGB(Num.mix(c.r, screened.r, amount),
                   Num.mix(c.g, screened.g, amount),
                   Num.mix(c.b, screened.b, amount))
    }

    /// Ink laid by one screen at one point: 0 is paper, 1 is solid ink at full density.
    func screen(_ u: Double, _ v: Double, _ theta: Double, _ coverage: Double,
                cell: Double, salt: Double) -> Double {
        let cs = cos(theta), sn = sin(theta)
        let qx = cs * u + sn * v
        let qy = -sn * u + cs * v
        let ix = floor(qx), iy = floor(qy)
        let t = texture
        // Mottled ink averages `1 − 0.03·t` of full density, so the dot is grown to
        // match: the texture changes the ink's surface, not the picture's tone.
        let a0 = Num.saturate(coverage / (1 - 0.03 * t))
        // Dot gain that varies from cell to cell — largest in the midtones, none at
        // paper or solid.
        let jitter = Self.lattice(ix, iy, salt + 3)
        let a = Num.saturate(a0 + 0.24 * t * jitter * a0 * (1 - a0))
        // Small dots wander off the cell centre a little, which is what stops the grid
        // looking machined. Faded out before the dots grow big enough to meet the cell
        // edge, where a shifted dot would be clipped into a seam.
        let wander = 0.06 * t * Num.saturate((0.6 - a) * 5)
        let gx = qx - ix - 0.5 + wander * Self.lattice(ix, iy, salt + 17)
        let gy = qy - iy - 0.5 + wander * Self.lattice(ix, iy, salt + 19)
        var sd = Self.signedDistance(gx, gy, a, shape: shape)
        // Ragged edges in two octaves, the fine one faded out below a pixel, gated off
        // at pure paper and solid ink.
        let fine = Num.saturate(cell / 6.5 - 1)
        let rag = 0.6 * Self.noise(qx * 2.3, qy * 2.3, salt + 7)
            + 0.4 * fine * Self.noise(qx * 6.5, qy * 6.5, salt + 11)
        let gate = Num.saturate(a * 20) * Num.saturate((1 - a) * 20)
        sd += 0.16 * t * rag * gate
        let w = Swift.max(1 / cell, softCells)
        // A dot smaller than a pixel cannot put more ink in a pixel than its own area,
        // nor a hole take more away — without this the edge ramp leaves half a pixel of
        // ink at the centre of a cell asked for none.
        let pixelsPerUnitArea = shape == .line ? cell : cell * cell
        let ink = Num.clamp(Num.saturate(sd / w + 0.5),
                            1 - (1 - a) * pixelsPerUnitArea, a * pixelsPerUnitArea)
        let mottle = 0.6 * Self.noise(qx * 1.3, qy * 1.3, salt + 13)
            + 0.4 * fine * Self.noise(qx * 4, qy * 4, salt + 23)
        let density = 1 - 0.06 * t * (0.5 + 0.5 * mottle)
        return ink * density
    }

    /// Signed distance, in cells, from the point to the edge of the dot whose inked area
    /// is exactly `a` — positive inside.
    static func signedDistance(_ gx: Double, _ gy: Double, _ a: Double,
                               shape: CreativeHalftone.Shape) -> Double {
        switch shape {
        case .round:
            return roundRadius(a) - (gx * gx + gy * gy).squareRoot()
        case .diamond:
            let r = a <= 0.5 ? (a / 2).squareRoot() : 1 - ((1 - a) / 2).squareRoot()
            return (r - (abs(gx) + abs(gy))) * 0.70710678
        case .line:
            return a * 0.5 - abs(gy)
        }
    }

    /// The radius of a round dot covering `a` of its cell. Below π/4 a circle; above, a
    /// circle clipped by the cell, solved by Newton from a linear guess.
    static func roundRadius(_ a: Double) -> Double {
        let merge = Double.pi / 4
        if a <= merge { return (a / Double.pi).squareRoot() }
        var r = 0.5 + (a - merge) / (1 - merge) * (0.70710678 - 0.5)
        for _ in 0..<4 { r = roundNewton(r, a) }
        return r
    }

    static func roundNewton(_ r: Double, _ a: Double) -> Double {
        let c = acos(Num.clamp(0.5 / r, -1, 1))
        let area = Double.pi * r * r - 4 * (r * r * c - 0.5 * Swift.max(r * r - 0.25, 0).squareRoot())
        let slope = Swift.max(r * (2 * Double.pi - 8 * c), 1e-3)
        return Num.clamp(r - (area - a) / slope, 0.5, 0.70710678)
    }

    // MARK: - Noise (the grain lattice's hash)

    static func reduce(_ v: Double) -> Double {
        var r = v - 4091 * floor(v / 4091)
        if r < 0 { r += 4091 }
        if r >= 4091 { r -= 4091 }
        return r
    }

    static func cube(_ v: Double) -> Double {
        let r = reduce(v)
        return reduce(reduce(r * r) * r)
    }

    /// A lattice value in (−1, 1).
    static func lattice(_ x: Double, _ y: Double, _ salt: Double) -> Double {
        let h = cube(cube(cube(cube(x) + y) + x + salt))
        return (h + 0.5) * (2.0 / 4091.0) - 1
    }

    /// Smooth value noise in (−1, 1).
    static func noise(_ x: Double, _ y: Double, _ salt: Double) -> Double {
        let ix = floor(x), iy = floor(y)
        let tx = x - ix, ty = y - iy
        let sx = tx * tx * (3 - 2 * tx)
        let sy = ty * ty * (3 - 2 * ty)
        let v00 = lattice(ix, iy, salt)
        let v10 = lattice(ix + 1, iy, salt)
        let v01 = lattice(ix, iy + 1, salt)
        let v11 = lattice(ix + 1, iy + 1, salt)
        let a = v00 + (v10 - v00) * sx
        let b = v01 + (v11 - v01) * sx
        return a + (b - a) * sy
    }

    static func dot(_ a: RGB, _ b: RGB) -> Double { a.r * b.r + a.g * b.g + a.b * b.b }

    // MARK: - GPU

    /// The vec4 arguments `lumenHalftone` takes after the image and the frame map, in
    /// order: `(cell, softCells, texture, amount)`, `(mode, shape, angle, white)`,
    /// `(contrastGain, paperLightness, inkLightness, 0)`, `(ink, 0)`, `(paper, 0)` —
    /// ink and paper in the working space for Mono, the paper in linear display space
    /// for CMYK.
    public func kernelParameters(cell: Double) -> [[Double]] {
        let modeCode: Double = mode == .mono ? 0 : 1
        let shapeCode: Double
        switch shape {
        case .round: shapeCode = 0
        case .diamond: shapeCode = 1
        case .line: shapeCode = 2
        }
        let paper = mode == .mono ? paperWorking : paperDisplay
        return [[cell, softCells, texture, amount], [modeCode, shapeCode, angle, white],
                [contrastGain, paperLightness, inkLightness, 0],
                [inkWorking.r, inkWorking.g, inkWorking.b, 0],
                [paper.r, paper.g, paper.b, 0]]
    }

    private static func f(_ v: Double) -> String { String(format: "%.9g", v) }
    private static func row(_ m: Mat3, _ i: Int) -> String {
        "vec3(\(f(m.m[i][0])), \(f(m.m[i][1])), \(f(m.m[i][2])))"
    }

    /// `apply(_:x:y:cell:)` as a Core Image colour kernel, one per mode so a mono screen
    /// does not pay for four. `m`, `t` map `destCoord()` to
    /// the top-down frame position, as `lumenGrainField` takes them.
    public static func kernelSource(_ mode: CreativeHalftone.Mode) -> String {
        mode == .mono ? monoKernelSource : cmykKernelSource
    }

    static let monoKernelSource = kernelSource(body: """
            float lum = dot(clamp(n, 0.0, 1.0), vec3(\(f(displayLumaWeights.r)), \(f(displayLumaWeights.g)), \(f(displayLumaWeights.b))));
            float l = lumenHTContrast(lumenHTEncode(lum), gain);
            float span = pL - iL;
            float safe = (span >= 0.0) ? max(span, 0.05) : min(span, -0.05);
            float a = lumenHTMaxDot(clamp((pL - l) / safe, 0.0, 1.0));
            float ink = lumenHTScreen(u, v, theta, a, cell, soft, t, shape, 0.0);
            float printedInk = mix(ink, a, 1.0 - fade);
            vec3 screened = (paperC * (paper * (1.0 - printedInk)) + inkC * printedInk) * white;
        """)

    static let cmykKernelSource = kernelSource(body: """
            vec3 d = clamp(vec3(dot(\(row(workingToDisplay, 0)), n),
                                dot(\(row(workingToDisplay, 1)), n),
                                dot(\(row(workingToDisplay, 2)), n)), 0.0, 1.0);
            vec3 e = vec3(lumenHTContrast(lumenHTEncode(d.r), gain),
                          lumenHTContrast(lumenHTEncode(d.g), gain),
                          lumenHTContrast(lumenHTEncode(d.b), gain));
            float kRaw = 1.0 - max(e.r, max(e.g, e.b));
            float denom = max(1.0 - kRaw, 0.00001);
            float k = lumenHTMaxDot(kRaw);
            vec3 cmy = clamp(vec3(1.0) - e / denom, 0.0, 1.0);
            cmy = vec3(lumenHTMaxDot(cmy.r), lumenHTMaxDot(cmy.g), lumenHTMaxDot(cmy.b));
            float kInk = mix(lumenHTScreen(u, v, theta, k, cell, soft, t, shape, 0.0), k, 1.0 - fade);
            float cInk = mix(lumenHTScreen(u, v, theta + \(f(cyanOffset)), cmy.r, cell, soft, t, shape, 37.0), cmy.r, 1.0 - fade);
            float mInk = mix(lumenHTScreen(u, v, theta + \(f(magentaOffset)), cmy.g, cell, soft, t, shape, 74.0), cmy.g, 1.0 - fade);
            float yInk = mix(lumenHTScreen(u, v, theta + \(f(yellowOffset)), cmy.b, cell, soft, t, shape, 111.0), cmy.b, 1.0 - fade);
            vec3 printed = paper * paperC * vec3((1.0 - cInk) * (1.0 - kInk),
                                                 (1.0 - mInk) * (1.0 - kInk),
                                                 (1.0 - yInk) * (1.0 - kInk));
            vec3 screened = vec3(dot(\(row(displayToWorking, 0)), printed),
                                 dot(\(row(displayToWorking, 1)), printed),
                                 dot(\(row(displayToWorking, 2)), printed)) * white;
        """)

    private static func kernelSource(body: String) -> String {
        return """
        float lumenHTReduce(float v) {
            float r = v - 4091.0 * floor(v / 4091.0);
            r = (r < 0.0) ? r + 4091.0 : r;
            return (r >= 4091.0) ? r - 4091.0 : r;
        }
        float lumenHTCube(float v) {
            float r = lumenHTReduce(v);
            return lumenHTReduce(lumenHTReduce(r * r) * r);
        }
        float lumenHTLattice(float x, float y, float salt) {
            float h = lumenHTCube(lumenHTCube(lumenHTCube(lumenHTCube(x) + y) + x + salt));
            return (h + 0.5) * (2.0 / 4091.0) - 1.0;
        }
        float lumenHTNoise(float x, float y, float salt) {
            float ix = floor(x);
            float iy = floor(y);
            float tx = x - ix;
            float ty = y - iy;
            float sx = tx * tx * (3.0 - 2.0 * tx);
            float sy = ty * ty * (3.0 - 2.0 * ty);
            float v00 = lumenHTLattice(ix, iy, salt);
            float v10 = lumenHTLattice(ix + 1.0, iy, salt);
            float v01 = lumenHTLattice(ix, iy + 1.0, salt);
            float v11 = lumenHTLattice(ix + 1.0, iy + 1.0, salt);
            float a = v00 + (v10 - v00) * sx;
            float b = v01 + (v11 - v01) * sx;
            return a + (b - a) * sy;
        }
        float lumenHTEncode(float x) {
            float v = clamp(x, 0.0, 1.0);
            return (v <= 0.0031308) ? 12.92 * v : 1.055 * pow(v, 1.0 / 2.4) - 0.055;
        }
        float lumenHTMaxDot(float a) {
            float d = max(a - \(f(maxDotKnee)), 0.0);
            return a - \(f(maxDotCurve)) * d * d;
        }
        float lumenHTContrast(float l, float gain) {
            float x = 2.0 * l - 1.0;
            return 0.5 + 0.5 * x * gain / (1.0 + (gain - 1.0) * abs(x));
        }
        float lumenHTNewton(float r, float a) {
            float c = acos(clamp(0.5 / r, -1.0, 1.0));
            float area = 3.14159265 * r * r - 4.0 * (r * r * c - 0.5 * sqrt(max(r * r - 0.25, 0.0)));
            float slope = max(r * (6.28318531 - 8.0 * c), 0.001);
            return clamp(r - (area - a) / slope, 0.5, 0.70710678);
        }
        float lumenHTRoundRadius(float a) {
            float r = 0.5 + (a - 0.785398163) / (1.0 - 0.785398163) * (0.70710678 - 0.5);
            r = lumenHTNewton(r, a);
            r = lumenHTNewton(r, a);
            r = lumenHTNewton(r, a);
            r = lumenHTNewton(r, a);
            return (a <= 0.785398163) ? sqrt(a / 3.14159265) : r;
        }
        float lumenHTDistance(float gx, float gy, float a, float shape) {
            float roundD = lumenHTRoundRadius(a) - sqrt(gx * gx + gy * gy);
            float rd = (a <= 0.5) ? sqrt(a / 2.0) : 1.0 - sqrt((1.0 - a) / 2.0);
            float diamondD = (rd - (abs(gx) + abs(gy))) * 0.70710678;
            float lineD = a * 0.5 - abs(gy);
            return (shape < 0.5) ? roundD : ((shape < 1.5) ? diamondD : lineD);
        }
        float lumenHTScreen(float u, float v, float theta, float coverage, float cell,
                            float soft, float t, float shape, float salt) {
            float cs = cos(theta);
            float sn = sin(theta);
            float qx = cs * u + sn * v;
            float qy = -sn * u + cs * v;
            float ix = floor(qx);
            float iy = floor(qy);
            float a0 = clamp(coverage / (1.0 - 0.03 * t), 0.0, 1.0);
            float jitter = lumenHTLattice(ix, iy, salt + 3.0);
            float a = clamp(a0 + 0.24 * t * jitter * a0 * (1.0 - a0), 0.0, 1.0);
            float wander = 0.06 * t * clamp((0.6 - a) * 5.0, 0.0, 1.0);
            float gx = qx - ix - 0.5 + wander * lumenHTLattice(ix, iy, salt + 17.0);
            float gy = qy - iy - 0.5 + wander * lumenHTLattice(ix, iy, salt + 19.0);
            float sd = lumenHTDistance(gx, gy, a, shape);
            float fine = clamp(cell / 6.5 - 1.0, 0.0, 1.0);
            float rag = 0.6 * lumenHTNoise(qx * 2.3, qy * 2.3, salt + 7.0)
                      + 0.4 * fine * lumenHTNoise(qx * 6.5, qy * 6.5, salt + 11.0);
            float gate = clamp(a * 20.0, 0.0, 1.0) * clamp((1.0 - a) * 20.0, 0.0, 1.0);
            sd = sd + 0.16 * t * rag * gate;
            float w = max(1.0 / cell, soft);
            float perArea = (shape < 1.5) ? cell * cell : cell;
            float ink = clamp(clamp(sd / w + 0.5, 0.0, 1.0),
                              1.0 - (1.0 - a) * perArea, a * perArea);
            float mottle = 0.6 * lumenHTNoise(qx * 1.3, qy * 1.3, salt + 13.0)
                         + 0.4 * fine * lumenHTNoise(qx * 4.0, qy * 4.0, salt + 23.0);
            float density = 1.0 - 0.06 * t * (0.5 + 0.5 * mottle);
            return ink * density;
        }
        kernel vec4 lumenHalftone(__sample image, vec4 m, vec2 tr, vec4 p0, vec4 p1,
                                  vec4 p2, vec4 inkV, vec4 paperV) {
            vec2 dc = destCoord();
            vec2 p = vec2(m.x * dc.x + m.z * dc.y + tr.x, m.y * dc.x + m.w * dc.y + tr.y);
            float cell = p0.x;
            float soft = p0.y;
            float t = p0.z;
            float amount = p0.w;
            float shape = p1.y;
            float theta = p1.z;
            float white = p1.w;
            float gain = p2.x;
            float pL = p2.y;
            float iL = p2.z;
            vec3 inkC = inkV.rgb;
            vec3 paperC = paperV.rgb;
            float fade = clamp((cell - 2.5) / 2.5, 0.0, 1.0);
            float u = p.x / cell;
            float v = p.y / cell;
            float toothFine = clamp(cell / 5.0 - 1.0, 0.0, 1.0);
            float paper = 1.0 - 0.07 * t * toothFine * (0.5 + 0.5 * lumenHTNoise(u * 5.0, v * 5.0, 101.0));
            vec3 n = image.rgb / white;
        \(body)
            return vec4(mix(image.rgb, screened, amount), image.a);
        }
        """
    }
}
