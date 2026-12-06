// RingIngest: turns stored raw replies into rows (the five labels, re-parse by batch).
// Source of truth: ingest.py. Entry point: `RingIngestor`.
import RingDecode
import RingStore
import RingTime

public enum RingIngestModule {
    public static let sourceOfTruth = "ingest.py"
}
