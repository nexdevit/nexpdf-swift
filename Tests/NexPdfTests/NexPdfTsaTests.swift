import XCTest
@testable import NexPdf

/// `NexPdf.setTsaCallback` against the test TSA `mock_pki_server`. Run by
/// `scripts/tsa-callback-e2e.sh swift`, which sets `NEXPDF_LICENSE` (trial key, platform server)
/// and `NEXPDF_MOCK_PKI` (skipped otherwise).
final class NexPdfTsaTests: XCTestCase {
    /// A one-page PDF with a correct xref table.
    static func blankPdf() -> Data {
        let objs = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] >>",
        ]
        var s = "%PDF-1.7\n"
        var offsets: [Int] = []
        for (i, o) in objs.enumerated() {
            offsets.append(s.utf8.count)
            s += "\(i + 1) 0 obj\n\(o)\nendobj\n"
        }
        let xref = s.utf8.count
        s += "xref\n0 \(objs.count + 1)\n0000000000 65535 f \n"
        for off in offsets { s += String(format: "%010d 00000 n \n", off) }
        s += "trailer\n<< /Size \(objs.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(s.utf8)
    }

    /// POSTs a TimeStampReq to the TSA and returns the response body.
    static func post(_ request: Data, to url: URL) throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/timestamp-query", forHTTPHeaderField: "Content-Type")
        req.httpBody = request
        let done = DispatchSemaphore(value: 0)
        var result: Result<Data, Error> = .failure(NexPdfError(message: "no answer"))
        URLSession.shared.dataTask(with: req) { data, response, error in
            if let error {
                result = .failure(error)
            } else if let http = response as? HTTPURLResponse, http.statusCode == 200, let data {
                result = .success(data)
            } else {
                result = .failure(NexPdfError(message: "TSA HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"))
            }
            done.signal()
        }.resume()
        done.wait()
        return try result.get()
    }

    func testTsaCallbackSignsAndTimeStamps() throws {
        let env = ProcessInfo.processInfo.environment
        guard let license = env["NEXPDF_LICENSE"], let mock = env["NEXPDF_MOCK_PKI"] else {
            throw XCTSkip("set NEXPDF_LICENSE and NEXPDF_MOCK_PKI (scripts/tsa-callback-e2e.sh swift)")
        }
        #if os(macOS)
        try NexPdf.activateLicense(try String(contentsOfFile: license, encoding: .utf8), appId: "nexpdf-webviewer", platform: "server")

        // The test TSA prints one JSON line and serves until its stdin closes (a local process:
        // macOS only, so the suite also builds for the iOS simulator).
        let server = Process()
        server.executableURL = URL(fileURLWithPath: mock)
        let stdin = Pipe(), stdout = Pipe()
        server.standardInput = stdin
        server.standardOutput = stdout
        try server.run()
        defer {
            try? stdin.fileHandleForWriting.close()
            server.waitUntilExit()
        }
        var line = Data()
        while !line.contains(UInt8(ascii: "\n")) {
            let chunk = stdout.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            line.append(chunk)
        }
        let info = try JSONSerialization.jsonObject(with: line) as? [String: Any]
        let tsaUrl = try XCTUnwrap((info?["tsa_url"] as? String).flatMap(URL.init(string:)))

        defer { NexPdf.clearTsaCallback() }
        var calls = 0
        NexPdf.setTsaCallback { request in
            calls += 1
            return try Self.post(request, to: tsaUrl)
        }
        let doc = try NexPdfDocument.open(data: Self.blankPdf())
        let signed = try doc.signPkcs12(p12: Data(), optionsJson: #"{"name":"Ana","level":"B-T"}"#)
        XCTAssertEqual(calls, 1)
        let v = try NexPdf.verifySignaturesJson(data: signed)
        XCTAssertTrue(v.contains(#""timestamp":true"#) && v.contains(#""timestamp_ok":true"#), v)

        let stamped = try NexPdf.addDocumentTimestampBytes(data: signed)
        XCTAssertEqual(calls, 2)
        let v2 = try NexPdf.verifySignaturesJson(data: stamped)
        XCTAssertTrue(v2.contains(#""document_timestamp":true"#), v2)

        // A failing callback fails the call.
        struct Down: Error {}
        NexPdf.setTsaCallback { _ in throw Down() }
        XCTAssertThrowsError(try NexPdf.addDocumentTimestampBytes(data: signed)) { e in
            XCTAssertTrue("\(e)".contains("TSA callback failed"), "\(e)")
        }

        // Without a callback, B-T needs tsa_url.
        NexPdf.clearTsaCallback()
        XCTAssertThrowsError(try doc.signPkcs12(p12: Data(), optionsJson: #"{"name":"Ana","level":"B-T"}"#)) { e in
            XCTAssertTrue("\(e)".contains("tsa_url"), "\(e)")
        }
        #else
        _ = (license, mock)
        throw XCTSkip("needs the mock TSA process (macOS)")
        #endif
    }
}
