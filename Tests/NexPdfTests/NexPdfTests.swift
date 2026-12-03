import XCTest
@testable import NexPdf

final class NexPdfTests: XCTestCase {
    func testViewingWithoutLicenseAndGatedCalls() throws {
        XCTAssertFalse(NexPdf.version.isEmpty)
        guard NexPdf.licenseStatus["state"] as? String == "unlicensed" else { throw XCTSkip("a license is active") }
        // Converting needs a license: a clear, typed error.
        XCTAssertThrowsError(try NexPdfDocument.fromHtml(html: "<p>x</p>")) { e in
            XCTAssertTrue((e as? NexPdfError)?.isLicense ?? false, "\(e)")
        }
    }

    func testLicensedRoundTrip() throws {
        let env = ProcessInfo.processInfo.environment
        // A macos key by default; NEXPDF_PLATFORM names another (e.g. "server" for the trial key).
        guard let path = env["NEXPDF_LICENSE"] else { throw XCTSkip("set NEXPDF_LICENSE (macos key, or NEXPDF_PLATFORM)") }
        try NexPdf.activateLicense(String(contentsOfFile: path, encoding: .utf8), appId: env["NEXPDF_APP_ID"] ?? "nexpdf-swift-tests", platform: env["NEXPDF_PLATFORM"])
        let doc = try NexPdfDocument.fromHtml(html: "<h1>Relatório</h1><p>Vendas cresceram.</p>")
        XCTAssertEqual(doc.pages, 1)
        XCTAssertTrue(try doc.extractPageText(pageIndex: 0).contains("Vendas"))
        let m = try doc.addMeasurement(page: 0, json: #"{"kind":"distance","points":[[0,0],[72,0]]}"#)
        XCTAssertTrue(m.contains("25.40 mm"), m)
        let docx = try doc.toDocx()
        XCTAssertEqual(try NexPdfDocument.open(data: docx).pages, 1)
        XCTAssertGreaterThan(try doc.renderPagePng(pageIndex: 0, dpi: 40).count, 100)
        XCTAssertThrowsError(try doc.extractPageText(pageIndex: 99))
        XCTAssertGreaterThanOrEqual(try NexPdfDocument.open(data: Self.epub).pages, 1)
        XCTAssertEqual(try NexPdfDocument.open(data: Self.cbz).pages, 2)
    }

    // Tiny archives: an EPUB, a two-page CBZ and a .docx that holds a picture (it must stay Office).
    static let epub = Data(base64Encoded: "UEsDBBQAAAAAAAAAIVBvYassFAAAABQAAAAIAAAAbWltZXR5cGVhcHBsaWNhdGlvbi9lcHViK3ppcFBLAwQUAAAACAAAACFQHgvXyZkAAADdAAAAFgAAAE1FVEEtSU5GL2NvbnRhaW5lci54bWxVjsEOwiAQRH+l4Wpa9EoAExPPmvgFK90qEXYJUKN/L3qoeptk5s2M3j5i6O6Yi2cyYjOsxdZqx1TBE+Z/p2tZKkbMmRRD8UURRCyqOsUJaWQ3R6SqPjG1lAirM3OdfMDyld00h9AnqFcjDvvd8STfQMMHTpPoIo4e+vpMaASkFLyD2o5IxnMqDXM3uOCqLQlptfzpl8uufQFQSwMEFAAAAAgAAAAhUOU5wlXzAAAAoAEAABEAAABPRUJQUy9jb250ZW50Lm9wZlWR0W6EIBBFf4Xw2ihr+9DEoPsD/QkCg04KyOK42r8vonXTN8i95zCAvG/esSekGafQ8aa+8Xsvo9LfagCWszB3fCSKrRDrutZooq2nNIj32+1TTNHyF/yRYbYEfCxQoYFAaBFSx9HwXnogZRSpw9kafWnjklxRGi3Agc/gLJq6EZkyun2ZGJpDFmCLxlYEM0nxr1IIQnLQf+EzTcwA22tQekewV5wKw5Jv2MfDcO2l+Bs0j6wC2gz3Egl8OV03nI0J7L6qt5G848yDQVXRT4SOqxgdakX5PUSJ3/J1udi1l2yOGOBwZlPWnr5SO0Nx/kD/C1BLAwQUAAAACAAAACFQjCuDoocAAACtAAAADgAAAE9FQlBTL2MxLnhodG1sPY5NCoMwEEavEnKATENXKWOEFvdueoAUQw1EE+JobE/fEaGr4Zv35gfbfYpi82UJaW6kVhfZWhyJmwzmpZEjUb4B1FpVvapU3qCNMbAfjmTVu8EiBYrePlwOtMaEcGaEk77S8GFT/wWxTsy0xWy74jg5fuHLVcSwlSS6/nlXCJk3nLNwXLM/UEsBAhQDFAAAAAAAAAAhUG9hqywUAAAAFAAAAAgAAAAAAAAAAAAAAIABAAAAAG1pbWV0eXBlUEsBAhQDFAAAAAgAAAAhUB4L18mZAAAA3QAAABYAAAAAAAAAAAAAAIABOgAAAE1FVEEtSU5GL2NvbnRhaW5lci54bWxQSwECFAMUAAAACAAAACFQ5TnCVfMAAACgAQAAEQAAAAAAAAAAAAAAgAEHAQAAT0VCUFMvY29udGVudC5vcGZQSwECFAMUAAAACAAAACFQjCuDoocAAACtAAAADgAAAAAAAAAAAAAAgAEpAgAAT0VCUFMvYzEueGh0bWxQSwUGAAAAAAQABAD1AAAA3AIAAAAA")!
    static let cbz = Data(base64Encoded: "UEsDBBQAAAAIAAAAIVAwP1MuYQAAAHEAAAANAAAAcGFnZXMvMDAxLnBuZ+sM8HPn5ZLiYmBg4PX0cAkC0hpAbMPBBCRn387fDqQsPF0cQyrmvD3ryMnAwMGyoTtFJFn6tIQSz7f4Za9djiRtjNAR6z6KRn1cXsFoLMW8VeFgtifQDAZPVz+XdU4JTQBQSwMEFAAAAAgAAAAhUDA/Uy5hAAAAcQAAAA0AAABwYWdlcy8wMDIucG5n6wzwc+flkuJiYGDg9fRwCQLSGkBsw8EEJGffzt8OpCw8XRxDKua8PevIycDAwbKhO0UkWfq0hBLPt/hlr12OJG2M0BHrPopGfVxewWgsxbxV4WC2J9AMBk9XP5d1TglNAFBLAwQUAAAACAAAACFQboWIXQ4AAAAMAAAADQAAAENvbWljSW5mby54bWyzcc7PzUz2zEvL17cDAFBLAQIUAxQAAAAIAAAAIVAwP1MuYQAAAHEAAAANAAAAAAAAAAAAAACAAQAAAABwYWdlcy8wMDEucG5nUEsBAhQDFAAAAAgAAAAhUDA/Uy5hAAAAcQAAAA0AAAAAAAAAAAAAAIABjAAAAHBhZ2VzLzAwMi5wbmdQSwECFAMUAAAACAAAACFQboWIXQ4AAAAMAAAADQAAAAAAAAAAAAAAgAEYAQAAQ29taWNJbmZvLnhtbFBLBQYAAAAAAwADALEAAABRAQAAAAA=")!
    static let docx = Data(base64Encoded: "UEsDBBQAAAAIAAAAIVDmuHRrXAAAAGIAAAATAAAAW0NvbnRlbnRfVHlwZXNdLnhtbBXMTQqAIBBA4auE+xxr0SJKL9EFRKYfylGcIer22fLxwZvcE6/mxsJHoll12ihnp+XNyE0V4lntInkE4LBj9KxTRqqyphK91CwbZB9OvyH0xgwQEgmStPI/FNgPUEsDBBQAAAAIAAAAIVCqR1TgGwAAABkAAAARAAAAd29yZC9kb2N1bWVudC54bWyzKbdKyU8uzU3NK1GoyM3JK7Yqt1WqUNK3AwBQSwMEFAAAAAgAAAAhUIF21VVEAAAASQAAABUAAAB3b3JkL21lZGlhL2ltYWdlMS5wbmfrDPBz5+WS4mJgYOD19HAJAtIsIMzBBCTVJnNqAikBTxfHkIo5yRaCCQzuPEcKGeQuiTTKBN4IBsoxeLr6uaxzSmgCAFBLAQIUAxQAAAAIAAAAIVDmuHRrXAAAAGIAAAATAAAAAAAAAAAAAACAAQAAAABbQ29udGVudF9UeXBlc10ueG1sUEsBAhQDFAAAAAgAAAAhUKpHVOAbAAAAGQAAABEAAAAAAAAAAAAAAIABjQAAAHdvcmQvZG9jdW1lbnQueG1sUEsBAhQDFAAAAAgAAAAhUIF21VVEAAAASQAAABUAAAAAAAAAAAAAAIAB1wAAAHdvcmQvbWVkaWEvaW1hZ2UxLnBuZ1BLBQYAAAAAAwADAMMAAABOAQAAAAA=")!

    func testZipRouting() {
        XCTAssertTrue(ZipKind.isEbook([UInt8](Self.epub)))
        XCTAssertTrue(ZipKind.isEbook([UInt8](Self.cbz)))
        XCTAssertFalse(ZipKind.isEbook([UInt8](Self.docx)))
        XCTAssertTrue(ZipKind.isZip([UInt8](Self.docx)))
        XCTAssertFalse(ZipKind.isEbook(Array("%PDF-1.7".utf8)))
    }
}
