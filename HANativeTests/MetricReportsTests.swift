import Foundation
import Testing
@testable import HANative

@Suite struct MetricReportsTests {
    let header = try! JSONSerialization.data(withJSONObject: ["kind": "diagnostics", "begin": 1.0, "end": 2.0,
                                                              "summary": "1 hang \"x\""], options: [.sortedKeys])

    @Test func wrapsThePayloadAsItIs() throws {
        let data = MetricReports.wrap(header, Data(#"{"a":[1,2]}"#.utf8))
        let j = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(j["kind"] as? String == "diagnostics" && j["summary"] as? String == "1 hang \"x\"")
        #expect((j["payload"] as? [String: Any])?["a"] as? [Int] == [1, 2])
    }

    @Test func emptyPayloadIsAnEmptyObject() throws {
        let j = try #require(try JSONSerialization.jsonObject(with: MetricReports.wrap(header, Data())) as? [String: Any])
        #expect((j["payload"] as? [String: Any])?.isEmpty == true)
    }

    /// Call stack trees nest hundreds of levels deep: wrapping must not walk them (it overflowed MetricKit's stack).
    @Test func deepPayloadOnASmallStack() async {
        let depth = 5_000
        let payload = Data((String(repeating: #"{"subFrames":["#, count: depth) + String(repeating: "]}", count: depth)).utf8)
        let size = await withCheckedContinuation { (c: CheckedContinuation<Int, Never>) in
            let t = Thread { c.resume(returning: MetricReports.wrap(header, payload).count) }
            t.stackSize = 64 * 1024
            t.start()
        }
        #expect(size == header.count - 1 + #","payload":"#.utf8.count + payload.count + 1)
    }
}
