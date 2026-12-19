import Foundation

struct BiomeReadResult: Sendable {
    var sessions: [Session] = []
    var denied = false
    var unsupported: [String] = []
}

/// Reads App.InFocus SEGB segments from Biome and pairs their focus events into sessions.
enum BiomeReader {
    static func read(folder: URL) -> BiomeReadResult {
        var result = BiomeReadResult()
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        } catch {
            if StoreAccess.isPermissionError(error) || StoreAccess.isDenied(path: folder.path) {
                result.denied = true
            } else if !FileManager.default.fileExists(atPath: folder.path)
                        || StoreAccess.openErrno(atPath: folder.path) == ENOENT {
                // A missing store is not an error.
            } else {
                result.unsupported.append("cannot list Biome folder: \(error.localizedDescription)")
            }
            return result
        }

        var segments: [(name: String, url: URL)] = []
        for name in names where isDigitsOnly(name) {
            let url = folder.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue
            else { continue }
            segments.append((name, url))
        }
        segments.sort { numericKeyLess($0.name, $1.name) }

        var events: [FocusEvent] = []
        for segment in segments {
            let data: Data
            do {
                data = try Data(contentsOf: segment.url)
            } catch {
                if StoreAccess.isPermissionError(error) || StoreAccess.isDenied(path: segment.url.path) {
                    result.denied = true
                } else {
                    result.unsupported.append("cannot read Biome segment \(segment.name): \(error.localizedDescription)")
                }
                continue
            }
            do {
                events.append(contentsOf: try SEGB.decodeSegment(data))
            } catch let error as SEGBError {
                switch error {
                case .unsupported(let message), .malformed(let message):
                    result.unsupported.append(message)
                }
            } catch {
                result.unsupported.append("cannot decode Biome segment \(segment.name): \(error.localizedDescription)")
            }
        }

        result.sessions = pair(events)
        return result
    }

    static func pair(_ events: [FocusEvent]) -> [Session] {
        let ordered = events.enumerated().sorted { left, right in
            if left.element.time != right.element.time { return left.element.time < right.element.time }
            return left.offset < right.offset
        }.map(\.element)

        var sessions: [Session] = []
        var open: (bundleID: String, start: Date)?
        for event in ordered {
            if event.isStart {
                if let current = open {
                    let session = Session(bundleID: current.bundleID, start: current.start, end: event.time)
                    if SessionLimits.isValid(session) { sessions.append(session) }
                }
                open = (event.bundleID, event.time)
            } else if let current = open, current.bundleID == event.bundleID {
                let session = Session(bundleID: current.bundleID, start: current.start, end: event.time)
                if SessionLimits.isValid(session) { sessions.append(session) }
                open = nil
            }
        }
        return sessions
    }

    private static func isDigitsOnly(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        return name.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }

    private static func numericKeyLess(_ left: String, _ right: String) -> Bool {
        let leftTrimmed = left.drop(while: { $0 == "0" })
        let rightTrimmed = right.drop(while: { $0 == "0" })
        if leftTrimmed.count != rightTrimmed.count { return leftTrimmed.count < rightTrimmed.count }
        if leftTrimmed != rightTrimmed { return leftTrimmed < rightTrimmed }
        return left < right
    }
}
