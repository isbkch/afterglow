import Foundation
import SQLite3
import Testing
@testable import AfterglowCore

// MARK: - Fixtures

private let utc = TimeZone(identifier: "UTC")!
private let utcCalendar = Fixture.calendar(utc)

private enum FixtureError: Error, CustomStringConvertible {
    case message(String)
    var description: String {
        switch self {
        case .message(let text): return text
        }
    }
}

private struct TempDir {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("afterglow-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    var knowledgeDB: URL { url.appendingPathComponent("knowledgeC.db") }
    var biomeDir: URL { url.appendingPathComponent("biome", isDirectory: true) }

    var paths: ScreenTimePaths {
        ScreenTimePaths(knowledgeDB: knowledgeDB, biomeInFocusLocal: biomeDir)
    }

    func makeBiomeDir() throws {
        try FileManager.default.createDirectory(at: biomeDir, withIntermediateDirectories: true)
    }

    func cleanUp() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: biomeDir.path)
        try? FileManager.default.removeItem(at: url)
    }
}

private enum Fixture {
    static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    static func date(_ year: Int, _ month: Int, _ day: Int,
                     _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0,
                     tz: TimeZone = utc) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        return calendar(tz).date(from: components)!
    }

    static func le32(_ value: UInt32) -> [UInt8] {
        [
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF),
        ]
    }

    static func le64(_ value: UInt64) -> [UInt8] {
        (0..<8).map { UInt8((value >> UInt64(8 * $0)) & 0xFF) }
    }

    static func varint(_ value: UInt64) -> Data {
        var remaining = value
        var output = Data()
        repeat {
            var byte = UInt8(remaining & 0x7F)
            remaining >>= 7
            if remaining != 0 { byte |= 0x80 }
            output.append(byte)
        } while remaining != 0
        return output
    }

    static func protobufVarint(field: UInt32, value: UInt64) -> Data {
        var data = Data()
        data.append(varint(UInt64(field << 3 | 0)))
        data.append(varint(value))
        return data
    }

    static func protobufFixed64(field: UInt32, bits: UInt64) -> Data {
        var data = Data()
        data.append(varint(UInt64(field << 3 | 1)))
        data.append(contentsOf: le64(bits))
        return data
    }

    static func protobufDouble(field: UInt32, value: Double) -> Data {
        protobufFixed64(field: field, bits: value.bitPattern)
    }

    static func protobufBytes(field: UInt32, bytes: Data) -> Data {
        var data = Data()
        data.append(varint(UInt64(field << 3 | 2)))
        data.append(varint(UInt64(bytes.count)))
        data.append(bytes)
        return data
    }

    static func protobufFixed32(field: UInt32, value: UInt32) -> Data {
        var data = Data()
        data.append(varint(UInt64(field << 3 | 5)))
        data.append(contentsOf: le32(value))
        return data
    }

    static func focusPayload(bundleID: String, time: Date, isStart: Bool,
                             kind: UInt64 = 1, extra: Data = Data()) -> Data {
        var data = Data()
        data.append(protobufVarint(field: 2, value: kind))
        data.append(protobufVarint(field: 3, value: isStart ? 1 : 0))
        data.append(protobufDouble(field: 4, value: time.timeIntervalSinceReferenceDate))
        data.append(protobufBytes(field: 6, bytes: Data(bundleID.utf8)))
        data.append(extra)
        return data
    }

    /// A payload whose fields are shuffled and interleaved with unknown fields of every wire type.
    static func scrambledFocusPayload(bundleID: String, time: Date, isStart: Bool) -> Data {
        var data = Data()
        data.append(protobufFixed64(field: 15, bits: 0x1122334455667788))
        data.append(protobufBytes(field: 6, bytes: Data(bundleID.utf8)))
        data.append(protobufVarint(field: 1, value: 42))
        data.append(protobufDouble(field: 4, value: time.timeIntervalSinceReferenceDate))
        data.append(protobufBytes(field: 21, bytes: Data([1, 2, 3, 4])))
        data.append(protobufVarint(field: 3, value: isStart ? 1 : 0))
        data.append(protobufFixed32(field: 8, value: 0xCAFEBABE))
        data.append(protobufVarint(field: 2, value: 1))
        return data
    }

    struct SegmentRecord {
        var payload: Data
        var state: UInt32 = 1
        var corruptCRC = false
    }

    static func makeSegment(records: [SegmentRecord],
                            extraZeroEntries: Int = 0,
                            entriesOldestAtEnd: Bool = true) -> Data {
        var bytes: [UInt8] = Array("SEGB".utf8)
        bytes.append(contentsOf: le32(UInt32(records.count + extraZeroEntries)))
        bytes.append(contentsOf: le64(Double(0).bitPattern))
        bytes.append(contentsOf: [UInt8](repeating: 0, count: 16))

        var entries: [(endOffset: UInt32, state: UInt32, time: Double)] = []
        for record in records {
            let recordStart = bytes.count
            let payloadEnd = recordStart + 8 + record.payload.count
            let endOffset = UInt32(payloadEnd - 32)
            let checksum = SEGB.crc32([UInt8](record.payload))
            bytes.append(contentsOf: le32(record.corruptCRC ? checksum ^ 0xDEAD_BEEF : checksum))
            bytes.append(contentsOf: le32(0))
            bytes.append(contentsOf: record.payload)
            while (bytes.count - 32) % 4 != 0 { bytes.append(0) }
            entries.append((endOffset, record.state, 0))
        }
        for _ in 0..<extraZeroEntries {
            entries.append((0, 1, 0))
        }

        let orderedEntries = entriesOldestAtEnd ? entries.reversed() : entries
        for entry in orderedEntries {
            bytes.append(contentsOf: le32(entry.endOffset))
            bytes.append(contentsOf: le32(entry.state))
            bytes.append(contentsOf: le64(entry.time.bitPattern))
        }
        return Data(bytes)
    }

    struct KnowledgeSource {
        var id: Int
        var deviceID: String?
    }

    struct KnowledgeObject {
        var source: Int?
        var stream = "/app/usage"
        var bundle: String?
        var start: Double?
        var end: Double?
    }

    static func writeKnowledgeDB(at url: URL,
                                 sources: [KnowledgeSource] = [],
                                 objects: [KnowledgeObject]) throws {
        var db: OpaquePointer?
        let openRC = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard openRC == SQLITE_OK, let db else {
            throw FixtureError.message("cannot open fixture database (\(openRC))")
        }
        defer { sqlite3_close(db) }
        try exec(db, "CREATE TABLE ZSOURCE (Z_PK INTEGER PRIMARY KEY, ZDEVICEID TEXT);")
        try exec(db, """
            CREATE TABLE ZOBJECT (
                Z_PK INTEGER PRIMARY KEY,
                ZSOURCE INTEGER,
                ZSTREAMNAME TEXT,
                ZVALUESTRING TEXT,
                ZSTARTDATE REAL,
                ZENDDATE REAL
            );
            """)
        for source in sources {
            let device = source.deviceID.map(quote) ?? "NULL"
            try exec(db, "INSERT INTO ZSOURCE (Z_PK, ZDEVICEID) VALUES (\(source.id), \(device));")
        }
        for (index, object) in objects.enumerated() {
            let source = object.source.map(String.init) ?? "NULL"
            let bundle = object.bundle.map(quote) ?? "NULL"
            let start = object.start.map { String($0) } ?? "NULL"
            let end = object.end.map { String($0) } ?? "NULL"
            try exec(db, """
                INSERT INTO ZOBJECT (Z_PK, ZSOURCE, ZSTREAMNAME, ZVALUESTRING, ZSTARTDATE, ZENDDATE)
                VALUES (\(index + 1), \(source), \(quote(object.stream)), \(bundle), \(start), \(end));
                """)
        }
    }

    static func exec(_ db: OpaquePointer?, _ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &error)
        if rc != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? "sqlite error \(rc)"
            if let error { sqlite3_free(error) }
            throw FixtureError.message(message)
        }
    }

    static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "''") + "'"
    }

    static func referenceSeconds(_ date: Date) -> Double {
        date.timeIntervalSinceReferenceDate
    }

    static func snapshot(_ root: URL) -> [String: Data] {
        var result: [String: Data] = [:]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [])
        else { return result }
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            let relative = String(url.path.dropFirst(root.path.count))
            result[relative] = try? Data(contentsOf: url)
        }
        return result
    }
}

private func expectUnsupported(_ paths: ScreenTimePaths, calendar: Calendar = utcCalendar,
                               sourceLocation: SourceLocation = #_sourceLocation) {
    do {
        _ = try ScreenTimeStore.load(paths: paths, calendar: calendar)
        Issue.record("expected unsupported error", sourceLocation: sourceLocation)
    } catch let error as ScreenTimeError {
        guard case .unsupported = error else {
            Issue.record("expected unsupported, got \(error)", sourceLocation: sourceLocation)
            return
        }
    } catch {
        Issue.record("expected ScreenTimeError, got \(error)", sourceLocation: sourceLocation)
    }
}

// MARK: - Tests

@Suite struct ScreenTimeStoreTests {
    @Test func crc32MatchesZlibCheckValue() {
        #expect(SEGB.crc32(Array("123456789".utf8)) == 0xCBF4_3926)
    }

    @Test func biomeReadsExactSessionsAcrossSegments() throws {
        let dir = try TempDir()
        defer { dir.cleanUp() }
        try dir.makeBiomeDir()

        let safariStart = Fixture.date(2026, 1, 10, 9, 0, 0)
        let notesStart = Fixture.date(2026, 1, 10, 9, 5, 0)
        let safariAgain = Fixture.date(2026, 1, 10, 9, 10, 0)
        let safariEnd = Fixture.date(2026, 1, 10, 9, 15, 0)
        let mailStart = Fixture.date(2026, 1, 10, 9, 20, 0)
        let orphanEnd = Fixture.date(2026, 1, 10, 8, 0, 0)

        let first = Fixture.makeSegment(records: [
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.Safari", time: safariStart, isStart: true)),
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.Notes", time: notesStart, isStart: true)),
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.Safari", time: safariAgain, isStart: true)),
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.Safari", time: orphanEnd, isStart: false)),
        ])
        let second = Fixture.makeSegment(records: [
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.Safari", time: safariEnd, isStart: false)),
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.mail", time: mailStart, isStart: true)),
        ])
        try first.write(to: dir.biomeDir.appendingPathComponent("9"))
        try second.write(to: dir.biomeDir.appendingPathComponent("10"))
        // Ignored: non-digit name, digit-named subfolder, tombstone-style folder.
        try Data("garbage".utf8).write(to: dir.biomeDir.appendingPathComponent("notes.txt"))
        try FileManager.default.createDirectory(
            at: dir.biomeDir.appendingPathComponent("999", isDirectory: true),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: dir.biomeDir.appendingPathComponent("tombstone", isDirectory: true),
            withIntermediateDirectories: true)

        let history = try ScreenTimeStore.load(paths: dir.paths, calendar: utcCalendar)
        #expect(history.isSample == false)
        #expect(history.sessions == [
            Session(bundleID: "com.apple.Safari", start: safariStart, end: notesStart),
            Session(bundleID: "com.apple.Notes", start: notesStart, end: safariAgain),
            Session(bundleID: "com.apple.Safari", start: safariAgain, end: safariEnd),
        ])
    }

    @Test func knowledgeReadsExactSessionsAndExcludesOtherDevice() throws {
        let dir = try TempDir()
        defer { dir.cleanUp() }

        let a = Fixture.date(2026, 1, 10, 10, 0, 0)
        let b = Fixture.date(2026, 1, 10, 10, 10, 0)
        let c = Fixture.date(2026, 1, 10, 10, 20, 0)
        let d = Fixture.date(2026, 1, 10, 10, 30, 0)
        let e = Fixture.date(2026, 1, 10, 10, 40, 0)
        let f = Fixture.date(2026, 1, 10, 10, 50, 0)
        let g = Fixture.date(2026, 1, 10, 11, 0, 0)

        try Fixture.writeKnowledgeDB(
            at: dir.knowledgeDB,
            sources: [
                .init(id: 1, deviceID: nil),
                .init(id: 2, deviceID: ""),
                .init(id: 3, deviceID: "OTHER-DEVICE"),
            ],
            objects: [
                .init(source: 1, bundle: "com.apple.Safari",
                      start: Fixture.referenceSeconds(a), end: Fixture.referenceSeconds(b)),
                .init(source: 2, bundle: "com.apple.Notes",
                      start: Fixture.referenceSeconds(b), end: Fixture.referenceSeconds(c)),
                // Other device: excluded.
                .init(source: 3, bundle: "com.apple.mail",
                      start: Fixture.referenceSeconds(c), end: Fixture.referenceSeconds(d)),
                // No source row at all: local.
                .init(source: nil, bundle: "com.apple.iCal",
                      start: Fixture.referenceSeconds(d), end: Fixture.referenceSeconds(e)),
                // Not app usage: excluded.
                .init(source: 1, stream: "/app/webUsage", bundle: "com.apple.Safari",
                      start: Fixture.referenceSeconds(e), end: Fixture.referenceSeconds(f)),
                // Missing values: ignored.
                .init(source: 1, bundle: nil,
                      start: Fixture.referenceSeconds(f), end: Fixture.referenceSeconds(g)),
                .init(source: 1, bundle: "com.apple.mail", start: nil, end: Fixture.referenceSeconds(g)),
                .init(source: 1, bundle: "com.apple.mail", start: Fixture.referenceSeconds(f), end: nil),
            ])

        let history = try ScreenTimeStore.load(paths: dir.paths, calendar: utcCalendar)
        #expect(history.sessions == [
            Session(bundleID: "com.apple.Safari", start: a, end: b),
            Session(bundleID: "com.apple.Notes", start: b, end: c),
            Session(bundleID: "com.apple.iCal", start: d, end: e),
        ])
    }

    @Test func perDayPreferencePicksStoreWithMoreSeconds() throws {
        let dir = try TempDir()
        defer { dir.cleanUp() }
        try dir.makeBiomeDir()

        let day1 = Fixture.date(2026, 1, 10, 10, 0, 0)
        let day1End = Fixture.date(2026, 1, 10, 10, 10, 0)
        let day1Biome = Fixture.date(2026, 1, 10, 11, 0, 0)
        let day1BiomeEnd = Fixture.date(2026, 1, 10, 11, 2, 0)
        let day2 = Fixture.date(2026, 1, 11, 10, 0, 0)
        let day2End = Fixture.date(2026, 1, 11, 10, 1, 0)
        let day2Biome = Fixture.date(2026, 1, 11, 11, 0, 0)
        let day2BiomeEnd = Fixture.date(2026, 1, 11, 11, 5, 0)
        let excludedStart = Fixture.date(2026, 1, 11, 9, 0, 0)
        let excludedEnd = Fixture.date(2026, 1, 11, 12, 0, 0)

        try Fixture.writeKnowledgeDB(at: dir.knowledgeDB, sources: [.init(id: 1, deviceID: nil)], objects: [
            .init(source: 1, bundle: "com.apple.Safari",
                  start: Fixture.referenceSeconds(day1), end: Fixture.referenceSeconds(day1End)),
            .init(source: 1, bundle: "com.apple.mail",
                  start: Fixture.referenceSeconds(day2), end: Fixture.referenceSeconds(day2End)),
            // Long loginwindow session must not count toward the day's knowledge total.
            .init(source: 1, bundle: "com.apple.loginwindow",
                  start: Fixture.referenceSeconds(excludedStart), end: Fixture.referenceSeconds(excludedEnd)),
        ])
        let segment = Fixture.makeSegment(records: [
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.Notes", time: day1Biome, isStart: true)),
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.Notes", time: day1BiomeEnd, isStart: false)),
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.Notes", time: day2Biome, isStart: true)),
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.Notes", time: day2BiomeEnd, isStart: false)),
        ])
        try segment.write(to: dir.biomeDir.appendingPathComponent("1"))

        let history = try ScreenTimeStore.load(paths: dir.paths, calendar: utcCalendar)
        #expect(history.sessions == [
            Session(bundleID: "com.apple.Safari", start: day1, end: day1End),
            Session(bundleID: "com.apple.Notes", start: day2Biome, end: day2BiomeEnd),
        ])
    }

    @Test func biomeIgnoresOverlayDeletedBadCRCAndZeroOffsetEntries() throws {
        let dir = try TempDir()
        defer { dir.cleanUp() }
        try dir.makeBiomeDir()

        let safariStart = Fixture.date(2026, 1, 10, 10, 0, 0)
        let safariEnd = Fixture.date(2026, 1, 10, 10, 10, 0)
        let deletedStart = Fixture.date(2026, 1, 10, 10, 15, 0)
        let badCRCStart = Fixture.date(2026, 1, 10, 10, 16, 0)
        let notesStart = Fixture.date(2026, 1, 10, 10, 20, 0)
        let notesEnd = Fixture.date(2026, 1, 10, 10, 30, 0)
        let overlayStart = Fixture.date(2026, 1, 10, 10, 12, 0)

        let segment = Fixture.makeSegment(records: [
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.Safari", time: safariStart, isStart: true)),
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.dock", time: overlayStart, isStart: true, kind: 3)),
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.Safari", time: safariEnd, isStart: false)),
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.mail", time: deletedStart, isStart: true), state: 3),
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.mail", time: badCRCStart, isStart: true), corruptCRC: true),
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.Notes", time: notesStart, isStart: true)),
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.Notes", time: notesEnd, isStart: false)),
        ], extraZeroEntries: 2)
        try segment.write(to: dir.biomeDir.appendingPathComponent("1"))

        let history = try ScreenTimeStore.load(paths: dir.paths, calendar: utcCalendar)
        #expect(history.sessions == [
            Session(bundleID: "com.apple.Safari", start: safariStart, end: safariEnd),
            Session(bundleID: "com.apple.Notes", start: notesStart, end: notesEnd),
        ])
    }

    @Test func biomeSkipsUnknownFieldsInAnyOrder() throws {
        let dir = try TempDir()
        defer { dir.cleanUp() }
        try dir.makeBiomeDir()

        let start = Fixture.date(2026, 1, 10, 12, 0, 0)
        let end = Fixture.date(2026, 1, 10, 12, 30, 0)
        let segment = Fixture.makeSegment(records: [
            .init(payload: Fixture.scrambledFocusPayload(bundleID: "com.example.Reader", time: start, isStart: true)),
            .init(payload: Fixture.scrambledFocusPayload(bundleID: "com.example.Reader", time: end, isStart: false)),
        ])
        try segment.write(to: dir.biomeDir.appendingPathComponent("42"))

        let history = try ScreenTimeStore.load(paths: dir.paths, calendar: utcCalendar)
        #expect(history.sessions == [
            Session(bundleID: "com.example.Reader", start: start, end: end),
        ])
    }

    @Test func biomePairingRules() {
        let t0 = Fixture.date(2026, 1, 10, 10, 0, 0)
        func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

        let events: [FocusEvent] = [
            FocusEvent(bundleID: "a", time: at(0), isStart: true),
            FocusEvent(bundleID: "b", time: at(300), isStart: true),      // closes a
            FocusEvent(bundleID: "c", time: at(300), isStart: false),     // orphan end, ignored
            FocusEvent(bundleID: "b", time: at(600), isStart: false),     // closes b
            FocusEvent(bundleID: "c", time: at(600), isStart: false),     // duplicate end, ignored
            FocusEvent(bundleID: "d", time: at(1200), isStart: true),
            FocusEvent(bundleID: "d", time: at(1200), isStart: false),    // not positive, dropped
            FocusEvent(bundleID: "e", time: at(1800), isStart: true),
            FocusEvent(bundleID: "f", time: at(1800 + 13 * 3600), isStart: true), // closes e after 13 h
            FocusEvent(bundleID: "f", time: at(1800 + 13 * 3600 + 60), isStart: false),
            FocusEvent(bundleID: "g", time: at(1800 + 13 * 3600 + 120), isStart: true), // unterminated, dropped
        ]

        let sessions = BiomeReader.pair(events)
        #expect(sessions == [
            Session(bundleID: "a", start: at(0), end: at(300)),
            Session(bundleID: "b", start: at(300), end: at(600)),
            Session(bundleID: "f", start: at(1800 + 13 * 3600), end: at(1800 + 13 * 3600 + 60)),
        ])
    }

    @Test func truncatedAndGarbageFilesDoNotCrash() throws {
        let valid = Fixture.makeSegment(records: [
            .init(payload: Fixture.focusPayload(
                bundleID: "com.apple.Safari",
                time: Fixture.date(2026, 1, 10, 10, 0, 0),
                isStart: true)),
            .init(payload: Fixture.focusPayload(
                bundleID: "com.apple.Safari",
                time: Fixture.date(2026, 1, 10, 10, 5, 0),
                isStart: false)),
        ])

        for length in 0...valid.count {
            _ = try? SEGB.decodeSegment(Data(valid.prefix(length)))
        }

        // Hostile varints and lengths in payloads must be rejected without crashing.
        var hostile = Data()
        hostile.append(contentsOf: [0x32, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01]) // field 6, huge length
        hostile.append(contentsOf: [0x10, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F])
        let hostileSegment = Fixture.makeSegment(records: [.init(payload: hostile)])
        #expect((try? SEGB.decodeSegment(hostileSegment)) == [])

        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func nextByte() -> UInt8 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return UInt8(truncatingIfNeeded: state >> 56)
        }
        for length in 0...256 {
            let garbage = Data((0..<length).map { _ in nextByte() })
            _ = try? SEGB.decodeSegment(garbage)
            _ = SEGB.decodePayload([UInt8](garbage)[...])
        }

        // A folder of garbage digit-named files reports unsupported instead of crashing.
        let garbageDir = try TempDir()
        defer { garbageDir.cleanUp() }
        try garbageDir.makeBiomeDir()
        try Data((0..<97).map { _ in nextByte() }).write(to: garbageDir.biomeDir.appendingPathComponent("1"))
        expectUnsupported(garbageDir.paths)

        // A valid segment alongside a garbage one still yields its sessions.
        let mixedDir = try TempDir()
        defer { mixedDir.cleanUp() }
        try mixedDir.makeBiomeDir()
        try valid.write(to: mixedDir.biomeDir.appendingPathComponent("2"))
        try Data((0..<13).map { _ in nextByte() }).write(to: mixedDir.biomeDir.appendingPathComponent("3"))
        let history = try ScreenTimeStore.load(paths: mixedDir.paths, calendar: utcCalendar)
        #expect(history.sessions == [
            Session(bundleID: "com.apple.Safari",
                    start: Fixture.date(2026, 1, 10, 10, 0, 0),
                    end: Fixture.date(2026, 1, 10, 10, 5, 0)),
        ])
    }

    @Test func midnightSplitUsesLocalCalendar() throws {
        let dir = try TempDir()
        defer { dir.cleanUp() }
        let timeZone = TimeZone(secondsFromGMT: 2 * 3600)!
        let calendar = Fixture.calendar(timeZone)

        let start = Fixture.date(2026, 1, 10, 23, 30, 0, tz: timeZone)
        let midnight = Fixture.date(2026, 1, 11, 0, 0, 0, tz: timeZone)
        let end = Fixture.date(2026, 1, 11, 0, 30, 0, tz: timeZone)

        try Fixture.writeKnowledgeDB(at: dir.knowledgeDB, sources: [.init(id: 1, deviceID: nil)], objects: [
            .init(source: 1, bundle: "com.apple.Safari",
                  start: Fixture.referenceSeconds(start), end: Fixture.referenceSeconds(end)),
        ])

        let history = try ScreenTimeStore.load(paths: dir.paths, calendar: calendar)
        #expect(history.sessions == [
            Session(bundleID: "com.apple.Safari", start: start, end: midnight),
            Session(bundleID: "com.apple.Safari", start: midnight, end: end),
        ])
    }

    @Test func overlapClippingCutsEarlierSessionShort() throws {
        let dir = try TempDir()
        defer { dir.cleanUp() }

        let t = { (minute: Int) in Fixture.date(2026, 1, 10, 10, minute, 0) }
        try Fixture.writeKnowledgeDB(at: dir.knowledgeDB, sources: [.init(id: 1, deviceID: nil)], objects: [
            .init(source: 1, bundle: "com.apple.Safari",
                  start: Fixture.referenceSeconds(t(0)), end: Fixture.referenceSeconds(t(30))),
            .init(source: 1, bundle: "com.apple.Notes",
                  start: Fixture.referenceSeconds(t(10)), end: Fixture.referenceSeconds(t(20))),
            .init(source: 1, bundle: "com.apple.mail",
                  start: Fixture.referenceSeconds(t(15)), end: Fixture.referenceSeconds(t(40))),
        ])

        let history = try ScreenTimeStore.load(paths: dir.paths, calendar: utcCalendar)
        #expect(history.sessions == [
            Session(bundleID: "com.apple.Safari", start: t(0), end: t(10)),
            Session(bundleID: "com.apple.Notes", start: t(10), end: t(15)),
            Session(bundleID: "com.apple.mail", start: t(15), end: t(40)),
        ])
    }

    @Test func mergesSameAppNeighboursWithinTwoSecondsOnSameDay() throws {
        let dir = try TempDir()
        defer { dir.cleanUp() }

        let base = Fixture.date(2026, 1, 10, 10, 0, 0)
        func at(_ seconds: TimeInterval) -> Date { base.addingTimeInterval(seconds) }
        let midnight = Fixture.date(2026, 1, 11, 0, 0, 0)
        let beforeMidnight = midnight.addingTimeInterval(-1)
        let afterMidnight = midnight.addingTimeInterval(30)

        try Fixture.writeKnowledgeDB(at: dir.knowledgeDB, sources: [.init(id: 1, deviceID: nil)], objects: [
            .init(source: 1, bundle: "com.apple.Safari",
                  start: Fixture.referenceSeconds(at(0)), end: Fixture.referenceSeconds(at(300))),
            // 2 s gap: merged.
            .init(source: 1, bundle: "com.apple.Safari",
                  start: Fixture.referenceSeconds(at(302)), end: Fixture.referenceSeconds(at(600))),
            // 3 s gap: not merged.
            .init(source: 1, bundle: "com.apple.Safari",
                  start: Fixture.referenceSeconds(at(603)), end: Fixture.referenceSeconds(at(900))),
            // Different app at the same time: not merged.
            .init(source: 1, bundle: "com.apple.Notes",
                  start: Fixture.referenceSeconds(at(902)), end: Fixture.referenceSeconds(at(1200))),
            // 1 s gap across local midnight: not merged.
            .init(source: 1, bundle: "com.apple.mail",
                  start: Fixture.referenceSeconds(midnight.addingTimeInterval(-30)), end: Fixture.referenceSeconds(beforeMidnight)),
            .init(source: 1, bundle: "com.apple.mail",
                  start: Fixture.referenceSeconds(midnight), end: Fixture.referenceSeconds(afterMidnight)),
        ])

        let history = try ScreenTimeStore.load(paths: dir.paths, calendar: utcCalendar)
        #expect(history.sessions == [
            Session(bundleID: "com.apple.Safari", start: at(0), end: at(600)),
            Session(bundleID: "com.apple.Safari", start: at(603), end: at(900)),
            Session(bundleID: "com.apple.Notes", start: at(902), end: at(1200)),
            Session(bundleID: "com.apple.mail", start: midnight.addingTimeInterval(-30), end: beforeMidnight),
            Session(bundleID: "com.apple.mail", start: midnight, end: afterMidnight),
        ])
    }

    @Test func dropsSessionsUnderOneSecond() throws {
        let dir = try TempDir()
        defer { dir.cleanUp() }

        let base = Fixture.date(2026, 1, 10, 11, 0, 0)
        try Fixture.writeKnowledgeDB(at: dir.knowledgeDB, sources: [.init(id: 1, deviceID: nil)], objects: [
            .init(source: 1, bundle: "com.apple.Safari",
                  start: Fixture.referenceSeconds(base), end: Fixture.referenceSeconds(base.addingTimeInterval(0.5))),
            .init(source: 1, bundle: "com.apple.Notes",
                  start: Fixture.referenceSeconds(base.addingTimeInterval(60)),
                  end: Fixture.referenceSeconds(base.addingTimeInterval(61))),
        ])

        let history = try ScreenTimeStore.load(paths: dir.paths, calendar: utcCalendar)
        #expect(history.sessions == [
            Session(bundleID: "com.apple.Notes",
                    start: base.addingTimeInterval(60), end: base.addingTimeInterval(61)),
        ])
    }

    @Test func excludedBundlesAreDropped() throws {
        let dir = try TempDir()
        defer { dir.cleanUp() }

        let start = Fixture.date(2026, 1, 10, 9, 0, 0)
        let end = Fixture.date(2026, 1, 10, 9, 30, 0)
        try Fixture.writeKnowledgeDB(at: dir.knowledgeDB, sources: [.init(id: 1, deviceID: nil)], objects: [
            .init(source: 1, bundle: "com.apple.loginwindow",
                  start: Fixture.referenceSeconds(start), end: Fixture.referenceSeconds(end)),
            .init(source: 1, bundle: "com.apple.ScreenSaver.Engine",
                  start: Fixture.referenceSeconds(end), end: Fixture.referenceSeconds(end.addingTimeInterval(60))),
            .init(source: 1, bundle: "com.apple.screencaptureui",
                  start: Fixture.referenceSeconds(end.addingTimeInterval(120)),
                  end: Fixture.referenceSeconds(end.addingTimeInterval(180))),
        ])

        #expect(throws: ScreenTimeError.noUsage) {
            try ScreenTimeStore.load(paths: dir.paths, calendar: utcCalendar)
        }
    }

    @Test func deniedFolderNeedsFullDiskAccess() throws {
        let dir = try TempDir()
        defer { dir.cleanUp() }
        try dir.makeBiomeDir()
        try Fixture.makeSegment(records: []).write(to: dir.biomeDir.appendingPathComponent("1"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: dir.biomeDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.biomeDir.path) }

        #expect(throws: ScreenTimeError.needsFullDiskAccess) {
            try ScreenTimeStore.load(paths: dir.paths, calendar: utcCalendar)
        }
    }

    @Test func deniedDatabaseNeedsFullDiskAccess() throws {
        let dir = try TempDir()
        defer { dir.cleanUp() }
        try Fixture.writeKnowledgeDB(at: dir.knowledgeDB, sources: [], objects: [])
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: dir.knowledgeDB.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dir.knowledgeDB.path) }

        #expect(throws: ScreenTimeError.needsFullDiskAccess) {
            try ScreenTimeStore.load(paths: dir.paths, calendar: utcCalendar)
        }
    }

    @Test func missingStoresNoUsage() throws {
        let dir = try TempDir()
        defer { dir.cleanUp() }

        #expect(throws: ScreenTimeError.noUsage) {
            try ScreenTimeStore.load(paths: dir.paths, calendar: utcCalendar)
        }

        try dir.makeBiomeDir()
        try Fixture.writeKnowledgeDB(at: dir.knowledgeDB, sources: [], objects: [])
        #expect(throws: ScreenTimeError.noUsage) {
            try ScreenTimeStore.load(paths: dir.paths, calendar: utcCalendar)
        }
    }

    @Test func intactRecordsInAnUnknownFormatAreUnsupported() throws {
        // Header, 20 records of a payload without the known fields, then the entry table.
        let payload: [UInt8] = [0x78, 0x01] // field 15, varint 1
        func le(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        var body: [UInt8] = []
        var table: [[UInt8]] = []
        for _ in 0..<20 {
            while body.count % 4 != 0 { body.append(0) }
            body += le(SEGB.crc32(payload)) + le(0) + payload
            table.append(le(UInt32(body.count)) + le(1) + [UInt8](repeating: 0, count: 8))
        }
        let header = Array("SEGB".utf8) + le(20) + [UInt8](repeating: 0, count: 24)
        let file = header + body + table.reversed().flatMap { $0 }
        #expect(throws: SEGBError.self) { try SEGB.decodeSegment(Data(file)) }
    }

    @Test func v1SegmentIsUnsupported() throws {
        let dir = try TempDir()
        defer { dir.cleanUp() }
        try dir.makeBiomeDir()

        var bytes = [UInt8](repeating: 0, count: 64)
        bytes.replaceSubrange(52..<56, with: Array("SEGB".utf8))
        try Data(bytes).write(to: dir.biomeDir.appendingPathComponent("1"))

        do {
            _ = try ScreenTimeStore.load(paths: dir.paths, calendar: utcCalendar)
            Issue.record("expected unsupported error")
        } catch let error as ScreenTimeError {
            guard case .unsupported(let message) = error else {
                Issue.record("expected unsupported, got \(error)")
                return
            }
            #expect(message.lowercased().contains("v1"))
        } catch {
            Issue.record("expected ScreenTimeError, got \(error)")
        }
    }

    @Test func sourceFilesRemainByteIdenticalAfterLoad() throws {
        let dir = try TempDir()
        defer { dir.cleanUp() }
        try dir.makeBiomeDir()

        let start = Fixture.date(2026, 1, 10, 10, 0, 0)
        let end = Fixture.date(2026, 1, 10, 10, 10, 0)
        try Fixture.writeKnowledgeDB(at: dir.knowledgeDB, sources: [.init(id: 1, deviceID: nil)], objects: [
            .init(source: 1, bundle: "com.apple.Safari",
                  start: Fixture.referenceSeconds(start), end: Fixture.referenceSeconds(end)),
        ])
        let segment = Fixture.makeSegment(records: [
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.Notes", time: start, isStart: true)),
            .init(payload: Fixture.focusPayload(bundleID: "com.apple.Notes", time: end, isStart: false)),
        ])
        try segment.write(to: dir.biomeDir.appendingPathComponent("1"))

        let before = Fixture.snapshot(dir.url)
        let history = try ScreenTimeStore.load(paths: dir.paths, calendar: utcCalendar)
        let after = Fixture.snapshot(dir.url)

        #expect(!history.sessions.isEmpty)
        #expect(after == before)
    }

    @Test func liveWALDatabaseIsReadWithoutTouchingSource() throws {
        let dir = try TempDir()
        defer { dir.cleanUp() }

        var writer: OpaquePointer?
        let openRC = sqlite3_open_v2(
            dir.knowledgeDB.path, &writer,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        #expect(openRC == SQLITE_OK)
        guard let writer else { return }
        defer { sqlite3_close(writer) }

        try Fixture.exec(writer, "PRAGMA journal_mode=WAL;")
        try Fixture.exec(writer, "PRAGMA wal_autocheckpoint=0;")
        try Fixture.exec(writer, "CREATE TABLE ZSOURCE (Z_PK INTEGER PRIMARY KEY, ZDEVICEID TEXT);")
        try Fixture.exec(writer, """
            CREATE TABLE ZOBJECT (
                Z_PK INTEGER PRIMARY KEY,
                ZSOURCE INTEGER,
                ZSTREAMNAME TEXT,
                ZVALUESTRING TEXT,
                ZSTARTDATE REAL,
                ZENDDATE REAL
            );
            """)
        let start = Fixture.date(2026, 1, 10, 10, 0, 0)
        let end = Fixture.date(2026, 1, 10, 10, 10, 0)
        try Fixture.exec(writer, "INSERT INTO ZSOURCE (Z_PK, ZDEVICEID) VALUES (1, NULL);")
        try Fixture.exec(writer, """
            INSERT INTO ZOBJECT (Z_PK, ZSOURCE, ZSTREAMNAME, ZVALUESTRING, ZSTARTDATE, ZENDDATE)
            VALUES (1, 1, '/app/usage', 'com.apple.Safari',
                    \(Fixture.referenceSeconds(start)), \(Fixture.referenceSeconds(end)));
            """)

        let before = Fixture.snapshot(dir.url)
        let history = try ScreenTimeStore.load(paths: dir.paths, calendar: utcCalendar)
        let after = Fixture.snapshot(dir.url)

        #expect(history.sessions == [Session(bundleID: "com.apple.Safari", start: start, end: end)])
        #expect(after == before)
    }

    @Test func WALModeDatabaseWithoutSidecarsFallsBackToCopy() throws {
        let dir = try TempDir()
        defer { dir.cleanUp() }

        try Fixture.writeKnowledgeDB(at: dir.knowledgeDB, sources: [.init(id: 1, deviceID: nil)], objects: [
            .init(source: 1, bundle: "com.apple.Safari",
                  start: Fixture.referenceSeconds(Fixture.date(2026, 1, 10, 10, 0, 0)),
                  end: Fixture.referenceSeconds(Fixture.date(2026, 1, 10, 10, 10, 0))),
        ])
        var db: OpaquePointer?
        #expect(sqlite3_open_v2(dir.knowledgeDB.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        try Fixture.exec(db, "PRAGMA journal_mode=WAL;")
        sqlite3_close(db)
        for name in (try FileManager.default.contentsOfDirectory(atPath: dir.url.path))
        where name != "knowledgeC.db" {
            try FileManager.default.removeItem(at: dir.url.appendingPathComponent(name))
        }

        let before = Fixture.snapshot(dir.url)
        let history = try ScreenTimeStore.load(paths: dir.paths, calendar: utcCalendar)
        let after = Fixture.snapshot(dir.url)

        #expect(history.sessions == [
            Session(bundleID: "com.apple.Safari",
                    start: Fixture.date(2026, 1, 10, 10, 0, 0),
                    end: Fixture.date(2026, 1, 10, 10, 10, 0)),
        ])
        #expect(after == before)
    }
}
