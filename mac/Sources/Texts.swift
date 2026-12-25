import Foundation

/// The interface texts are only in Resources/<language>.lproj/Localizable.strings: macOS
/// chooses the language. mac/build.sh checks that no language is missing one.
package func tr(_ key: String, _ arguments: any CVarArg...) -> String {
    String(format: NSLocalizedString(key, comment: ""), arguments: arguments)
}

/// A text that exists only for some programs: nil if it's missing.
func tr(ifPresent key: String, _ arguments: any CVarArg...) -> String? {
    let text = NSLocalizedString(key, comment: "")
    return text == key ? nil : String(format: text, arguments: arguments)
}
