import CoreGraphics
import XCTest
@testable import NotchCapture

private actor TestThumbnailGenerator: ThumbnailGenerating {
    private var responses: [CGImage?]
    private var generationCount = 0

    init(responses: [CGImage?]) {
        self.responses = responses
    }

    func generateThumbnail(for _: ThumbnailRequest) async -> CGImage? {
        generationCount += 1
        return responses.isEmpty ? nil : responses.removeFirst()
    }

    func count() -> Int { generationCount }
}

private actor BlockingThumbnailGenerator: ThumbnailGenerating {
    private let image: CGImage
    private let firstGenerationStarted: XCTestExpectation
    private var firstGeneration: CheckedContinuation<Void, Never>?
    private var firstGenerationReleased = false
    private var generationCount = 0

    init(image: CGImage, firstGenerationStarted: XCTestExpectation) {
        self.image = image
        self.firstGenerationStarted = firstGenerationStarted
    }

    func generateThumbnail(for _: ThumbnailRequest) async -> CGImage? {
        generationCount += 1
        if generationCount == 1 {
            firstGenerationStarted.fulfill()
            if !firstGenerationReleased {
                await withCheckedContinuation { firstGeneration = $0 }
            }
        }
        return image
    }

    func count() -> Int { generationCount }

    func releaseFirstGeneration() {
        firstGenerationReleased = true
        firstGeneration?.resume()
        firstGeneration = nil
    }
}

final class ThumbnailLoaderTests: XCTestCase {
    func testCachesByURLAndPixelDimensions() async throws {
        let image = try makeImage()
        let generator = TestThumbnailGenerator(responses: [image, image])
        let loader = ThumbnailLoader(generator: generator)
        let first = request(width: 112, height: 104)

        let firstResult = await loader.thumbnail(for: first)
        let cachedResult = await loader.thumbnail(for: first)
        let countAfterCacheHit = await generator.count()
        XCTAssertNotNil(firstResult)
        XCTAssertNotNil(cachedResult)
        XCTAssertEqual(countAfterCacheHit, 1)

        let distinctSizeResult = await loader.thumbnail(for: request(width: 224, height: 208))
        let countAfterDistinctSize = await generator.count()
        XCTAssertNotNil(distinctSizeResult)
        XCTAssertEqual(countAfterDistinctSize, 2)
    }

    func testFailedGenerationCanRetry() async throws {
        let image = try makeImage()
        let generator = TestThumbnailGenerator(responses: [nil, image])
        let loader = ThumbnailLoader(generator: generator)
        let request = request(width: 112, height: 104)

        let failedResult = await loader.thumbnail(for: request)
        let retriedResult = await loader.thumbnail(for: request)
        let retryCount = await generator.count()
        XCTAssertNil(failedResult)
        XCTAssertNotNil(retriedResult)
        XCTAssertEqual(retryCount, 2)
    }

    func testConcurrentRequestsShareOneGeneration() async throws {
        let image = try makeImage()
        let started = expectation(description: "First thumbnail generation started")
        let generator = BlockingThumbnailGenerator(image: image, firstGenerationStarted: started)
        let loader = ThumbnailLoader(generator: generator)
        let request = request(width: 112, height: 104)

        async let first = loader.thumbnail(for: request)
        async let second = loader.thumbnail(for: request)
        await fulfillment(of: [started], timeout: 5)
        await generator.releaseFirstGeneration()
        let firstResult = await first
        let secondResult = await second
        let coalescedCount = await generator.count()
        XCTAssertNotNil(firstResult)
        XCTAssertNotNil(secondResult)
        XCTAssertEqual(coalescedCount, 1)
    }

    func testPurgedInFlightGenerationStaysUncached() async throws {
        let image = try makeImage()
        let started = expectation(description: "First thumbnail generation started")
        let generator = BlockingThumbnailGenerator(image: image, firstGenerationStarted: started)
        let loader = ThumbnailLoader(generator: generator)
        let request = request(width: 112, height: 104)

        async let first = loader.thumbnail(for: request)
        await fulfillment(of: [started], timeout: 5)
        await loader.removeAllCachedThumbnails()
        await generator.releaseFirstGeneration()
        let firstResult = await first
        XCTAssertNotNil(firstResult)

        let afterPurgeResult = await loader.thumbnail(for: request)
        let generationCount = await generator.count()
        XCTAssertNotNil(afterPurgeResult)
        XCTAssertEqual(generationCount, 2)
    }

    private func request(width: CGFloat, height: CGFloat) -> ThumbnailRequest {
        ThumbnailRequest(
            fileURL: URL(fileURLWithPath: "/tmp/thumbnail-test.png"),
            size: CGSize(width: width, height: height),
            scale: 2
        )
    }

    private func makeImage() throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: 4,
                height: 4,
                bitsPerComponent: 8,
                bytesPerRow: 16,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.setFillColor(CGColor(red: 0.2, green: 0.8, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return try XCTUnwrap(context.makeImage())
    }
}
