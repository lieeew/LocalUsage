import Foundation
import SQLite3

/// Opens other apps' SQLite databases without ever writing to them.
enum ReadOnlySQLite {
    /// The caller closes the returned connection.
    static func open(at url: URL) -> OpaquePointer? {
        var db: OpaquePointer?
        // First open standard READONLY so SQLite reads uncommitted WAL pages on actively-open DBs.
        if sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let conn = db {
            sqlite3_busy_timeout(conn, 150)
            // Closed WAL-mode DBs without an existing -shm fail at prepare/step under READONLY.
            // Probe schema readability; if it fails, fall back to immutable=1 below.
            var probe: OpaquePointer?
            if sqlite3_prepare_v2(conn, "SELECT 1 FROM sqlite_master LIMIT 1", -1, &probe, nil) == SQLITE_OK {
                sqlite3_finalize(probe)
                return conn
            }
            if let probe { sqlite3_finalize(probe) }
            sqlite3_close(conn)
        } else if let db {
            sqlite3_close(db)
        }
        return openImmutable(at: url)
    }

    /// Ignores the WAL and takes no locks: for closed WAL DBs and read-only filesystems.
    static func openImmutable(at url: URL) -> OpaquePointer? {
        var db: OpaquePointer?
        let encoded = url.path
            .replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: " ", with: "%20")
            .replacingOccurrences(of: "?", with: "%3F")
        let uri = "file:\(encoded)?mode=ro&immutable=1"
        if sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK {
            return db
        }
        if let db { sqlite3_close(db) }
        return nil
    }
}
