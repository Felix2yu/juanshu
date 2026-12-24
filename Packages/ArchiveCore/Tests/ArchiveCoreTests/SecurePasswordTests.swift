import Foundation
import Testing
@testable import ArchiveCore

struct SecurePasswordTests {
    @Test func zeroizeClearsStorageAndRevealsEmpty() {
        let secret = SecurePassword("s3cret-pass")
        #expect(secret.reveal() == "s3cret-pass")
        #expect(secret.byteCount == 11)
        secret.zeroize()
        #expect(secret.isEmpty)
        #expect(secret.reveal() == "")
    }

    @Test func constantTimeMatch() {
        let a = SecurePassword("same-password")
        let b = SecurePassword("same-password")
        let c = SecurePassword("same-passworX")
        #expect(a.matches(b))
        #expect(!a.matches(c))
    }

    @Test func sessionStorePrefersExactArchiveAndEvictsOldest() {
        let store = PasswordSessionStore()
        let urlA = URL(fileURLWithPath: "/tmp/a.zip")
        let urlB = URL(fileURLWithPath: "/tmp/b.7z")
        let pwA = SecurePassword("pw-a")
        let pwB = SecurePassword("pw-b")
        store.remember(pwA, for: urlA)
        store.remember(pwB, for: urlB)
        let candidates = store.candidates(for: urlA)
        #expect(candidates.count == 2)
        #expect(candidates[0].matches(pwA))
        #expect(candidates[1].matches(pwB))

        store.forget(pwA, for: urlA)
        #expect(store.count == 1)
        #expect(store.candidates(for: urlB).count == 1)

        for index in 0..<(PasswordSessionStore.maximumEntries + 3) {
            store.remember(SecurePassword("pw-\(index)"), for: URL(fileURLWithPath: "/tmp/c-\(index).zip"))
        }
        #expect(store.count == PasswordSessionStore.maximumEntries)

        store.clear()
        #expect(store.count == 0)
        #expect(pwB.isEmpty)
    }
}
