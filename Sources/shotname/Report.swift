import Foundation
import ImageIO
import ScreenshotNaming
import UniformTypeIdentifiers

/// 生成自包含的 HTML 对照表：缩略图以 base64 JPEG 内嵌，不引用任何外部资源。
/// 未起名的图和缩略图生成失败都作为数据写进对应行，不让整份报告失败。
func renderReport(_ results: [DryRunResult], config: ReportConfig) -> String {
    let named = results.compactMap { result -> (DryRunResult, Suggestion)? in
        guard case .named(let suggestion) = result.outcome else { return nil }
        return (result, suggestion)
    }
    // 同类原因的文字由库保证相同，直接按原因分组。
    let failureLabels = results.compactMap { result -> String? in
        guard case .unnameable(let reason) = result.outcome else { return nil }
        return reason
    }
    let nameCounts = Dictionary(grouping: named, by: \.1.name).mapValues(\.count)
    let duplicateGroups = countsDescending(nameCounts).filter { $0.count > 1 }
    let categoryCounts = countsDescending(Dictionary(grouping: named, by: \.1.category).mapValues(\.count))
    let failureCounts = countsDescending(Dictionary(grouping: failureLabels, by: { $0 }).mapValues(\.count))
    let averageSeconds = named.isEmpty
        ? "无"
        : String(format: "%.2f 秒", named.map(\.0.seconds).reduce(0, +) / Double(named.count))

    var rows = ""
    for result in results {
        let thumbnailCell: String
        do {
            let thumbnail = try jpegThumbnail(of: result.image, maxWidth: config.thumbnailWidth).base64EncodedString()
            thumbnailCell = "<img src=\"data:image/jpeg;base64,\(thumbnail)\" alt=\"\">"
        } catch {
            thumbnailCell = "<span class=\"thumb-error\">缩略图失败：\(escape("\(error)"))</span>"
        }
        let rowClass: String
        let nameCell: String
        let categoryCell: String
        let textCountCell: String
        switch result.outcome {
        case .named(let suggestion):
            let isDuplicate = nameCounts[suggestion.name]! > 1
            rowClass = isDuplicate ? "dup" : ""
            nameCell = escape(suggestion.name) + (isDuplicate ? " <span class=\"tag dup\">重名</span>" : "")
            categoryCell = escape(suggestion.category)
            textCountCell = "\(suggestion.recognizedText.count)"
        case .unnameable(let reason):
            rowClass = "failed"
            nameCell = "<span class=\"tag failed\">未起名</span> \(escape(reason))"
            categoryCell = ""
            textCountCell = ""
        }
        rows += """
        <tr class="\(rowClass)">
          <td>\(thumbnailCell)</td>
          <td>\(escape(result.image.lastPathComponent))</td>
          <td class="path">\(escape(result.image.deletingLastPathComponent().path))</td>
          <td class="name">\(nameCell)</td>
          <td>\(categoryCell)</td>
          <td class="num">\(textCountCell)</td>
          <td class="num">\(String(format: "%.2f", result.seconds))</td>
        </tr>

        """
    }

    return """
    <!doctype html>
    <html lang="zh-CN">
    <head>
    <meta charset="utf-8">
    <title>截图起名试跑报告</title>
    <style>
    body { font-family: -apple-system, "PingFang SC", sans-serif; margin: 24px; color: #222; background: #fff; }
    h1 { font-size: 20px; }
    .summary { display: flex; flex-wrap: wrap; gap: 24px; margin-bottom: 24px; }
    .summary section { border: 1px solid #ddd; border-radius: 8px; padding: 12px 16px; min-width: 180px; max-width: 480px; }
    .summary h2 { font-size: 14px; margin: 0 0 8px; color: #666; }
    .summary .big { font-size: 24px; font-weight: 600; }
    .summary ul { margin: 0; padding-left: 18px; word-break: break-all; }
    table { border-collapse: collapse; width: 100%; }
    th, td { border-bottom: 1px solid #eee; padding: 8px; text-align: left; vertical-align: top; }
    th { background: #f6f6f6; position: sticky; top: 0; }
    td img { display: block; border: 1px solid #ddd; }
    .path { color: #888; font-size: 12px; word-break: break-all; }
    .name { font-weight: 600; word-break: break-all; }
    .num { text-align: right; font-variant-numeric: tabular-nums; }
    .thumb-error { color: #c0392b; font-size: 12px; }
    tr.dup { background: #fff4e5; }
    tr.failed { background: #fdecea; }
    tr.failed .name { font-weight: 400; color: #8a1f11; }
    .tag { display: inline-block; font-size: 12px; font-weight: 400; padding: 1px 6px; border-radius: 4px; margin-right: 4px; color: #fff; }
    .tag.dup { background: #e67e00; }
    .tag.failed { background: #c0392b; }
    </style>
    </head>
    <body>
    <h1>截图起名试跑报告</h1>
    <div class="summary">
      <section><h2>总张数</h2><div class="big">\(results.count)</div></section>
      <section><h2>已起名</h2><div class="big">\(named.count)</div></section>
      <section><h2>未起名</h2><div class="big">\(failureLabels.count)</div>\(listItems(failureCounts))</section>
      <section><h2>平均每张耗时（仅已起名）</h2><div class="big">\(averageSeconds)</div></section>
      <section><h2>分类分布</h2>\(listItems(categoryCounts))</section>
      <section><h2>重名组</h2>\(listItems(duplicateGroups))</section>
    </div>
    <table>
    <thead><tr><th>缩略图</th><th>原文件名</th><th>所在文件夹</th><th>建议名 / 未起名原因</th><th>分类</th><th>识别文字数</th><th>耗时（秒）</th></tr></thead>
    <tbody>
    \(rows)</tbody>
    </table>
    </body>
    </html>

    """
}

/// 按张数从多到少排列，张数相同按名称排，保证报告顺序稳定。
private func countsDescending(_ counts: [String: Int]) -> [(label: String, count: Int)] {
    counts.map { (label: $0.key, count: $0.value) }.sorted { ($1.count, $0.label) < ($0.count, $1.label) }
}

private func listItems(_ counts: [(label: String, count: Int)]) -> String {
    counts.isEmpty
        ? "<ul><li>无</li></ul>"
        : "<ul>" + counts.map { "<li>\(escape($0.label))：\($0.count) 张</li>" }.joined() + "</ul>"
}

private struct JPEGEncodingError: Error, CustomStringConvertible {
    let description: String
}

/// 只读方式生成 JPEG 缩略图；宽度不超过 maxWidth，保持比例，不放大。
private func jpegThumbnail(of image: URL, maxWidth: Int) throws -> Data {
    let scaled = try thumbnail(of: image, maxWidth: maxWidth, maxHeight: .max)
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw JPEGEncodingError(description: "无法创建 JPEG 编码器") }
    CGImageDestinationAddImage(destination, scaled, nil)
    guard CGImageDestinationFinalize(destination) else { throw JPEGEncodingError(description: "JPEG 编码失败") }
    return data as Data
}

private func escape(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
}
