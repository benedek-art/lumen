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
// TONE is exact by construction. Each shape's inked area as a function of its size is
// solved in closed form (Round's past the merge point by four Newton steps), so a cell
// covered to fraction `a` averages to `1 − a` of paper white. Mono screens luminance in
// linear light; CMYK separates in linear sRGB with full grey-component replacement and
// recombines multiplicatively, which is what overprinted transparent inks do.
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
            let lum = Num.saturate(Self.dot(n.clamped(), Self.displayLumaWeights))
            let a = 1 - lum
            let ink = screen(u, v, angle, a, cell: cell, salt: 0)
            let printed = paper * (1 - ink)
            let g = Num.mix(lum, printed, fade) * white
            screened = RGB(gray: g)
        case .cmyk:
            let d = Self.workingToDisplay.apply(n).clamped()
            let k = 1 - d.maxComponent
            let denom = Swift.max(1 - k, 1e-5)
            let cy = Num.saturate(1 - d.r / denom)
            let mg = Num.saturate(1 - d.g / denom)
            let ye = Num.saturate(1 - d.b / denom)
            let kInk = screen(u, v, angle, k, cell: cell, salt: 0)
            let cInk = screen(u, v, angle + Self.cyanOffset, cy, cell: cell, salt: 37)
            let mInk = screen(u, v, angle + Self.magentaOffset, mg, cell: cell, salt: 74)
            let yInk = screen(u, v, angle + Self.yellowOffset, ye, cell: cell, salt: 111)
            let printed = RGB(paper * (1 - cInk) * (1 - kInk),
                              paper * (1 - mInk) * (1 - kInk),
                              paper * (1 - yInk) * (1 - kInk))
            let mixed = RGB(Num.mix(d.r, printed.r, fade),
                            Num.mix(d.g, printed.g, fade),
                            Num.mix(d.b, printed.b, fade))
            let back = Self.displayToWorking.apply(mixed)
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

    /// The scalar arguments `lumenHalftone` takes after the image and the frame map, in
    /// order: `params0 = (cell, softCells, texture, amount)`,
    /// `params1 = (mode, shape, angle, white)`.
    public func kernelParameters(cell: Double) -> (params0: [Double], params1: [Double]) {
        let modeCode: Double = mode == .mono ? 0 : 1
        let shapeCode: Double
        switch shape {
        case .round: shapeCode = 0
        case .diamond: shapeCode = 1
        case .line: shapeCode = 2
        }
        return ([cell, softCells, texture, amount], [modeCode, shapeCode, angle, white])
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
            float lum = clamp(dot(clamp(n, 0.0, 1.0), vec3(\(f(displayLumaWeights.r)), \(f(displayLumaWeights.g)), \(f(displayLumaWeights.b)))), 0.0, 1.0);
            float ink = lumenHTScreen(u, v, theta, 1.0 - lum, cell, soft, t, shape, 0.0);
            vec3 screened = vec3(mix(lum, paper * (1.0 - ink), fade) * white);
        """)

    static let cmykKernelSource = kernelSource(body: """
            vec3 d = clamp(vec3(dot(\(row(workingToDisplay, 0)), n),
                                dot(\(row(workingToDisplay, 1)), n),
                                dot(\(row(workingToDisplay, 2)), n)), 0.0, 1.0);
            float k = 1.0 - max(d.r, max(d.g, d.b));
            float denom = max(1.0 - k, 0.00001);
            vec3 cmy = clamp(vec3(1.0) - d / denom, 0.0, 1.0);
            float kInk = lumenHTScreen(u, v, theta, k, cell, soft, t, shape, 0.0);
            float cInk = lumenHTScreen(u, v, theta + \(f(cyanOffset)), cmy.r, cell, soft, t, shape, 37.0);
            float mInk = lumenHTScreen(u, v, theta + \(f(magentaOffset)), cmy.g, cell, soft, t, shape, 74.0);
            float yInk = lumenHTScreen(u, v, theta + \(f(yellowOffset)), cmy.b, cell, soft, t, shape, 111.0);
            vec3 printed = paper * vec3((1.0 - cInk) * (1.0 - kInk),
                                        (1.0 - mInk) * (1.0 - kInk),
                                        (1.0 - yInk) * (1.0 - kInk));
            vec3 mixed = mix(d, printed, fade);
            vec3 screened = vec3(dot(\(row(displayToWorking, 0)), mixed),
                                 dot(\(row(displayToWorking, 1)), mixed),
                                 dot(\(row(displayToWorking, 2)), mixed)) * white;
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
        kernel vec4 lumenHalftone(__sample image, vec4 m, vec2 tr, vec4 p0, vec4 p1) {
            vec2 dc = destCoord();
            vec2 p = vec2(m.x * dc.x + m.z * dc.y + tr.x, m.y * dc.x + m.w * dc.y + tr.y);
            float cell = p0.x;
            float soft = p0.y;
            float t = p0.z;
            float amount = p0.w;
            float shape = p1.y;
            float theta = p1.z;
            float white = p1.w;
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
