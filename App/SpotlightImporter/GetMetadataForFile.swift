import CoreServices
import Foundation

// The Metadata framework does not expose a Swift module in the macOS SDK.
// These are the raw schema key names; kMDItemNumberOfItems is a custom
// schema key rather than an exported symbol in current SDK headers.
private let juanshuNumberOfItemsKey = "kMDItemNumberOfItems"
private let juanshuTextContentKey = "kMDItemTextContent"
private let juanshuKindKey = "kMDItemKind"

/// Legacy Spotlight importer entry point, exported with the exact C ABI name
/// expected by mdimport. The bundle must be packaged as an .mdimporter.
@_cdecl("GetMetadataForFile")
public func getMetadataForFile(
    _ thisInterface: UnsafeMutableRawPointer,
    _ attributes: CFMutableDictionary,
    _ contentTypeUTI: CFString,
    _ pathToFile: CFString
) -> Bool {
    let archiveURL = URL(fileURLWithPath: String(pathToFile))
    do {
        let preview = try ArchivePreviewBuilder.makePreview(at: archiveURL)
        setValue(NSNumber(value: preview.entryCount), forKey: juanshuNumberOfItemsKey, in: attributes)
        setValue(preview.paths.joined(separator: "\n") as NSString, forKey: juanshuTextContentKey, in: attributes)
        setValue("\(preview.formatName) 归档" as NSString, forKey: juanshuKindKey, in: attributes)
        return true
    } catch {
        // Do not publish partial metadata: a missing tool, password-protected
        // archive, corrupt file, or oversized listing is an import failure.
        return false
    }
}

private func setValue(
    _ value: AnyObject,
    forKey key: String,
    in dictionary: CFMutableDictionary
) {
    // Keep the bridged key alive until CFDictionarySetValue has retained it.
    let keyObject = key as NSString
    let keyPointer = Unmanaged.passUnretained(keyObject).toOpaque()
    CFDictionarySetValue(dictionary, keyPointer, Unmanaged.passUnretained(value).toOpaque())
}
