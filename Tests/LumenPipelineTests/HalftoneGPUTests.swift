// HalftoneGPUTests.swift
// The halftone kernels against their Swift twin (`HalftoneScreen.apply`), through the
// real Core Image graph. The kernels are off the roster that gates the GPU path, so
// this suite is what says out loud when one stops compiling.

#if os(macOS)

import CoreImage
import Foundation
import XCTest
@testable import LumenCore
@testable import LumenPipeline

final class HalftoneGPUTests: XCTestCase {

    private let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020) as Any,
        .workingFormat: CIFormat.RGBAf,
    ])

    func testHalftoneKernelsCompile() {
        XCTAssertEqual(KernelLibrary.unavailableHalftoneKernels, [])
    }

    func testMonoMatchesTheReference() throws {
        try compare(CreativeHalftone(enabled: true, amount: 100, mode: .mono, shape: .round,
                                     size: 40, angle: 45, contrast: 20, softness: 10,
                                     texture: 60))
        try compare(CreativeHalftone(enabled: true, amount: 70, mode: .mono, ink: .blue,
                                     paper: .cream, shape: .diamond, size: 55, angle: 20,
                                     contrast: -30, softness: 0, texture: 0))
        try compare(CreativeHalftone(enabled: true, amount: 100, mode: .mono, ink: .white,
                                     paper: .black, shape: .line, size: 60, angle: -30,
                                     contrast: 60, softness: 30, texture: 100))
    }

    func testCMYKMatchesTheReference() throws {
        try compare(CreativeHalftone(enabled: true, amount: 100, mode: .cmyk,
                                     paper: .newsprint, shape: .round, size: 45, angle: 45,
                                     contrast: 30, softness: 0, texture: 40))
    }

    private func compare(_ settings: CreativeHalftone,
                         file: StaticString = #filePath, line: UInt = #line) throws {
        try XCTSkipUnless(KernelLibrary.unavailableHalftoneKernels.isEmpty,
                          "halftone kernels unavailable")
        let width = 192, height = 128
        let source = ImageBuffer(width: width, height: height) { u, v in
            RGB(0.05 + 0.9 * u, 0.1 + 0.6 * v, 0.7 - 0.5 * u * v)
        }
        guard let screen = HalftoneScreen(settings, white: 1) else {
            return XCTFail("no screen", file: file, line: line)
        }
        let expected = screen.apply(source, longEdge: width)
        let output = RenderGraph.applyHalftone(ciImage(from: source), screen,
                                               longEdge: width)
        guard let actual = readBack(output, width: width, height: height) else {
            return XCTFail("render failed", file: file, line: line)
        }
        var total = 0.0
        var outliers = 0
        for y in 0..<height {
            for x in 0..<width {
                let d = expected[x, y].maxAbsDifference(actual[x, y])
                total += d
                if d > 0.02 { outliers += 1 }
            }
        }
        let n = Double(width * height)
        // Float32 against Double moves an anti-aliased edge by a hair, so a handful of
        // edge pixels may differ; the field as a whole must not.
        XCTAssertLessThan(total / n, 0.004, "mean difference", file: file, line: line)
        XCTAssertLessThan(Double(outliers) / n, 0.02, "edge outliers", file: file,
                          line: line)
    }

    private func ciImage(from buffer: ImageBuffer) -> CIImage {
        let data = buffer.pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        return CIImage(bitmapData: data, bytesPerRow: buffer.width * 16,
                       size: CGSize(width: buffer.width, height: buffer.height),
                       format: .RGBAf, colorSpace: nil)
    }

    private func readBack(_ image: CIImage, width: Int, height: Int) -> ImageBuffer? {
        var pixels = [Float](repeating: .nan, count: width * height * 4)
        let bounds = CGRect(x: image.extent.origin.x, y: image.extent.origin.y,
                            width: CGFloat(width), height: CGFloat(height))
        pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            context.render(image, toBitmap: base, rowBytes: width * 16,
                           bounds: bounds, format: .RGBAf, colorSpace: nil)
        }
        guard !pixels.contains(where: { $0.isNaN }) else { return nil }
        return ImageBuffer(width: width, height: height, pixels: pixels)
    }
}

#endif
