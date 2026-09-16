# Calendar request and state contracts

From the repository root on macOS with Swift 6 / Xcode:

```sh
python3 Tests/CalendarContract/run.py /tmp/keyatlas-calendar-contract-unique
```

The output directory must not exist. `run.py` stages byte-for-byte copies of the
**production** CalendarViewModel, APIClient, CalendarResponse/CalendarEvent,
Project and model dependencies, and records their SHA-256 hashes. Only Keychain
storage is replaced, using the existing memory-only profile-suite double. No
external packages, real credentials, app host, or live network are used.

The serialized Swift Testing suite has 10 definitions / 18 cases. A catch-all
URLProtocol captures actual URLRequests and holds each response until explicitly
released. Tests cover:

- UTC initial selection across both sides of a year boundary; GET month/year.
- Every next/previous arrow, December/January rollover and return visits.
- Stale success/error/loading updates, including same-month overlaps and A/B/A.
- Latest errors surviving older completions; retry clearing errors and refetching.
- Pull-refresh's shared load entry point, with seeded URLCache and no-store checks.
- Empty January events with six delivery quarters, and navigation out of emptiness.
- Actual snake-case decoding, UTC day/month filtering, fractional/offset dates,
  invalid dates, missing arrays, malformed-response errors and recovery.

To check device-zone independence, rerun the built suite with `TZ=America/Los_Angeles`
and `TZ=Pacific/Kiritimati` (for example `env TZ=Pacific/Kiritimati swift test
--package-path /tmp/keyatlas-calendar-contract-unique --skip-build`).

The existing exact-event-SHA workflow runs this suite beside DiscoveryContract
and ProfileRequestContract on the host and an available iOS simulator, retains
source manifests/logs/xcresults, and still requires the submission contract and
full unsigned app build. Local simulator equivalent:

```sh
xcodegen generate --spec /tmp/keyatlas-calendar-contract-unique/project.yml
xcodebuild -project /tmp/keyatlas-calendar-contract-unique/CalendarContract.xcodeproj \
  -scheme CalendarContract -destination 'platform=iOS Simulator,id=YOUR_SIMULATOR_UUID' \
  -derivedDataPath /tmp/keyatlas-calendar-contract-unique/DerivedData \
  -resultBundlePath /tmp/keyatlas-calendar-contract-unique/CalendarContract.xcresult \
  CODE_SIGNING_ALLOWED=NO test
```

This verifies client request/decoder/state behavior, not live server completeness
or SwiftUI gesture/rendering behavior. Independent app QA must verify arrows on
empty/loading/error states, date labels/grid alignment, pull-to-refresh gestures,
and the unchanged Deliveries list/navigation. Do not claim UI verified from these
hostless contracts alone.
