import Foundation

public enum ArchiveListParser {
    public static func parse(_ output: String) throws -> [ArchiveEntry] {
        let normalized = output.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let records = normalized.components(separatedBy: "\n\n").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var entries: [ArchiveEntry] = []
        var seenPaths = Set<String>()

        for record in records {
            var fields: [String: String] = [:]
            for rawLine in record.split(separator: "\n", omittingEmptySubsequences: false) {
                guard let separator = rawLine.firstIndex(of: "=") else { continue }
                let key = String(rawLine[..<separator]).trimmingCharacters(in: .whitespaces)
                var value = String(rawLine[rawLine.index(after: separator)...])
                if key == "Path" {
                    if value.hasPrefix(" ") { value.removeFirst() }
                } else {
                    value = value.trimmingCharacters(in: .whitespaces)
                }
                if fields.updateValue(value, forKey: key) != nil {
                    throw ArchiveError.invalidListing
                }
            }

            guard let rawPath = fields["Path"], !rawPath.isEmpty else { continue }
            var path = rawPath
            if path.hasSuffix("/") { path.removeLast() }
            guard !path.isEmpty else { continue }
            guard seenPaths.insert(path).inserted else { throw ArchiveError.duplicatePath(path) }

            let isDirectory = fields["Folder"] == "+" || rawPath.hasSuffix("/")
            let size = UInt64(fields["Size"] ?? "0") ?? 0
            let compressedSize = UInt64(fields["Packed Size"] ?? "") ?? nil
            let modifiedDate = Self.parseDate(fields["Modified"] ?? "")
            let isEncrypted = fields["Encrypted"] == "+"
            let method = fields["Method"]
            let attributes = fields["Attributes"]

            entries.append(
                ArchiveEntry(
                    path: path,
                    isDirectory: isDirectory,
                    size: size,
                    compressedSize: compressedSize,
                    modifiedDate: modifiedDate,
                    isEncrypted: isEncrypted,
                    method: method,
                    attributes: attributes
                )
            )
        }

        guard !entries.isEmpty else { throw ArchiveError.emptyArchive }
        return entries
    }

    private static func parseDate(_ value: String) -> Date? {
        guard !value.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSS"
        return formatter.date(from: value)
    }
}
