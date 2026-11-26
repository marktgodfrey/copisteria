# 4096-pixel scan investigation

The iPhone 16 Pro report `JetsamEvent-2026-11-15-221602.ips` confirms that iOS
killed `CopisteriaCamera` at 10:16 PM Pacific on November 15, 2026, for
`per-process-limit`. The app was frontmost and the largest process. It had
216,064 resident pages at 16,384 bytes per page: 3,539,992,576 bytes, or
3.297 GiB. An earlier 10:07 PM app report describes a process-exit watchdog;
it is a separate incident.

## Controlled comparison

Release CLI scans on the Mac used the same local copista-28m model, CPU-only
compute, and the same page raster reconstructed from the supplied screenshot.
The raster includes the visible detection overlay; it is a memory reproduction,
not an accuracy comparison against the original camera photo.

| Detector long side | Padded input | Peak physical footprint | Scan wall time, including model setup |
| --- | --- | --- | --- |
| 2048 | 1248 × 2048 | 785.9 MiB | 1.784 s |
| 4096 | 2464 × 4096 | 3037.6 MiB | 6.444 s |

Both scans completed on the Mac. Both peaks were already recorded immediately
after `backbone.predict`, before copying the output feature map to Swift.
These are Mac measurements, not iPhone performance measurements. Together with
the phone's memory-limit report, they identify full-page backbone inference as
the main memory problem. Removing only the later feature-map copy would not
remove the observed peak.

The app retains its 2048-pixel iOS inference cap, including adaptive scans.
Supporting 4096 on the phone needs a bounded-memory inference approach, such
as overlapping tiles with coordinate remapping and cross-tile suppression, or
validation of a smaller model. Increasing the accepted tensor dimensions alone
does not address this failure.

Filtered phone evidence and both per-stage traces are saved under
`out/diagnostics/4096-scan/`. The phone extract includes only the relevant app's
memory statistics.

## Opt-in stage logs

Set `COPISTERIA_SCAN_DIAGNOSTICS=1` in the launch environment. Each detector
invocation writes a unique JSONL file under the process's
`Caches/copisteria-scan-diagnostics/` directory and prints its path to stderr.
Each checkpoint records dimensions, elapsed time, current and peak physical
footprint, plus available process memory on iOS. Every line is synchronized
before the next inference stage. No image pixels or recognized content are
logged. Diagnostic I/O failures do not fail the scan.

For example, after building the release CLI:

```sh
COPISTERIA_SCAN_DIAGNOSTICS=1 /private/tmp/sh-omr-swift-build/release/copisteria-scan \
  out/coreml /path/to/page.png /private/tmp/scan-4096.json 4096
```

The same environment variable can be enabled in Xcode's Run scheme for device
investigations. It does not bypass the iOS resolution cap. Logs from a deployed
build can be retrieved through the app's data container with Xcode or
`devicectl device copy from`, using the `appDataContainer` domain and the bundle
identifier `org.copisteria.CameraTest`.
