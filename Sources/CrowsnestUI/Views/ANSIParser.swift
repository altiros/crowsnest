import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Converts ANSI SGR escape sequences, optional `[pod]` prefixes, and search/regex highlights into `NSAttributedString`.
enum ANSIParser {
    private static let ansiPattern = try! NSRegularExpression(pattern: "\u{1B}\\[([0-9;]*)([A-Za-z])")

    /// Strips all ANSI CSI escape sequences (used for copying/exporting plain logs).
    static func strip(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return ansiPattern.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    private static let podPalette: [PlatformColor] = [
        .systemBlue, .systemGreen, .systemOrange, .systemPurple,
        .systemTeal, .systemPink, .systemIndigo, .systemBrown,
    ]

    static func podColor(for name: String) -> PlatformColor {
        var hash: UInt64 = 14695981039346656037
        for byte in name.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return podPalette[Int(hash % UInt64(podPalette.count))]
    }

    /// Renders log text with ANSI colors, optional `[pod-name] ` prefix tinting, and optional search/regex highlighting.
    static func render(_ text: String, highlightQuery: String = "", useRegex: Bool = false, colorizePodPrefixes: Bool = false) -> NSAttributedString {
        #if os(macOS)
        let baseFont = PlatformFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize + 1, weight: .regular)
        let boldFont = PlatformFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize + 1, weight: .bold)
        let defaultColor = PlatformColor.labelColor
        let mutedColor = PlatformColor.secondaryLabelColor
        #else
        let baseFont = PlatformFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let boldFont = PlatformFont.monospacedSystemFont(ofSize: 13, weight: .bold)
        let defaultColor = PlatformColor.label
        let mutedColor = PlatformColor.secondaryLabel
        #endif

        let result = NSMutableAttributedString()
        let nsText = text as NSString
        let matches = ansiPattern.matches(in: text, range: NSRange(location: 0, length: nsText.length))

        var currentColor = defaultColor
        var isBold = false
        var isDim = false
        var cursor = 0

        func currentAttrs() -> [NSAttributedString.Key: Any] {
            [
                .font: isBold ? boldFont : baseFont,
                .foregroundColor: isDim ? currentColor.withAlphaComponent(0.6) : currentColor,
            ]
        }

        for match in matches {
            if match.range.location > cursor {
                let segment = nsText.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                result.append(NSAttributedString(string: segment, attributes: currentAttrs()))
            }
            let command = nsText.substring(with: match.range(at: 2))
            if command == "m" {
                let rawCodes = nsText.substring(with: match.range(at: 1))
                let codes = rawCodes.isEmpty ? [0] : rawCodes.split(separator: ";").compactMap { Int($0) }
                for code in codes {
                    switch code {
                    case 0:
                        currentColor = defaultColor; isBold = false; isDim = false
                    case 1: isBold = true
                    case 2: isDim = true
                    case 22: isBold = false; isDim = false
                    case 39: currentColor = defaultColor
                    case 30, 90: currentColor = mutedColor
                    case 31, 91: currentColor = .systemRed
                    case 32, 92: currentColor = .systemGreen
                    case 33, 93: currentColor = .systemYellow
                    case 34, 94: currentColor = .systemBlue
                    case 35, 95: currentColor = .systemPurple
                    case 36, 96: currentColor = .systemTeal
                    case 37, 97: currentColor = defaultColor
                    default: break
                    }
                }
            }
            cursor = NSMaxRange(match.range)
        }

        if cursor < nsText.length {
            let tail = nsText.substring(from: cursor)
            result.append(NSAttributedString(string: tail, attributes: currentAttrs()))
        }

        let plain = result.string as NSString

        if colorizePodPrefixes, plain.length > 0 {
            if let prefixRegex = try? NSRegularExpression(pattern: "(?m)^\\[([^\\]]+)\\] ") {
                for m in prefixRegex.matches(in: result.string, range: NSRange(location: 0, length: plain.length)) {
                    let podName = plain.substring(with: m.range(at: 1))
                    result.addAttributes([
                        .foregroundColor: podColor(for: podName),
                        .font: boldFont,
                    ], range: m.range)
                }
            }
        }

        let trimmed = highlightQuery.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, plain.length > 0 {
            let highlightColor = PlatformColor.systemYellow.withAlphaComponent(0.35)
            if useRegex {
                if let re = try? NSRegularExpression(pattern: trimmed, options: [.caseInsensitive]) {
                    for m in re.matches(in: result.string, range: NSRange(location: 0, length: plain.length)) where m.range.length > 0 {
                        result.addAttribute(.backgroundColor, value: highlightColor, range: m.range)
                    }
                }
            } else {
                var searchRange = NSRange(location: 0, length: plain.length)
                while searchRange.length > 0 {
                    let found = plain.range(of: trimmed, options: [.caseInsensitive], range: searchRange)
                    guard found.location != NSNotFound else { break }
                    result.addAttribute(.backgroundColor, value: highlightColor, range: found)
                    let next = NSMaxRange(found)
                    searchRange = NSRange(location: next, length: plain.length - next)
                }
            }
        }

        return result
    }
}
