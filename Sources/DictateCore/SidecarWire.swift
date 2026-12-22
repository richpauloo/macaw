import Foundation

/// The protocol between Macaw and its Python helper (Resources/macaw-engine.py).
///
/// Request (Macaw → helper, stdin): a 4-byte little-endian header length, the header
/// as JSON `{"id":n,"samples":count,"language":"en","mode":"clean"}`, then `count`
/// float32 little-endian samples at 16 kHz mono.
/// Reply (helper → Macaw, stdout): one JSON line, `{"id":n,"text":"..."}` or
/// `{"id":n,"error":"..."}`. On start the helper first says `{"ready":true,...}`.
public enum SidecarWire {
    /// Longest reply line accepted.
    public static let maxLine = 1 << 20

    public static func request(id: Int, samples: [Float], language: String, mode: String) -> Data {
        let header: [String: Any] = ["id": id, "samples": samples.count, "language": language, "mode": mode]
        let json = try! JSONSerialization.data(withJSONObject: header, options: [.sortedKeys])
        var out = Data(capacity: 4 + json.count + samples.count * 4)
        var len = UInt32(json.count).littleEndian
        withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
        out.append(json)
        samples.withUnsafeBufferPointer { buf in
            // Apple Silicon is little-endian, as the wire format is.
            out.append(UnsafeBufferPointer(start: UnsafeRawPointer(buf.baseAddress!).assumingMemoryBound(to: UInt8.self),
                                           count: buf.count * 4))
        }
        return out
    }

    public enum Reply: Equatable {
        case ready(device: String, model: String)
        case text(id: Int, text: String)
        case error(id: Int?, message: String)
        case garbage
    }

    public static func parse(_ line: Data) -> Reply {
        guard line.count <= maxLine,
              let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return .garbage }
        if obj["ready"] as? Bool == true {
            return .ready(device: obj["device"] as? String ?? "?", model: obj["model"] as? String ?? "?")
        }
        let id = (obj["id"] as? NSNumber)?.intValue
        if let message = obj["error"] as? String { return .error(id: id, message: message) }
        if let id, let text = obj["text"] as? String { return .text(id: id, text: text) }
        return .garbage
    }
}
