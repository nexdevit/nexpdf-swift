/// Tells e-book / comic ZIPs (for `nexpdf_open_ebook`) from Office files, by entry names only.
enum ZipKind {
    static func isZip(_ d: [UInt8]) -> Bool { d.starts(with: [0x50, 0x4B, 0x03, 0x04]) }

    /// EPUB, zipped FictionBook, XPS/OpenXPS, or a CBZ holding only pictures.
    static func isEbook(_ d: [UInt8]) -> Bool {
        guard isZip(d), d.count >= 30 else { return false }
        let n = u16(d, 26), x = u16(d, 28)
        if 30 + n + x + 20 <= d.count, String(decoding: d[30..<30 + n], as: UTF8.self) == "mimetype",
           String(decoding: d[(30 + n + x)..<(30 + n + x + 20)], as: UTF8.self) == "application/epub+zip" { return true }
        var pictures = 0, others = 0
        for name in names(d) {
            let k = name.lowercased()
            if k == "meta-inf/container.xml" || k.hasSuffix(".fb2") || k.hasSuffix(".fdseq") || k.hasSuffix(".fpage") || k.contains(".fpage/") { return true }
            if k.hasSuffix("/") || k.hasPrefix("__macosx/") || k == "comicinfo.xml" || k.hasSuffix(".ds_store") || k.hasSuffix("thumbs.db") { continue }
            if [".jpg", ".jpeg", ".png", ".tif", ".tiff"].contains(where: { k.hasSuffix($0) }) { pictures += 1 } else { others += 1 }
        }
        return pictures > 0 && others == 0
    }

    /// Entry names from the central directory; empty when it cannot be found.
    static func names(_ d: [UInt8]) -> [String] {
        guard d.count >= 22 else { return [] }
        var eocd = -1
        var i = d.count - 22
        while i >= 0 && i >= d.count - 22 - 0xFFFF {
            if d[i] == 0x50 && d[i + 1] == 0x4B && d[i + 2] == 5 && d[i + 3] == 6 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { return [] }
        var count = u16(d, eocd + 10)
        var p = u16(d, eocd + 16) | u16(d, eocd + 18) << 16
        var out: [String] = []
        while count > 0 && p + 46 <= d.count && d[p] == 0x50 && d[p + 1] == 0x4B && d[p + 2] == 1 && d[p + 3] == 2 {
            let n = u16(d, p + 28), x = u16(d, p + 30), c = u16(d, p + 32)
            guard p + 46 + n <= d.count else { break }
            out.append(String(decoding: d[(p + 46)..<(p + 46 + n)], as: UTF8.self))
            p += 46 + n + x + c
            count -= 1
        }
        return out
    }

    private static func u16(_ d: [UInt8], _ i: Int) -> Int { Int(d[i]) | Int(d[i + 1]) << 8 }
}
