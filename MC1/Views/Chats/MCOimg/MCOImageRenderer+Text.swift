import CoreText
import MC1Services
import SwiftUI

extension MCOImageRenderer {
  private static let lineHeightScale: CGFloat = 1.2
  private static let leftAlignment = 0
  private static let centerAlignment = 1

  /// Fonts and line metrics are client choices; width, alignment, colors and origin come from the document.
  static func drawText(_ text: String, origin: MCOImageV4Point, width: Int?, alignment: Int, fontSize: Int,
                       style: MCOImageV4Style, profile: Int, canvasSize: CGSize, context: inout GraphicsContext) {
    guard style.fillColor != nil || style.strokeColor != nil else { return }
    let originPoint = MCOImageGeometry.point(origin)
    guard originPoint.y < canvasSize.height else { return }

    let canvasWidth = Int(canvasSize.width)
    let resolvedWidth = width ?? max(1, min(canvasWidth, canvasWidth - origin.x))
    let areaWidth = CGFloat(resolvedWidth)
    let lineHeight = CGFloat(fontSize) * lineHeightScale
    let lines = wrappedLines(
      text,
      width: areaWidth,
      fontSize: fontSize,
      originY: originPoint.y,
      lineHeight: lineHeight,
      canvasHeight: canvasSize.height
    )
    if let fill = style.fillColor {
      context.fill(Path(CGRect(x: originPoint.x, y: originPoint.y, width: areaWidth, height: lineHeight * CGFloat(lines.count))),
                   with: .color(color(fill, profile: profile)))
    }
    guard let stroke = style.strokeColor else { return }
    let strokeColor = color(stroke, profile: profile)
    for (index, line) in lines.enumerated() {
      guard !line.isEmpty else { continue }
      let resolved = context.resolve(Text(line).font(.system(size: CGFloat(fontSize))).foregroundColor(strokeColor))
      let offset: CGFloat
      if alignment == leftAlignment {
        offset = 0
      } else {
        let measured = resolved.measure(in: CGSize(width: areaWidth, height: CGFloat.greatestFiniteMagnitude))
        offset = alignment == centerAlignment ? (areaWidth - measured.width) / 2 : areaWidth - measured.width
      }
      context.draw(resolved, at: CGPoint(x: originPoint.x + offset, y: originPoint.y + CGFloat(index) * lineHeight), anchor: .topLeading)
    }
  }

  static func wrappedLines(
    _ text: String,
    width: CGFloat,
    fontSize: Int,
    originY: CGFloat = 0,
    lineHeight: CGFloat? = nil,
    canvasHeight: CGFloat = .greatestFiniteMagnitude
  ) -> [String] {
    let effectiveLineHeight = lineHeight ?? CGFloat(fontSize) * lineHeightScale
    let font = CTFontCreateUIFontForLanguage(.system, CGFloat(fontSize), nil)
      ?? CTFontCreateWithName("Helvetica" as CFString, CGFloat(fontSize), nil)
    let attributes: [NSAttributedString.Key: Any] = [
      NSAttributedString.Key(kCTFontAttributeName as String): font,
    ]
    var lines: [String] = []
    for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false) {
      guard originY + CGFloat(lines.count) * effectiveLineHeight < canvasHeight else { break }
      if paragraph.isEmpty {
        lines.append("")
        continue
      }
      let paragraphString = String(paragraph)
      let nsParagraph = paragraphString as NSString
      let length = nsParagraph.length
      let attributed = NSAttributedString(string: paragraphString, attributes: attributes)
      guard let typesetter = CTTypesetterCreateWithAttributedStringAndOptions(attributed, nil) else {
        return lines
      }
      var offset = 0
      while offset < length, originY + CGFloat(lines.count) * effectiveLineHeight < canvasHeight {
        let breakCount = CTTypesetterSuggestClusterBreak(typesetter, offset, Double(width))
        guard breakCount > 0 else { break }
        let step = min(breakCount, length - offset)
        lines.append(nsParagraph.substring(with: NSRange(location: offset, length: step)))
        offset += step
      }
    }
    return lines
  }
}
