import Foundation
import ImageIO
import PDFKit

/// 预览解码前的安全上限：防止“像素洪泛”或超大页面在预览时耗尽内存。
public enum PreviewPixelLimit {
    /// 单张图片最多约 5000 万像素（RGBA 解码约占 200 MiB）。
    public static let maximumImagePixels: UInt64 = 50_000_000
    public static let maximumImageDimension: Int = 32_768
    public static let maximumPDFPages: Int = 500
    public static let maximumPDFDimension: CGFloat = 20_000
    public static let maximumPDFPagePixels: UInt64 = 100_000_000

    public static func exceedsPixelLimit(width: Int, height: Int) -> Bool {
        guard width > 0, height > 0 else { return false }
        if width > maximumImageDimension || height > maximumImageDimension { return true }
        let product = UInt64(width).multipliedReportingOverflow(by: UInt64(height))
        return product.overflow || product.partialValue > maximumImagePixels
    }

    /// 返回错误描述；图片未超限或无法读取尺寸时返回 nil（后续正常解码）。
    public static func validateImage(at url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let widthNumber = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let heightNumber = properties[kCGImagePropertyPixelHeight] as? NSNumber else {
            return nil
        }
        let width = widthNumber.intValue
        let height = heightNumber.intValue
        guard exceedsPixelLimit(width: width, height: height) else { return nil }
        return "图片尺寸过大（\(width) × \(height)），已拒绝预览；请解压后使用图像工具查看。"
    }

    public static func validatePDF(at url: URL) -> String? {
        guard let document = PDFDocument(url: url) else { return nil }
        guard document.pageCount <= maximumPDFPages else {
            return "PDF 页数过多（\(document.pageCount) 页），已拒绝预览。"
        }
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let box = page.bounds(for: .mediaBox)
            let width = abs(box.width)
            let height = abs(box.height)
            if width > maximumPDFDimension || height > maximumPDFDimension
                || exceedsPDFPageLimit(width: width, height: height) {
                return "PDF 页面尺寸过大，已拒绝预览。"
            }
        }
        return nil
    }

    private static func exceedsPDFPageLimit(width: CGFloat, height: CGFloat) -> Bool {
        guard width > 0, height > 0 else { return false }
        let product = Double(width) * Double(height)
        return product.isFinite && product > Double(maximumPDFPagePixels)
    }
}
