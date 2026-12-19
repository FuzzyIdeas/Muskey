import SwiftUI

/// What a sync would copy, on the questions that confirm one: the size of the Mac's folder, what is left to copy when
/// this iPhone or iPad has part of it, the storage free here, the speed of a download timed when the question shows and
/// the time that the copy takes at that speed. A spinner stands in for a value until it arrives, and a row goes away
/// when the Mac can't give its value, as an older Mac can't.
struct SyncEstimateRows: View {
    let mac: MacInfo
    /// The folder's path on the Mac, or nil for the Mac's Synced folder.
    let folder: String?
    @Environment(AppModel.self) private var model
    @State private var size: Phase<SyncSize> = .waiting
    @State private var speed: Phase<SyncSpeed> = .waiting
    @State private var free: Int64?
    /// Free storage was asked of iOS, which may not know it.
    @State private var freeChecked = false

    enum Phase<Value: Equatable>: Equatable {
        case waiting, done(Value), failed

        var value: Value? {
            if case let .done(value) = self { return value }
            return nil
        }
    }

    struct Row: Equatable, Identifiable {
        var id: String
        var name: String
        /// Nil while the value is measured.
        var value: String?
        var red = false
    }

    var body: some View {
        let rows = rows
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 { Divider() }
                line(row)
            }
        }
        .animation(.smooth(duration: 0.25), value: rows)
        .task(id: "\(mac.id)|\(folder ?? "")") { await measure() }
    }

    private var rows: [Row] {
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        // What a sync copies here: the files that this device lacks, or the whole folder when the Mac didn't list them.
        let copy = size.value.map { (bytes: $0.missingBytes ?? $0.bytes, files: $0.missingFiles ?? $0.files) }
        var rows: [Row] = []
        if size != .failed { rows.append(Row(id: "sync-size", name: "Size", value: size.value.map { SyncText.size($0.bytes) })) }
        if let size = size.value, let missing = size.missingBytes, missing < size.bytes {
            rows.append(Row(id: "sync-left", name: "Left to copy", value: SyncText.size(missing)))
        }
        if let free {
            rows.append(Row(id: "sync-free", name: "Free on this \(device)", value: SyncText.size(free), red: copy.map { $0.bytes > free } ?? false))
        } else if !freeChecked {
            rows.append(Row(id: "sync-free", name: "Free on this \(device)"))
        }
        if speed != .failed { rows.append(Row(id: "sync-speed", name: "Speed", value: speed.value.map { SyncText.speed($0.bytesPerSecond) })) }
        if speed != .failed, size != .failed, copy?.bytes != 0 {
            var time: String?
            if let copy, let speed = speed.value { time = SyncText.duration(SyncEstimate.seconds(bytes: copy.bytes, files: copy.files, speed: speed)) }
            rows.append(Row(id: "sync-time", name: "Copy time", value: time))
        }
        return rows
    }

    private func line(_ row: Row) -> some View {
        HStack(spacing: 10) {
            Text(row.name)
                .themeFont(15)
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
            Spacer(minLength: 10)
            if let value = row.value {
                Text(value)
                    .themeFont(15, .semibold)
                    .monospacedDigit()
                    .foregroundStyle(row.red ? Theme.redText : Theme.ink)
                    .lineLimit(1)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Measuring")
            }
        }
        .frame(height: 36)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(row.id)
    }

    /// The size first and the speed after it, so the listing of the folder doesn't share the network with the
    /// measurement.
    private func measure() async {
        free = SyncEstimate.freeBytes()
        freeChecked = true
        guard let service = model.mac else {
            size = .failed
            speed = .failed
            return
        }
        do {
            size = .done(try await service.syncSize(of: mac, folder: folder, compare: true))
        } catch {
            size = .failed
        }
        guard !Task.isCancelled else { return }
        do {
            speed = .done(try await service.measureSpeed(of: mac))
        } catch {
            speed = .failed
        }
    }
}

/// Sizes, speeds and times of a sync as values: "18.6 GB", "23.4 MB/s", "8 minutes".
enum SyncText {
    /// Gigabytes with one decimal, megabytes and kilobytes whole, in powers of 1000 as iOS counts storage.
    static func size(_ bytes: Int64) -> String {
        let value = Double(max(0, bytes))
        if value >= 999.95e9 { return String(format: "%.1f TB", value / 1e12) }
        if value >= 999.5e6 { return String(format: "%.1f GB", value / 1e9) }
        if value >= 999.5e3 || value == 0 { return "\(Int((value / 1e6).rounded())) MB" }
        return "\(max(1, Int((value / 1e3).rounded()))) KB"
    }

    /// Whole megabytes a second from 10 up, one decimal below that, and kilobytes under a megabyte.
    static func speed(_ bytesPerSecond: Double) -> String {
        let value = max(0, bytesPerSecond)
        if value >= 9.95e6 { return "\(spacedCount(Int((value / 1e6).rounded()))) MB/s" }
        if value >= 999.5e3 { return String(format: "%.1f MB/s", value / 1e6) }
        return "\(max(1, Int((value / 1e3).rounded()))) KB/s"
    }

    /// Seconds under a minute, minutes under an hour, and hours with one decimal above that.
    static func duration(_ seconds: Double) -> String {
        func count(_ n: Int, _ unit: String) -> String { n == 1 ? "1 \(unit)" : "\(spacedCount(n)) \(unit)s" }
        let whole = max(1, Int(seconds.rounded()))
        if whole < 60 { return count(whole, "second") }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return count(minutes, "minute") }
        let hours = (seconds / 360).rounded() / 10
        if hours == hours.rounded() { return count(Int(hours), "hour") }
        return String(format: "%.1f hours", hours)
    }
}

/// The last size of each Mac's folder that Settings showed, by the Mac's id and the folder, so Settings shows it at
/// once while the Mac is asked again.
@MainActor
enum SyncSizeMemory {
    static var bytes: [String: Int64] = [:]
}
