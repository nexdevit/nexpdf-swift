import Foundation
import CNexPdf
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// An error reported by the NexPDF core (`isLicense` when a license module is missing).
public struct NexPdfError: Error, LocalizedError, CustomStringConvertible {
    public let message: String
    public var isLicense: Bool { message.localizedCaseInsensitiveContains("license") }
    public var errorDescription: String? { message }
    public var description: String { message }
}

/// Library-wide functions; the generated part adds every static C function (`NexPdf.verifySignaturesJson`, …).
public enum NexPdf {
    public static var version: String { String(cString: nexpdf_version()) }

    /// Activates a license key or license XML. On iOS the key must be issued for platform `ios`
    /// and the app's bundle id. Returns 2 (licensed) or 1 (trial); throws otherwise.
    @discardableResult
    public static func activateLicense(_ keyOrXml: String, appId: String? = Bundle.main.bundleIdentifier, platform: String? = nil) throws -> Int32 {
        #if os(iOS)
        let defaultPlatform = "ios"
        #else
        let defaultPlatform = "macos"
        #endif
        let r = nexpdf_license_activate(keyOrXml, platform ?? defaultPlatform, appId ?? "")
        if r < 1 { throw NexPdfError(message: lastError()) }
        return r
    }

    /// Current license as JSON: `state`, `licensee`, `tier`, `modules`, `days_left`, `watermark`.
    public static var licenseStatus: [String: Any] {
        guard let p = nexpdf_license_status_json() else { return [:] }
        defer { nexpdf_free_string(p) }
        return (try? JSONSerialization.jsonObject(with: Data(String(cString: p).utf8))) as? [String: Any] ?? [:]
    }

    /// The license allows `module` (`annotations`, `forms`, `editor`, `security`, `redaction`, `signatures`, `conversion`, `ocr`, `standards`).
    public static func isLicensed(_ module: String) -> Bool {
        (licenseStatus["modules"] as? [String])?.contains(module) ?? false
    }

    // MARK: internals used by Generated.swift

    static func prepare() { nexpdf_clear_error() }

    static func lastError() -> String {
        guard let p = nexpdf_last_error() else { return "NexPDF call failed" }
        defer { nexpdf_free_string(p) }
        return String(cString: p)
    }

    static func hasError() -> Bool {
        guard let p = nexpdf_last_error() else { return false }
        nexpdf_free_string(p)
        return true
    }

    static func takeString(_ p: UnsafeMutablePointer<CChar>?) throws -> String {
        guard let p else { throw NexPdfError(message: lastError()) }
        defer { nexpdf_free_string(p) }
        return String(cString: p)
    }

    static func takeBytes(_ b: NexPdfBytes) throws -> Data {
        guard let p = b.ptr, b.len > 0 else {
            if hasError() { throw NexPdfError(message: lastError()) }
            return Data()
        }
        defer { nexpdf_free_bytes(b) }
        return Data(bytes: p, count: b.len)
    }

    static func checked(_ v: Int32) throws -> Int32 {
        if hasError() { throw NexPdfError(message: lastError()) }
        return v
    }

    /// Parses a JSON result (`…Json()` methods) into Foundation objects.
    public static func json(_ s: String) -> Any? { try? JSONSerialization.jsonObject(with: Data(s.utf8), options: [.fragmentsAllowed]) }
}

/// A PDF document. Every function of the C SDK is a method (see Generated.swift); options are
/// the same JSON as in the other SDKs. Not thread-safe: use one document from one queue at a time.
public final class NexPdfDocument {
    let handle: OpaquePointer

    init(handle: OpaquePointer) { self.handle = handle }

    static func adopt(_ p: OpaquePointer?) throws -> NexPdfDocument {
        guard let p else { throw NexPdfError(message: NexPdf.lastError()) }
        return NexPdfDocument(handle: p)
    }

    deinit { nexpdf_free(handle) }

    /// Opens a PDF, or converts a Word / Excel / PowerPoint file, an EPUB / FictionBook / XPS book or a
    /// CBZ comic, from bytes.
    public static func open(data: Data, password: String? = nil) throws -> NexPdfDocument {
        NexPdf.prepare()
        let bytes = [UInt8](data)
        if ZipKind.isEbook(bytes) { return try adopt(nexpdf_open_ebook(bytes, bytes.count)) }
        if ZipKind.isZip(bytes) { return try adopt(nexpdf_open_office(bytes, bytes.count)) }
        if let password { return try adopt(nexpdf_open_bytes_with_password(bytes, bytes.count, password)) }
        return try adopt(nexpdf_open_bytes(bytes, bytes.count))
    }

    public static func open(url: URL, password: String? = nil) throws -> NexPdfDocument {
        try open(data: Data(contentsOf: url), password: password)
    }

    /// Number of pages.
    public var pages: Int { max(0, Int(nexpdf_page_count(handle))) }

    #if canImport(CoreGraphics)
    /// Displayed page size in points: crop box (clipped to the media box), /Rotate and /UserUnit
    /// applied. To map between the page as shown and PDF user space use `pageViewJson(pageIndex:)`
    /// (its `to_display` matrix, or the inverse for taps).
    public func pageSize(_ page: Int) -> CGSize {
        CGSize(width: nexpdf_page_width(handle, page), height: nexpdf_page_height(handle, page))
    }
    #endif

    /// An independent copy (for undo snapshots or background work).
    public func copy() throws -> NexPdfDocument { try NexPdfDocument.open(data: saveBytes()) }

    /// Writes the document to `url`.
    public func write(to url: URL) throws { try saveBytes().write(to: url, options: .atomic) }
}
