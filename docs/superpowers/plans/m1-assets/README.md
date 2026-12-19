# M1 assets

Working prototypes from the M1 research (2026-12-18), copied here so the M1 plan
(`../2026-12-19-orion-m1-skeleton.md`) can cite stable paths. They are starting points, not
product code: the plan says what to change when each one is copied into `app/`, `brain/` or
`scripts/`. No personal data is in any of them. The prototypes used throwaway bundle IDs
ending in `.proto.xcode` / `.proto.spm`; the real IDs are set by the plan.

| Path | What it is |
|---|---|
| `xcode/project.pbxproj` | Hand-written Xcode project (route a): objectVersion 77, synchronized root groups `Orion` and `OrionTests`, a `Config` group, hosted test target, empty build phases, every setting taken from an xcconfig via `baseConfigurationReference`. Built and tested with xcodebuild on Xcode 27.3. |
| `xcode/Config/Orion.xcconfig` | App target settings used by the prototype (MainActor default isolation, generated Info.plist, LSUIElement, hardened runtime, entitlements path, optional `#include? "Signing.local.xcconfig"`). Signs ad hoc; the real file signs with Apple Development. |
| `xcode/Config/OrionTests.xcconfig` | Hosted test target settings (`TEST_HOST`, `BUNDLE_LOADER`). |
| `xcode/Config/designated.req` | Example explicit designated requirement, injected with `OTHER_CODE_SIGN_FLAGS = --requirements=...`; proved the DR stays identical across rebuilds. |
| `xcode/Orion/Orion.entitlements` | The only two entitlements Orion ships: audio-input and apple-events. No sandbox key. |
| `xcode/Orion/FloatingPanel.swift` | Non-activating `NSPanel` that becomes key without activating Orion, plus a minimal SwiftUI text field. Verified: takes typing, frontmost app unchanged. |
| `spm-fallback/` | Route (c) fallback if xcodebuild ever blocks: a SwiftPM package with MainActor default isolation, `scripts/bundle.sh` that assembles and signs `Orion.app` by hand, and its Info.plist and entitlements. Not used unless route (a) fails. |
| `persona/persona_checks.py` | The persona post-filter regex families (BANNED, ACTION, TOOL, MEMORY), the normalizer and the negation rule. Verified against the 24 cases and all 30 M0 chat replies. |
| `persona/persona_cases.json` | The 24 verified cases (3 positive and 3 negative per family) used as test fixtures. |
| `persona/persona_prompts.json` | The 30 persona eval prompts with their `expect` notes. |
