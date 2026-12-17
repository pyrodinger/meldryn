import Foundation

extension FileHandle {
    /// Calls `got` with whatever arrives, and stops at the end. Without that, a closed pipe counts as always
    /// ready to read, and listening to it keeps a whole processor core busy for as long as the app is open.
    func follow(_ got: @escaping (Data) -> Void) {
        readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil } else { got(data) }
        }
    }
}
