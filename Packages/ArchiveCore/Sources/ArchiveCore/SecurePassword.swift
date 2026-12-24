import Foundation

/// 仅驻留内存的密码容器：清零时覆写底层字节，deinit 也会清零，避免明文长期留在堆上。
/// 传给 7zz stdin 时仍会产生一份临时 Swift String，但使用完毕即释放。
public final class SecurePassword: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: [UInt8]

    public init(_ string: String) {
        self.bytes = Array(string.utf8)
    }

    public init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    deinit { zeroize() }

    public var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return bytes.isEmpty
    }

    public var byteCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return bytes.count
    }

    /// 仅在需要送入 7zz stdin 时取出明文；调用方应尽快不再持有返回值。
    public func reveal() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: bytes, as: UTF8.self)
    }

    public func zeroize() {
        lock.lock()
        defer { lock.unlock() }
        for index in bytes.indices { bytes[index] = 0 }
        bytes.removeAll(keepingCapacity: false)
    }

    /// 常量时间比较，避免按前缀提前返回泄露密码内容。
    public func matches(_ other: SecurePassword) -> Bool {
        lock.lock()
        let lhs = bytes
        lock.unlock()
        let rhs = other.lock.withLock { other.bytes }
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for index in lhs.indices { diff |= lhs[index] ^ rhs[index] }
        return diff == 0
    }
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}

/// 会话级内存密码库：按路径记住本次会话已验证的密码，支持跨归档自动重试，绝不落盘。
public final class PasswordSessionStore: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(url: URL, password: SecurePassword)] = []
    public static let maximumEntries = 8

    public init() {}

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    /// 优先返回该归档的最近密码；没有精确匹配时按最近使用顺序尝试其他归档的密码。
    public func candidates(for url: URL) -> [SecurePassword] {
        lock.lock()
        defer { lock.unlock() }
        let standardized = url.standardizedFileURL
        return entries
            .sorted { a, b in
                let aExact = a.url.standardizedFileURL == standardized
                let bExact = b.url.standardizedFileURL == standardized
                return aExact && !bExact
            }
            .map(\.password)
    }

    public func remember(_ password: SecurePassword, for url: URL) {
        guard !password.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        let standardized = url.standardizedFileURL
        entries.removeAll {
            $0.url.standardizedFileURL == standardized || $0.password.matches(password)
        }
        entries.insert((standardized, password), at: 0)
        while entries.count > Self.maximumEntries {
            let dropped = entries.removeLast()
            dropped.password.zeroize()
        }
    }

    public func forget(_ password: SecurePassword?, for url: URL) {
        lock.lock()
        defer { lock.unlock() }
        let standardized = url.standardizedFileURL
        entries.removeAll { entry in
            guard entry.url.standardizedFileURL == standardized else { return false }
            if let password { return entry.password.matches(password) }
            return true
        }
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        for entry in entries { entry.password.zeroize() }
        entries.removeAll()
    }
}
