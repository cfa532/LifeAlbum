import Foundation

/// UI messages only: never pass protocol identifiers or persisted paths here.
func L(_ key: String, _ arguments: Any...) -> String {
    let text = NSLocalizedString(key, bundle: .main, value: key, comment: "")
    guard !arguments.isEmpty,
          let pattern = try? NSRegularExpression(pattern: #"\{(\d+)\}"#) else { return text }
    let source = text as NSString
    var result = text
    // Replace from the end so arguments containing braces remain literal data.
    for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
        guard let index = Int(source.substring(with: match.range(at: 1))), arguments.indices.contains(index),
              let range = Range(match.range, in: result) else { continue }
        result.replaceSubrange(range, with: String(describing: arguments[index]))
    }
    return result
}
