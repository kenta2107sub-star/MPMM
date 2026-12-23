import Security
import XCTest
@testable import MPMM

final class KeychainServiceTests: XCTestCase {
    func testSaveCreatesReadableItem() throws {
        let account = "mpmm-test-" + UUID().uuidString
        defer { KeychainService.delete(key: account) }
        try KeychainService.save(key: account, value: "first")
        XCTAssertEqual(KeychainService.load(key: account), "first")
    }

    func testOverwritePreservesExistingItemAttributes() throws {
        // NF-02: 既存項目を削除して作り直すと、この属性と更新失敗時の旧キーが失われる。
        let account = "mpmm-test-" + UUID().uuidString
        let marker = Data("test metadata".utf8)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrAccount: account
        ]
        var item = query
        item[kSecValueData] = Data("old".utf8)
        item[kSecAttrGeneric] = marker
        let inserted = SecItemAdd(item as CFDictionary, nil)
        XCTAssertEqual(inserted, errSecSuccess)
        guard inserted == errSecSuccess else { return }
        defer { KeychainService.delete(key: account) }

        try KeychainService.save(key: account, value: "replacement")
        XCTAssertEqual(KeychainService.load(key: account), "replacement")
        var lookup = query
        lookup[kSecReturnAttributes] = true
        var result: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(lookup as CFDictionary, &result), errSecSuccess)
        let attributes = try XCTUnwrap(result as? [String: Any])
        XCTAssertEqual(attributes[kSecAttrGeneric as String] as? Data, marker)
    }
}
