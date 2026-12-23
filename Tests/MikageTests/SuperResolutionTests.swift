import Metal
import UIKit
import XCTest
@testable import Mikage

/// The shaders are compiled while the app runs, so building it doesn't prove
/// that they do. This runs each method on a real Metal device.
@MainActor
final class SuperResolutionTests: XCTestCase {
    func testEveryMethodKeepsTheColorsOfThePicture() throws {
        guard let shaders = SuperResolutionShaders.shared else { throw XCTSkip("No Metal device") }
        let comparer = try XCTUnwrap(SuperResolutionComparer())
        // Two flat halves; away from the line between them, every filter has
        // to give the same colors back.
        let left: [UInt8] = [200, 90, 40, 255], right: [UInt8] = [30, 60, 160, 255]
        let source = try XCTUnwrap(texture(width: 64, height: 48, device: shaders.device) { x, _ in x < 32 ? left : right })

        for method in [SuperResolutionMethod.off, .lanczos, .anime4K] {
            let finished = expectation(description: method.rawValue)
            var picture: UIImage?
            comparer.render(
                source, with: method,
                shownSize: CGSize(width: 160, height: 120), size: CGSize(width: 160, height: 120)
            ) {
                picture = $0
                finished.fulfill()
            }
            wait(for: [finished], timeout: 60)

            let image = try XCTUnwrap(picture?.cgImage, "\(method.rawValue) drew nothing")
            XCTAssertEqual(image.width, 160)
            XCTAssertEqual(image.height, 120)
            let pixels = try XCTUnwrap(image.dataProvider?.data as Data?)
            for (x, expected) in [(30, left), (130, right)] {
                let start = 60 * image.bytesPerRow + x * 4
                for channel in 0..<3 {
                    XCTAssertEqual(
                        Double(pixels[start + channel]), Double(expected[channel]), accuracy: 6,
                        "\(method.rawValue), column \(x), channel \(channel)")
                }
            }
        }
    }

    private func texture(
        width: Int, height: Int, device: MTLDevice, color: (Int, Int) -> [UInt8]
    ) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        let pixels = (0..<height).flatMap { y in (0..<width).flatMap { x in color(x, y) } }
        let texture = device.makeTexture(descriptor: descriptor)
        texture?.replace(
            region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 4)
        return texture
    }
}
