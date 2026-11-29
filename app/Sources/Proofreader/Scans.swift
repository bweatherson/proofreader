import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Renders page scans from the project's PDFs.
///
/// Scan PDFs (HathiTrust, Google Books, the Internet Archive) hold one large
/// image per page, often with a watermark or library stamp drawn around it. With
/// the project setting "scanCrop": "largest-image" (the default) only the area of
/// the page's largest image is shown, which leaves those stamps out.
final class ScanRenderer {
    static let normalWidth = 1700
    static let zoomWidth = 3400

    private var docs: [String: CGPDFDocument] = [:]
    private var crops: [String: CGRect] = [:]
    private let cache = NSCache<NSString, NSData>()
    private let lock = NSLock()

    init() { cache.countLimit = 24 }

    func png(project: Project, key: String, full: Bool) throws -> Data {
        guard let loc = project.location(of: key) else { throw ProofError("No scan is listed for page \(key).") }
        guard let vol = project.volume(loc.volume), let url = vol.scan else {
            throw ProofError("The project has no scan file for volume \(loc.volume).")
        }
        let cacheKey = "\(url.path)|\(loc.pdfPage)|\(full)" as NSString
        if let hit = cache.object(forKey: cacheKey) { return hit as Data }

        lock.lock(); defer { lock.unlock() }
        let doc: CGPDFDocument
        if let d = docs[url.path] { doc = d } else {
            guard let d = CGPDFDocument(url as CFURL) else {
                throw ProofError("Couldn't open the scan file “\(url.lastPathComponent)”.")
            }
            docs[url.path] = d
            doc = d
        }
        guard let page = doc.page(at: loc.pdfPage) else {
            throw ProofError("“\(url.lastPathComponent)” has no page \(loc.pdfPage).")
        }
        let box = page.getBoxRect(.cropBox)
        var crop = box
        if project.scanCrop == "largest-image" {
            let ck = "\(url.path)|\(loc.pdfPage)"
            if let c = crops[ck] { crop = c } else {
                let img = ImageFinder.largestImage(on: page).intersection(box)
                // only crop when one image covers a good part of the page
                if !img.isNull && img.width * img.height > 0.25 * box.width * box.height { crop = img }
                crops[ck] = crop
            }
        }
        guard let image = render(page, crop: crop, width: full ? ScanRenderer.zoomWidth : ScanRenderer.normalWidth),
              let data = encodePNG(image) else {
            throw ProofError("Couldn't draw PDF page \(loc.pdfPage).")
        }
        cache.setObject(data as NSData, forKey: cacheKey)
        return data
    }

    /// Draws `crop` (in PDF points) `width` pixels wide. A page with a /Rotate
    /// setting is drawn whole, turned the way a PDF viewer shows it.
    private func render(_ page: CGPDFPage, crop: CGRect, width: Int) -> CGImage? {
        let angle = ((page.rotationAngle % 360) + 360) % 360
        let quarterTurn = angle == 90 || angle == 270
        let (bw, bh) = quarterTurn ? (crop.height, crop.width) : (crop.width, crop.height)
        let scale = CGFloat(width) / bw
        let w = width, h = Int((bh * scale).rounded())
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpaceCreateDeviceGray(),
                                                bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        // centre the crop, turn it clockwise by the page's rotation, and scale it
        ctx.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
        ctx.rotate(by: -CGFloat(angle) * .pi / 180)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -crop.midX, y: -crop.midY)
        ctx.clip(to: crop)
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }

    private func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}

/// Finds where a PDF page draws its largest image, by following the graphics
/// state (q, Q, cm) through the page's content stream and any forms it uses.
private final class ImageFinder {
    var ctm: [CGAffineTransform] = [.identity]
    var best = CGRect.null
    var bestArea: CGFloat = 0
    var depth = 0
    let table: CGPDFOperatorTableRef

    static func largestImage(on page: CGPDFPage) -> CGRect {
        let f = ImageFinder()
        let cs = CGPDFContentStreamCreateWithPage(page)
        f.scan(cs)
        CGPDFContentStreamRelease(cs)
        return f.best
    }

    private init() {
        table = CGPDFOperatorTableCreate()!
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            let f = ImageFinder.from(info)
            f.ctm.append(f.ctm.last!)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            let f = ImageFinder.from(info)
            if f.ctm.count > 1 { f.ctm.removeLast() }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            let f = ImageFinder.from(info)
            var v = [CGPDFReal](repeating: 0, count: 6)
            for i in stride(from: 5, through: 0, by: -1) {
                if !CGPDFScannerPopNumber(scanner, &v[i]) { return }
            }
            let m = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
            f.ctm[f.ctm.count - 1] = m.concatenating(f.ctm.last!)
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            let f = ImageFinder.from(info)
            var namePtr: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &namePtr), let name = namePtr else { return }
            let cs = CGPDFScannerGetContentStream(scanner)
            guard let obj = CGPDFContentStreamGetResource(cs, "XObject", name) else { return }
            var streamRef: CGPDFStreamRef?
            guard CGPDFObjectGetValue(obj, .stream, &streamRef), let stream = streamRef,
                  let dict = CGPDFStreamGetDictionary(stream) else { return }
            var subPtr: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dict, "Subtype", &subPtr), let sub = subPtr else { return }
            switch String(cString: sub) {
            case "Image":
                let r = CGRect(x: 0, y: 0, width: 1, height: 1).applying(f.ctm.last!)
                if r.width * r.height > f.bestArea { f.bestArea = r.width * r.height; f.best = r }
            case "Form" where f.depth < 3:
                var m = CGAffineTransform.identity
                var arrRef: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(dict, "Matrix", &arrRef), let arr = arrRef, CGPDFArrayGetCount(arr) == 6 {
                    var v = [CGPDFReal](repeating: 0, count: 6)
                    for i in 0..<6 { _ = CGPDFArrayGetNumber(arr, i, &v[i]) }
                    m = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
                }
                var resRef: CGPDFDictionaryRef?
                _ = CGPDFDictionaryGetDictionary(dict, "Resources", &resRef)
                let child = CGPDFContentStreamCreateWithStream(stream, resRef ?? dict, cs)
                f.ctm.append(m.concatenating(f.ctm.last!))
                f.depth += 1
                f.scan(child)
                f.depth -= 1
                f.ctm.removeLast()
                CGPDFContentStreamRelease(child)
            default:
                break
            }
        }
    }

    deinit { CGPDFOperatorTableRelease(table) }

    static func from(_ info: UnsafeMutableRawPointer?) -> ImageFinder {
        Unmanaged<ImageFinder>.fromOpaque(info!).takeUnretainedValue()
    }

    func scan(_ cs: CGPDFContentStreamRef) {
        let sc = CGPDFScannerCreate(cs, table, Unmanaged.passUnretained(self).toOpaque())
        CGPDFScannerScan(sc)
        CGPDFScannerRelease(sc)
    }
}
