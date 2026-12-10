import CoreImage
import UniformTypeIdentifiers
import Vision

enum VisionEngine {
    /// Recognised text, top-to-bottom.
    static func recognizeText(in url: URL) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let handler = VNImageRequestHandler(url: url)
        try handler.perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: "\n")
    }

    /// Lifts the subject(s) off the background (the same model as Photos'
    /// "Copy Subject") and writes a transparent PNG.
    static func removeBackground(_ url: URL) throws -> URL {
        let src = try ImageEngine.source(url)
        let image = try ImageEngine.orientedImage(src)
        let handler = VNImageRequestHandler(cgImage: image)
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let result = request.results?.first, !result.allInstances.isEmpty else {
            throw ActionError.failed("Couldn't find a subject to cut out.")
        }
        let buffer = try result.generateMaskedImage(ofInstances: result.allInstances, from: handler,
                                                    croppedToInstancesExtent: false)
        let ci = CIImage(cvPixelBuffer: buffer)
        let context = CIContext()
        guard let cg = context.createCGImage(ci, from: ci.extent, format: .RGBA8,
                                             colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else {
            throw ActionError.failed("Couldn't render the cut-out.")
        }
        let out = OutputNamer.url(for: url, suffix: "cutout", ext: "png")
        try ImageEngine.write(cg, properties: [:], type: UTType.png.identifier, to: out)
        return out
    }
}
