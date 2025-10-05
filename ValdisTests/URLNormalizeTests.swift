//
//  URLNormalizeTests.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//


import XCTest
@testable import Valdis

final class URLNormalizeTests: XCTestCase {
    // Добавляет схему если её нет
    func testAddsDefaultScheme() {
        XCTAssertEqual("127.0.0.1:11434".normalizedURL(), "http://127.0.0.1:11434")
        XCTAssertEqual("/api".normalizedURL(), "http://localhost/api")
        XCTAssertEqual(":11434".normalizedURL(), "http://localhost:11434")
    }
    
    // Сохраняет https, если он уже есть
    func testPreservesHttpsScheme() {
        XCTAssertEqual("https://localhost/api/v1".normalizedURL(),
                       "https://localhost/api/v1")
    }
    
    // Сохраняет loopback-хосты (localhost, ::1, 127.0.0.1)
    func testLoopbackPreservation() {
        XCTAssertEqual("localhost:11434".normalizedURL(),
                       "http://localhost:11434")
        XCTAssertEqual("http://[::1]:11434/api/".normalizedURL(),
                       "http://[::1]:11434/api/") // но в непустом пути "/" сохраняем
    }
    
    // Схлопывает повторные слэши, но путь сохраняет
    func testCollapsesDuplicateSlashesKeepsPath() {
        XCTAssertEqual("127.0.0.1//api//".normalizedURL(),
                       "http://127.0.0.1/api/")
        XCTAssertEqual("http://localhost//a///b////c".normalizedURL(),
                       "http://localhost/a/b/c")
    }
    
    // Сохраняет query и fragment
    func testKeepsQueryAndFragment() {
        XCTAssertEqual("localhost/api?x=1#top".normalizedURL(),
                       "http://localhost/api?x=1#top")
    }
    
    // Тримминг пробелов
    func testTrimsWhitespace() {
        XCTAssertEqual("   localhost:11434   ".normalizedURL(),
                       "http://localhost:11434")
    }
    
    func testNormalizeURLWithEmptyHost() {
        XCTAssertEqual("http://:11434".normalizedURL(), "http://localhost:11434")
        XCTAssertEqual("http://:11434/path".normalizedURL(), "http://localhost:11434/path")
    }
}
