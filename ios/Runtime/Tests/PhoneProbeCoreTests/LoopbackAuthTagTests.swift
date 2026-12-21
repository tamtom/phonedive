import Foundation
import PhoneProbeCore
import XCTest

final class LoopbackAuthTagTests: XCTestCase {
    func testSipHash24OfficialReferenceVector() {
        // Official Aumasson & Bernstein SipHash-2-4 test vector (15 bytes: 0x00..0x0e).
        let k0: UInt64 = 0x0706_0504_0302_0100
        let k1: UInt64 = 0x0f0e_0d0c_0b0a_0908
        let msg = Data((0..<15).map { UInt8($0) })
        let hash = LoopbackAuthTag.sipHash24(key0: k0, key1: k1, message: msg)
        XCTAssertEqual(hash, 0xa129_ca61_49be_45e5)
    }

    func testComputeReturnsSixDeterministicBytes() {
        let irk = Data(repeating: 0x02, count: 16)
        let uuid = "2C59A560-57EB-48FA-8287-482A30ADE1A1"
        let tagA = LoopbackAuthTag.compute(alternateIRK: irk, serviceIdentifier: uuid)
        let tagB = LoopbackAuthTag.compute(alternateIRK: irk, serviceIdentifier: uuid)
        XCTAssertEqual(tagA.count, 6)
        XCTAssertEqual(tagA, tagB)
        let tagOther = LoopbackAuthTag.compute(alternateIRK: irk, serviceIdentifier: "00000000-0000-0000-0000-000000000000")
        XCTAssertNotEqual(tagA, tagOther)
    }
}
