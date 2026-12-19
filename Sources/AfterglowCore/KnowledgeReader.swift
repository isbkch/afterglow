import Foundation
import SQLite3

struct KnowledgeReadResult: Sendable {
    var sessions: [Session] = []
    var denied = false
    var unsupported: [String] = []
}

/// Reads `/app/usage` intervals from a copy of knowledgeC.db.
enum KnowledgeReader {
    private enum ReadFailure: Error {
        case denied
        case missing
        case failed(String)
    }

    static func read(database: URL) -> KnowledgeReadResult {
        var result = KnowledgeReadResult()
        let path = database.path

        if let error = StoreAccess.openErrno(atPath: path) {
            if error == EPERM || error == EACCES {
                result.denied = true
                return result
            }
            if error == ENOENT {
                return result
            }
        }

        // A live WAL database's shared-memory file is written by any reader, so copy
        // its files before SQLite touches them.
        let hasSidecars = ["-wal", "-shm"].contains {
            FileManager.default.fileExists(atPath: path + $0)
        }
        if !hasSidecars {
            switch readViaBackup(path: path) {
            case .success(let sessions):
                result.sessions = sessions
                return result
            case .failure(.denied):
                result.denied = true
                return result
            case .failure(.missing):
                return result
            case .failure(.failed):
                break
            }
        }

        switch readViaFileCopy(database: database) {
        case .success(let sessions):
            result.sessions = sessions
        case .failure(.denied):
            result.denied = true
        case .failure(.missing):
            break
        case .failure(.failed(let message)):
            result.unsupported.append(message)
        }
        return result
    }

    private static func readViaBackup(path: String) -> Result<[Session], ReadFailure> {
        var source: OpaquePointer?
        let openRC = sqlite3_open_v2(path, &source, SQLITE_OPEN_READONLY, nil)
        guard openRC == SQLITE_OK, let source else {
            let message = source.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite open error \(openRC)"
            if let source { sqlite3_close(source) }
            if openRC == SQLITE_CANTOPEN || openRC == SQLITE_AUTH {
                if StoreAccess.isDenied(path: path) { return .failure(.denied) }
                if StoreAccess.openErrno(atPath: path) == ENOENT { return .failure(.missing) }
            }
            return .failure(.failed(message))
        }
        defer { sqlite3_close(source) }

        var destination: OpaquePointer?
        let destRC = sqlite3_open_v2(":memory:", &destination, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard destRC == SQLITE_OK, let destination else {
            if let destination { sqlite3_close(destination) }
            return .failure(.failed("cannot open in-memory copy (\(destRC))"))
        }
        defer { sqlite3_close(destination) }

        guard let backup = sqlite3_backup_init(destination, "main", source, "main") else {
            return .failure(.failed(String(cString: sqlite3_errmsg(destination))))
        }
        let stepRC = sqlite3_backup_step(backup, -1)
        let finishRC = sqlite3_backup_finish(backup)
        guard stepRC == SQLITE_DONE, finishRC == SQLITE_OK else {
            return .failure(.failed("cannot copy database (\(stepRC), \(finishRC))"))
        }

        do {
            return .success(try query(destination))
        } catch let failure as ReadFailure {
            return .failure(failure)
        } catch {
            return .failure(.failed(error.localizedDescription))
        }
    }

    private static func readViaFileCopy(database: URL) -> Result<[Session], ReadFailure> {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("afterglow-knowledge-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return .failure(.failed("cannot create temporary folder: \(error.localizedDescription)"))
        }
        defer { try? fileManager.removeItem(at: directory) }

        let copyURL = directory.appendingPathComponent("knowledgeC.db")
        do {
            try fileManager.copyItem(at: database, to: copyURL)
        } catch {
            if StoreAccess.isPermissionError(error) || StoreAccess.isDenied(path: database.path) {
                return .failure(.denied)
            }
            if !fileManager.fileExists(atPath: database.path) {
                return .failure(.missing)
            }
            return .failure(.failed("cannot copy database: \(error.localizedDescription)"))
        }
        for suffix in ["-wal", "-shm"] {
            let sourceSidecar = URL(fileURLWithPath: database.path + suffix)
            guard fileManager.fileExists(atPath: sourceSidecar.path) else { continue }
            let destinationSidecar = URL(fileURLWithPath: copyURL.path + suffix)
            do {
                try fileManager.copyItem(at: sourceSidecar, to: destinationSidecar)
            } catch {
                if StoreAccess.isPermissionError(error) || StoreAccess.isDenied(path: sourceSidecar.path) {
                    return .failure(.denied)
                }
                return .failure(.failed("cannot copy database sidecar: \(error.localizedDescription)"))
            }
        }

        var db: OpaquePointer?
        let openRC = sqlite3_open_v2(copyURL.path, &db, SQLITE_OPEN_READWRITE, nil)
        guard openRC == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return .failure(.failed("cannot open database copy (\(openRC))"))
        }
        defer { sqlite3_close(db) }

        do {
            return .success(try query(db))
        } catch let failure as ReadFailure {
            return .failure(failure)
        } catch {
            return .failure(.failed(error.localizedDescription))
        }
    }

    private static func query(_ db: OpaquePointer) throws -> [Session] {
        let sql = """
            SELECT o.ZVALUESTRING, o.ZSTARTDATE, o.ZENDDATE
            FROM ZOBJECT o
            LEFT JOIN ZSOURCE s ON o.ZSOURCE = s.Z_PK
            WHERE o.ZSTREAMNAME = '/app/usage'
              AND (s.ZDEVICEID IS NULL OR s.ZDEVICEID = '')
            """
        var statement: OpaquePointer?
        let prepareRC = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard prepareRC == SQLITE_OK, let statement else {
            throw ReadFailure.failed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }

        var sessions: [Session] = []
        while true {
            let stepRC = sqlite3_step(statement)
            if stepRC == SQLITE_ROW {
                guard sqlite3_column_type(statement, 0) != SQLITE_NULL,
                      sqlite3_column_type(statement, 1) != SQLITE_NULL,
                      sqlite3_column_type(statement, 2) != SQLITE_NULL,
                      let text = sqlite3_column_text(statement, 0)
                else { continue }
                let bundleID = String(cString: text)
                guard !bundleID.isEmpty else { continue }
                let start = sqlite3_column_double(statement, 1)
                let end = sqlite3_column_double(statement, 2)
                guard start.isFinite, end.isFinite else { continue }
                let session = Session(
                    bundleID: bundleID,
                    start: Date(timeIntervalSinceReferenceDate: start),
                    end: Date(timeIntervalSinceReferenceDate: end))
                if SessionLimits.isValid(session) {
                    sessions.append(session)
                }
            } else if stepRC == SQLITE_DONE {
                break
            } else {
                throw ReadFailure.failed(String(cString: sqlite3_errmsg(db)))
            }
        }
        return sessions
    }
}
