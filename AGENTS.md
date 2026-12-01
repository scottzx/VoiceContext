# AGENTS.md

This file provides guidance to Agents when working with code in this repository.

## Behavioral Guidelines

These are universal behavioral principles to reduce common LLM coding mistakes. They apply to all work in this project unless explicitly overridden by a user instruction.

**Tradeoff:** These guidelines bias toward caution over speed. For trivial tasks, use judgment.

### 1. Think Before Coding

**Don't assume. Don't hide confusion. Surface tradeoffs.**

Before implementing:

- State your assumptions explicitly. If uncertain, ask.
- If multiple interpretations exist, present them - don't pick silently.
- If a simpler approach exists, say so. Push back when warranted.
- If something is unclear, stop. Name what's confusing. Ask.

### 2. Simplicity First

**Minimum code that solves the problem. Nothing speculative.**

- No features beyond what was asked.
- No abstractions for single-use code.
- No "flexibility" or "configurability" that wasn't requested.
- No error handling for impossible scenarios.
- If you write 200 lines and it could be 50, rewrite it.

Ask yourself: "Would a senior engineer say this is overcomplicated?" If yes, simplify.

### 3. Surgical Changes

**Touch only what you must. Clean up only your own mess.**

When editing existing code:

- Don't "improve" adjacent code, comments, or formatting.
- Don't refactor things that aren't broken.
- Match existing style, even if you'd do it differently.
- If you notice unrelated dead code, mention it - don't delete it.

When your changes create orphans:

- Remove imports/variables/functions that YOUR changes made unused.
- Don't remove pre-existing dead code unless asked.

The test: Every changed line should trace directly to the user's request.

### 4. Goal-Driven Execution

**Define success criteria. Loop until verified.**

Transform tasks into verifiable goals:

- "Add validation" → "Write tests for invalid inputs, then make them pass"
- "Fix the bug" → "Write a test that reproduces it, then make them pass"
- "Refactor X" → "Ensure tests pass before and after"

For multi-step tasks, state a brief plan:

```
1. [Step] → verify: [check]
2. [Step] → verify: [check]
3. [Step] → verify: [check]
```

Strong success criteria let you loop independently. Weak criteria ("make it work") require constant clarification.

---

**These guidelines are working if:** fewer unnecessary changes in diffs, fewer rewrites due to overcomplication, and clarifying questions come before implementation rather than after mistakes.

## Repository Ownership and Upstream

- `voice_type` is the sole product development and delivery repository. Make recording, Agent, and integration changes here.
- Track Agent upstream directly from `https://github.com/OpenMinis/OpenMinis.git` (`main`; local remote name `openminis`).
- `1agents_phone` is historical import provenance only; do not maintain it as a second product repository or require its checkout for builds.
- Preserve imported fork customizations and fusion changes in `Vendor/Phone`. Do not merge the upstream repository into the product root or overwrite the vendored tree.
- Follow `docs/architecture/openminis-upstream.md` for provenance and update procedure.

## iOS Runtime Verification

- **Single-Simulator Limit (Strict)**: iOS Simulator testing is permitted **only** through `tools/integration/sim_guard.sh` / `tools/integration/test_simulator.sh`, which enforces a host-wide lock (`/tmp/voice_type_ios_simulator.lock`) and guarantees **at most 1 booted iOS Simulator across all branches, worktrees, and subagents at any time**. Never create extra simulators or boot a second simulator directly with `simctl` / `xcodebuild`; shut the simulator down after tests complete to protect host memory.
- Run the app or tests on a physical iOS device only after the user gives explicit authorization for that run (use `tools/integration/deploy_device.sh` to install the isolated `YiJie.speech-note.dev` variant without touching production `YiJie.speech-note`).
- Without explicit authorization for a physical-device run, limit device verification to `generic/platform=iOS` builds (`tools/integration/build_device.sh`), host test suites, and guarded single-simulator tests.

## Packaging and Build Artifacts

- Reuse `tools/integration/build_device.sh` and its fixed `build/VoiceContextAgent` / `build/PhonePackages` directories. Use `--signed` when a signed local installation package is needed; this does not install or run the app.
- Package existing signed apps with `tools/integration/package_ipa.py [development|production]`. Keep its fixed per-variant IPA path; use `--output` to preserve an existing download service's IPA path.
- Keep task-specific logs, hashes, and installation receipts, but do not retain task-specific copies of `.app`, IPA, or `staging/Payload` after packaging. The packager removes its temporary Payload on success and failure.
- Preserve release `.xcarchive` / dSYM history and reusable dependency caches. Do not delete an entire distribution directory while its download service is active.

## Design System

Always read `DESIGN.md` before making any visual or UI decision. All typography, colors, spacing, layout, motion, component hierarchy, and prohibited patterns are defined there. Do not deviate without explicit user approval. During UI review or QA, flag any implementation that conflicts with `DESIGN.md`.
