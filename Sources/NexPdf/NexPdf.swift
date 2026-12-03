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
///
/// Ownership: `handle` is freed in `deinit`, so it is only passed to C from instance methods (or
/// for a `NexPdfDocument` parameter), where the caller keeps the object alive for the whole call;
/// the hand-written ones below also pin `self` with `withExtendedLifetime`. Byte arguments are
/// copied into Swift arrays that live for the duration of the C call, and nothing keeps a pointer
/// into them afterwards.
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
        // `bytes` outlives each call below; the engine copies what it keeps.
        let bytes = [UInt8](data)
        if ZipKind.isEbook(bytes) { return try adopt(nexpdf_open_ebook(bytes, bytes.count)) }
        if ZipKind.isZip(bytes) { return try adopt(nexpdf_open_office(bytes, bytes.count)) }
        if let password { return try adopt(nexpdf_open_bytes_with_password(bytes, bytes.count, password)) }
        return try adopt(nexpdf_open_bytes(bytes, bytes.count))
    }

    /// Opens bytes saved from a document that was opened with `password` (an undo snapshot, a
    /// private copy, a signed copy): `saveBytes()` keeps the encryption, so the password is needed
    /// again. Falls back to no password when the bytes are not encrypted (any more).
    public static func reopen(data: Data, password: String?) throws -> NexPdfDocument {
        guard let password, !password.isEmpty else { return try open(data: data) }
        do {
            return try open(data: data, password: password)
        } catch {
            if let plain = try? open(data: data) { return plain }
            throw error
        }
    }

    public static func open(url: URL, password: String? = nil) throws -> NexPdfDocument {
        try open(data: Data(contentsOf: url), password: password)
    }

    /// Number of pages.
    public var pages: Int { withExtendedLifetime(self) { max(0, Int(nexpdf_page_count(handle))) } }

    #if canImport(CoreGraphics)
    /// Displayed page size in points: crop box (clipped to the media box), /Rotate and /UserUnit
    /// applied. To map between the page as shown and PDF user space use `pageViewJson(pageIndex:)`
    /// (its `to_display` matrix, or the inverse for taps).
    public func pageSize(_ page: Int) -> CGSize {
        withExtendedLifetime(self) { CGSize(width: nexpdf_page_width(handle, page), height: nexpdf_page_height(handle, page)) }
    }
    #endif

    /// An independent copy (for undo snapshots or background work). Pass the password the
    /// document was opened with: the saved bytes stay encrypted.
    public func copy(password: String? = nil) throws -> NexPdfDocument {
        try NexPdfDocument.reopen(data: saveBytes(), password: password)
    }

    /// Writes the document to `url`.
    public func write(to url: URL) throws { try saveBytes().write(to: url, options: .atomic) }
}
