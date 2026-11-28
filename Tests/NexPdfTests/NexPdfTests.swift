import XCTest
@testable import NexPdf

final class NexPdfTests: XCTestCase {
    func testViewingWithoutLicenseAndGatedCalls() throws {
        XCTAssertTrue(NexPdf.version.hasPrefix("0."))
        guard NexPdf.licenseStatus["state"] as? String == "unlicensed" else { throw XCTSkip("a license is active") }
        // Converting needs a license: a clear, typed error.
        XCTAssertThrowsError(try NexPdfDocument.fromHtml(html: "<p>x</p>")) { e in
            XCTAssertTrue((e as? NexPdfError)?.isLicense ?? false, "\(e)")
        }
    }

    func testLicensedRoundTrip() throws {
        guard let path = ProcessInfo.processInfo.environment["NEXPDF_LICENSE"] else { throw XCTSkip("set NEXPDF_LICENSE (macos key)") }
        try NexPdf.activateLicense(String(contentsOfFile: path, encoding: .utf8), appId: ProcessInfo.processInfo.environment["NEXPDF_APP_ID"] ?? "nexpdf-swift-tests")
        let doc = try NexPdfDocument.fromHtml(html: "<h1>Relatório</h1><p>Vendas cresceram.</p>")
        XCTAssertEqual(doc.pages, 1)
        XCTAssertTrue(try doc.extractPageText(pageIndex: 0).contains("Vendas"))
        let m = try doc.addMeasurement(page: 0, json: #"{"kind":"distance","points":[[0,0],[72,0]]}"#)
        XCTAssertTrue(m.contains("25.40 mm"), m)
        let docx = try doc.toDocx()
        XCTAssertEqual(try NexPdfDocument.open(data: docx).pages, 1)
        XCTAssertGreaterThan(try doc.renderPagePng(pageIndex: 0, dpi: 40).count, 100)
        XCTAssertThrowsError(try doc.extractPageText(pageIndex: 99))
    }
}
