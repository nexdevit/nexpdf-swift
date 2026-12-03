import Foundation
import CNexPdf

/// A time-stamp authority given by the application (`nexpdf_set_tsa_callback`), bound by hand:
/// the generator skips function pointers.
public extension NexPdf {
    /// Registers `fn` process-wide as the time-stamp authority for calls without `tsa_url`:
    /// `addDocumentTimestamp(Bytes)` and `signPkcs12` / `completeExternalSignature` with
    /// `"level"` B-T, B-LT or B-LTA. `fn` gets the DER RFC 3161 TimeStampReq and returns the DER
    /// TimeStampResp (or TimeStampToken), for example the body of a POST to your TSA with
    /// `Content-Type: application/timestamp-query`. A thrown error (or an empty answer) fails the
    /// NexPDF call with "TSA callback failed (code N)". `fn` runs on the thread that called
    /// NexPDF, may run on several threads at once, and must not call `setTsaCallback` /
    /// `clearTsaCallback`. Replaces any earlier callback.
    static func setTsaCallback(_ fn: @escaping (Data) throws -> Data) {
        TsaRegistry.set(TsaBox(fn))
    }

    /// Unregisters the callback: time-stamps need `tsa_url` again.
    static func clearTsaCallback() {
        TsaRegistry.set(nil)
    }
}

/// The user's function; its address is the C `user_data`.
final class TsaBox {
    let fn: (Data) throws -> Data
    init(_ fn: @escaping (Data) throws -> Data) { self.fn = fn }
}

enum TsaRegistry {
    /// The registered box, retained while registered.
    private static var current: Unmanaged<TsaBox>?
    private static let lock = NSLock()
    private static let answerKey = "com.nexdevit.nexpdf.tsa.answer"

    static func set(_ box: TsaBox?) {
        lock.lock()
        let old = current
        current = box.map { Unmanaged.passRetained($0) }
        if let current {
            nexpdf_set_tsa_callback(tsaTrampoline, current.toOpaque())
        } else {
            nexpdf_set_tsa_callback(nil, nil)
        }
        lock.unlock()
        old?.release()
    }

    /// The box for `userData` if it is still the registered one (a call that started before a
    /// replace may hold the old address), retained for the call.
    static func box(_ userData: UnsafeMutableRawPointer?) -> TsaBox? {
        lock.lock()
        defer { lock.unlock() }
        guard let current, let userData, current.toOpaque() == userData else { return nil }
        return current.takeUnretainedValue()
    }

    /// Keeps the answer alive on this thread until its next callback (NexPDF copies it on return).
    static func keep(_ answer: Data) -> NSData {
        let kept = NSData(data: answer)
        Thread.current.threadDictionary[answerKey] = kept
        return kept
    }
}

/// Codes: 1 the function threw, 2 empty answer, 3 the callback was replaced or cleared meanwhile.
private let tsaTrampoline: NexPdfTsaCallback = { request, len, userData, outToken, outLen in
    guard let box = TsaRegistry.box(userData) else { return 3 }
    guard let outToken, let outLen else { return 2 }
    let req = request.map { Data(bytes: $0, count: len) } ?? Data()
    let answer: Data
    do {
        answer = try box.fn(req)
    } catch {
        return 1
    }
    if answer.isEmpty { return 2 }
    let kept = TsaRegistry.keep(answer)
    outToken.pointee = kept.bytes.assumingMemoryBound(to: UInt8.self)
    outLen.pointee = kept.length
    return 0
}
