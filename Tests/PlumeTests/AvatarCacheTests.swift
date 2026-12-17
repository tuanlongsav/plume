import AppKit
import XCTest
@testable import PlumeUI

final class AvatarCacheTests: XCTestCase {

    override func setUp() {
        super.setUp()
        AvatarCache.resetForTesting()
    }

    override func tearDown() {
        AvatarCache.resetForTesting()
        super.tearDown()
    }

    private func makeURL(_ id: Int) -> URL {
        URL(string: "https://example.test/avatar/\(id).png")!
    }

    private func makeBitmapRep(width: Int, height: Int) throws -> NSBitmapImageRep {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        if let buffer = rep.bitmapData {
            buffer.initialize(repeating: 0x80, count: rep.bytesPerRow * height)
        }
        return rep
    }

    private func makeImage(width: Int, height: Int) throws -> NSImage {
        let rep = try makeBitmapRep(width: width, height: height)
        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(rep)
        return image
    }

    private func makePNGData(width: Int, height: Int) throws -> Data {
        let rep = try makeBitmapRep(width: width, height: height)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func testCacheHitMissAndClear() throws {
        let url = makeURL(1)
        let image = try makeImage(width: 32, height: 32)

        XCTAssertNil(AvatarCache.image(for: url))
        AvatarCache.store(image, for: url)
        XCTAssertTrue(AvatarCache.image(for: url) === image)
        XCTAssertEqual(AvatarCache.count, 1)
        XCTAssertEqual(AvatarCache.cachedBytes, 32 * 32 * 4)

        AvatarCache.clear()
        XCTAssertNil(AvatarCache.image(for: url))
        XCTAssertEqual(AvatarCache.count, 0)
        XCTAssertEqual(AvatarCache.cachedBytes, 0)
    }

    func testLRUEvictionEvictsLeastRecentlyUsedEntry() throws {
        AvatarCache.limit = 3
        let u1 = makeURL(1), u2 = makeURL(2), u3 = makeURL(3), u4 = makeURL(4)

        AvatarCache.store(try makeImage(width: 16, height: 16), for: u1)
        AvatarCache.store(try makeImage(width: 16, height: 16), for: u2)
        AvatarCache.store(try makeImage(width: 16, height: 16), for: u3)

        // Touch u1 so it becomes the most recently used; u2 is now the oldest.
        XCTAssertNotNil(AvatarCache.image(for: u1))

        AvatarCache.store(try makeImage(width: 16, height: 16), for: u4)

        XCTAssertEqual(AvatarCache.count, 3)
        XCTAssertNil(AvatarCache.image(for: u2))
        XCTAssertNotNil(AvatarCache.image(for: u1))
        XCTAssertNotNil(AvatarCache.image(for: u3))
        XCTAssertNotNil(AvatarCache.image(for: u4))
    }

    func testLRUEvictionRespectsByteBudget() throws {
        AvatarCache.limit = 96
        // Each 16×16 RGBA bitmap is 1,024 bytes; budget holds two entries.
        AvatarCache.maxBytes = 2 * 16 * 16 * 4

        let u1 = makeURL(10), u2 = makeURL(11), u3 = makeURL(12)
        AvatarCache.store(try makeImage(width: 16, height: 16), for: u1)
        AvatarCache.store(try makeImage(width: 16, height: 16), for: u2)
        XCTAssertEqual(AvatarCache.cachedBytes, 2048)

        // Refresh u1 so u2 gets evicted when u3 exceeds the byte budget.
        XCTAssertNotNil(AvatarCache.image(for: u1))
        AvatarCache.store(try makeImage(width: 16, height: 16), for: u3)

        XCTAssertEqual(AvatarCache.count, 2)
        XCTAssertLessThanOrEqual(AvatarCache.cachedBytes, AvatarCache.maxBytes)
        XCTAssertNil(AvatarCache.image(for: u2))
        XCTAssertNotNil(AvatarCache.image(for: u1))
        XCTAssertNotNil(AvatarCache.image(for: u3))
    }

    func testUpdatingExistingKeyRefreshesLRUAndByteAccounting() throws {
        AvatarCache.limit = 2
        let u1 = makeURL(20), u2 = makeURL(21), u3 = makeURL(22)

        AvatarCache.store(try makeImage(width: 16, height: 16), for: u1)
        AvatarCache.store(try makeImage(width: 16, height: 16), for: u2)
        // Re-storing u1 with a larger image updates its byte count and promotes it.
        AvatarCache.store(try makeImage(width: 32, height: 32), for: u1)
        XCTAssertEqual(AvatarCache.cachedBytes, (32 * 32 + 16 * 16) * 4)

        AvatarCache.store(try makeImage(width: 16, height: 16), for: u3)
        XCTAssertNil(AvatarCache.image(for: u2))
        XCTAssertNotNil(AvatarCache.image(for: u1))
        XCTAssertNotNil(AvatarCache.image(for: u3))
        XCTAssertEqual(AvatarCache.cachedBytes, (32 * 32 + 16 * 16) * 4)
    }

    func testDownsampleShrinksLargePNGToMaxPixelSize() throws {
        let png = try makePNGData(width: 512, height: 256)
        let image = try XCTUnwrap(AvatarCache.downsample(data: png, maxPixelSize: 128))
        let rep = try XCTUnwrap(image.representations.first)

        XCTAssertGreaterThan(rep.pixelsWide, 0)
        XCTAssertGreaterThan(rep.pixelsHigh, 0)
        XCTAssertLessThanOrEqual(max(rep.pixelsWide, rep.pixelsHigh), 128)
        XCTAssertEqual(rep.pixelsWide, 128)
        XCTAssertEqual(rep.pixelsHigh, 64)
        XCTAssertLessThanOrEqual(max(image.size.width, image.size.height), 128)
    }

    func testDownsampleRejectsEmptyAndCorruptData() {
        XCTAssertNil(AvatarCache.downsample(data: Data(), maxPixelSize: 128))
        XCTAssertNil(AvatarCache.downsample(data: Data("not an image".utf8), maxPixelSize: 128))
    }

    func testInFlightDeduplicatesConcurrentRequests() throws {
        let url = makeURL(42)
        let png = try makePNGData(width: 300, height: 300)

        var fetchCount = 0
        var completeFetch: ((Data?) -> Void)?
        var delivered: [NSImage] = []

        let e1 = expectation(description: "caller 1")
        let e2 = expectation(description: "caller 2")
        let e3 = expectation(description: "caller 3")

        let fetcher: (@escaping (Data?) -> Void) -> Void = { finish in
            fetchCount += 1
            completeFetch = finish
        }

        AvatarCache.load(url, maxPixelSize: 96, fetch: fetcher) { image in
            delivered.append(image)
            e1.fulfill()
        }
        AvatarCache.load(url, maxPixelSize: 96, fetch: fetcher) { image in
            delivered.append(image)
            e2.fulfill()
        }
        AvatarCache.load(url, maxPixelSize: 96, fetch: fetcher) { image in
            delivered.append(image)
            e3.fulfill()
        }

        XCTAssertEqual(fetchCount, 1)
        completeFetch?(png)
        wait(for: [e1, e2, e3], timeout: 2)

        XCTAssertEqual(delivered.count, 3)
        XCTAssertTrue(delivered[0] === delivered[1])
        XCTAssertTrue(delivered[1] === delivered[2])
        XCTAssertTrue(AvatarCache.image(for: url) === delivered[0])
        let rep = try XCTUnwrap(delivered[0].representations.first)
        XCTAssertLessThanOrEqual(max(rep.pixelsWide, rep.pixelsHigh), 96)
    }

    func testFailedInFlightLoadClearsStateForRetry() throws {
        let url = makeURL(99)
        let png = try makePNGData(width: 120, height: 120)
        var fetchCount = 0
        var firstCallbackCalled = false

        AvatarCache.load(url, maxPixelSize: 96, fetch: { finish in
            fetchCount += 1
            finish(nil)
        }) { _ in
            firstCallbackCalled = true
        }

        let drained = expectation(description: "failed load drained on main queue")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)

        XCTAssertFalse(firstCallbackCalled)
        XCTAssertNil(AvatarCache.image(for: url))

        let retryLoaded = expectation(description: "retry succeeded")
        AvatarCache.load(url, maxPixelSize: 96, fetch: { finish in
            fetchCount += 1
            finish(png)
        }) { _ in
            retryLoaded.fulfill()
        }
        wait(for: [retryLoaded], timeout: 2)

        XCTAssertEqual(fetchCount, 2)
        XCTAssertNotNil(AvatarCache.image(for: url))
    }
}
