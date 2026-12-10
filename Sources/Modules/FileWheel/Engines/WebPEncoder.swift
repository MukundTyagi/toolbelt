import AppKit
import SDWebImage
import SDWebImageWebPCoder

/// ImageIO reads WebP but can't write it; libwebp (via SDWebImageWebPCoder, MIT/BSD) fills the gap.
enum WebPEncoder {
    static func data(_ image: CGImage, quality: Double) throws -> Data {
        let ns = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        guard let data = SDImageWebPCoder.shared.encodedData(with: ns, format: .webP,
                                                             options: [.encodeCompressionQuality: quality]) else {
            throw ImageEngine.Failure.cannotWrite("WebP")
        }
        return data
    }

    static func write(_ image: CGImage, to url: URL, quality: Double) throws {
        try data(image, quality: quality).write(to: url, options: .withoutOverwriting)
    }
}
