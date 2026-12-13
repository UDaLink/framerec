import Foundation
import Darwin
import FrameRecCore
import FrameRecEngine

/// Two kinds of measurement live here.
///
/// `FrameRecBench` with no arguments runs the micro-benchmarks that need no screen:
/// frame-pump throughput, click-ring planning, manifest IO, bitrate policy. They are
/// deterministic enough to gate a release on.
///
/// `FrameRecBench --live <pid> [seconds]` samples a running FrameRec, which is how
/// the memory and CPU budgets in README.md are checked. Point it at the app while it
/// records a 1080p60 display.

let arguments = CommandLine.arguments

func nanoseconds(_ body: () -> Void) -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    body()
    let end = DispatchTime.now().uptimeNanoseconds
    return Double(end - start)
}

func report(_ name: String, iterations: Int, elapsed: Double, unit: String = "ops") {
    let perSecond = Double(iterations) / (elapsed / 1_000_000_000)
    let perOp = elapsed / Double(iterations)
    let padded = name.padding(toLength: 34, withPad: " ", startingAt: 0)
    print(String(format: "%@ %10.2f ms/op %14.0f %@/s", padded, perOp / 1_000_000, perSecond, unit))
}

// MARK: - Live sampler

func sampleLive(pid: pid_t, seconds: Double) {
    func taskInfo() -> proc_taskinfo? {
        var info = proc_taskinfo()
        let size = MemoryLayout<proc_taskinfo>.stride
        let result = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, Int32(size))
        return result == size ? info : nil
    }

    guard let first = taskInfo() else {
        print("could not read pid \(pid) — is FrameRec running?")
        exit(1)
    }

    let firstCPU = first.pti_total_user + first.pti_total_system
    let start = DispatchTime.now().uptimeNanoseconds
    print(String(format: "sampling pid %d for %.0f s…", pid, seconds))
    Thread.sleep(forTimeInterval: seconds)
    guard let last = taskInfo() else { exit(1) }
    let end = DispatchTime.now().uptimeNanoseconds

    let elapsed = Double(end - start)
    let cpuDelta = last.pti_total_user + last.pti_total_system - firstCPU
    let cpuPercent = Double(cpuDelta) / elapsed * 100
    let rssMB = Double(last.pti_resident_size) / 1_048_576
    let growthMB = Double(Int64(last.pti_resident_size) - Int64(first.pti_resident_size)) / 1_048_576

    print(String(format: "resident memory       %8.1f MB", rssMB))
    print(String(format: "growth over window    %+8.1f MB", growthMB))
    print(String(format: "cpu                   %8.1f %% of one core", cpuPercent))
}

// MARK: - Micro benchmarks

func runMicroBenchmarks() {
    print("FrameRec micro-benchmarks\n")

    // Frame pump: 10k synthetic 120 Hz frames with a one-second pause in the middle.
    var pump = FramePump()
    let frames = 10_000
    var produced = 0
    let pumpTime = nanoseconds {
        for index in 0..<frames {
            let timestamp = FrameTimestamp(nanoseconds: Int64(index) * 8_333_333)
            let frame = VideoFrame(
                timing: timestamp,
                size: PixelSize(width: 1920, height: 1080),
                sequence: UInt64(index),
                buffer: OpaqueSampleBuffer(NSObject())
            )
            _ = pump.ingest(frame)
            produced += 1
        }
    }
    report("frame pump ingest", iterations: frames, elapsed: pumpTime)

    // Click-ring planning: eight live clicks, the worst realistic case for the
    // optional highlight path. The native path never calls this planner.
    let clickSettings = CursorSettings(
        mode: .enhanced,
        clickHighlightRadius: 30,
        clickHighlightDuration: FrameTimestamp(milliseconds: 500)
    )
    let clicks = (0..<8).map { index in
        ClickHighlight(
            timestamp: FrameTimestamp(milliseconds: Int64(index) * 10),
            position: PixelPoint(x: Double(index * 200), y: Double(index * 120)),
            button: .left
        )
    }
    let ringIterations = 100_000
    let ringTime = nanoseconds {
        var count = 0
        for step in 0..<ringIterations {
            let timestamp = FrameTimestamp(milliseconds: Int64(step % 600))
            count &+= ClickHighlightPlanner.rings(
                at: timestamp,
                clicks: clicks,
                origin: .zero,
                scaleFactor: 2,
                settings: clickSettings,
                outputSize: PixelSize(width: 3840, height: 2160)
            ).count
        }
        _ = count
    }
    report("click ring planning (8 clicks)", iterations: ringIterations, elapsed: ringTime)

    // Manifest IO.
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("framerec-bench-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SessionStore()
    var manifest = RecordingManifest(
        configuration: RecordingConfiguration(source: .display(DisplayIdentifier(rawValue: 1))),
        source: CaptureSourceDescription(kind: .display, displayName: "Bench"),
        preparation: CapturePreparation(
            sourceDescription: CaptureSourceDescription(kind: .display, displayName: "Bench"),
            pixelSize: PixelSize(width: 1920, height: 1080),
            scaleFactor: 2,
            frameRate: .fps60
        ),
        videoTrack: VideoTrackRecord(codec: .h264, pixelSize: PixelSize(width: 1920, height: 1080), frameRate: .fps60, averageBitrate: 16_000_000),
        rawVideoFilename: "bench.mp4"
    )
    manifest.fragments = (0..<3_600).map {
        FragmentRecord(index: $0, byteOffset: Int64($0) * 2_000_000, duration: FrameTimestamp(milliseconds: 1000), videoFrames: 60, audioFrames: 94)
    }
    let manifestURL = directory.appendingPathComponent("recording.json")
    let writes = 500
    let writeTime = nanoseconds {
        for _ in 0..<writes { try? store.write(manifest, to: manifestURL) }
    }
    report("manifest write (1 h, 3600 frags)", iterations: writes, elapsed: writeTime)
    let readTime = nanoseconds {
        for _ in 0..<writes { _ = try? store.read(from: manifestURL) }
    }
    report("manifest read  (1 h, 3600 frags)", iterations: writes, elapsed: readTime)

    // Bitrate policy.
    let bitrateIterations = 200_000
    let bitrateTime = nanoseconds {
        var sink = 0
        for index in 0..<bitrateIterations {
            sink &+= BitratePolicy.bitrate(
                for: PixelSize(width: 1920, height: 1080),
                frameRate: index % 2 == 0 ? .fps60 : .fps30,
                preset: .standard,
                codec: .h264
            )
        }
        _ = sink
    }
    report("bitrate policy", iterations: bitrateIterations, elapsed: bitrateTime)

    print("\nproduced \(produced) frames through the pump")
    print("live budgets: FrameRecBench --live <pid> 30")
}

if arguments.count >= 3, arguments[1] == "--live", let pid = pid_t(arguments[2]) {
    let seconds = arguments.count >= 4 ? (Double(arguments[3]) ?? 30) : 30
    sampleLive(pid: pid, seconds: seconds)
} else if arguments.count >= 2, arguments[1] == "--live" {
    print("usage: FrameRecBench --live <pid> [seconds]")
} else {
    runMicroBenchmarks()
}
