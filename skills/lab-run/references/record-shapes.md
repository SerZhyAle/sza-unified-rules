# Lab run record shapes and ticket template

Reference for [lab-run](../SKILL.md). Follows the exchange scenario catalog proposal
(`test-lab/PROPOSAL-2026-12-11-exchange-scenario-catalog.md`, schema `fms-exchange-lab-scenarios/1`) and `CHECK-VERDICT`.

## Run folder layout

Every run creates `<lab>\runs\<yyyyMMdd-HHmmss>-<scenario-id>\` and writes files in this order as the run progresses:

- `meta.json` - written before step 1
- `step-01.json`, `step-02.json`, .. - written immediately after each step completes
- `captures/` - raw local UI dumps, DOM snapshots, logs, and screenshots (never committed or published)
- `lexicon-hits.json` - aggregated novice-lexicon scan results across captured screens
- `verdict.json` - final `CHECK-VERDICT` outcome, measures, and `TEST-LAB` equipment record
- `findings.json` - defects/lexicon hits found and the ticket ids filed for each
- `summary.md` - human-readable run report with explicit not-covered list

## `meta.json`

```json
{
  "schema": "lab-run-meta/1",
  "scenarioId": "F11-01",
  "catalogSchema": "fms-exchange-lab-scenarios/1",
  "worlds": ["a", "b"],
  "startedAt": "2026-12-11T17:00:00Z",
  "sessionId": "<SZA_AGENT_ID>",
  "leasedKeys": ["node:W25", "RFCR110NBQJ"],
  "equipment": [
    { "node": "MARK", "testLabAlias": "MARK", "program": "canon-harness", "build": "local", "version": "main" },
    { "node": "phone", "testLabAlias": "Pixel-phone", "program": "fms-a-phone", "build": "debug", "version": "2.61.0" }
  ]
}
```

## `step-NN.json` (written immediately per step)

```json
{
  "step": 1,
  "world": "a",
  "by": "sender",
  "via": "novice",
  "do": "find the way to write a task note on the phone and write it",
  "startedAt": "2026-12-11T17:00:05Z",
  "finishedAt": "2026-12-11T17:00:18Z",
  "outcome": "PASS",
  "observe": "2 screens; project list shown by display name without codes",
  "measures": { "actions": 3, "screens": 2, "questions": 0, "waitMs": 420 },
  "captureFile": "captures/step-01-phone.xml",
  "lexicon": { "language": "ru", "hardHits": 0, "softHits": 1, "allowedUnits": 0 }
}
```

`outcome` per step uses `PASS`, `FAIL`, `COULD NOT VERIFY`, or `SKIPPED`.

## `lexicon-hits.json`

```json
{
  "schema": "lab-run-lexicon/1",
  "scenarioId": "F11-01",
  "screensScanned": 4,
  "hardFindings": [
    {
      "step": 2,
      "program": "fms-a-phone",
      "node": "phone",
      "language": "ru",
      "termId": "port",
      "matchedText": "Address (host:port)",
      "captureFile": "captures/step-02-phone.xml"
    }
  ],
  "softCounts": { "server": 1, "address": 1 },
  "allowedUnits": { "DEVICE-EXCHANGE:DE": 1 }
}
```

## `verdict.json`

```json
{
  "schema": "lab-run-verdict/1",
  "scenarioId": "F11-01",
  "verdict": "FAIL",
  "finishedAt": "2026-12-11T17:02:10Z",
  "worldsRun": ["a"],
  "notCovered": ["world b skipped due to unavailable home-server host"],
  "proves": ["DEVICE-EXCHANGE:FC", "DEVICE-EXCHANGE:FD"],
  "measures": {
    "actions": 7,
    "screens": 3,
    "questions": 0,
    "tech-words": { "hard": 1, "soft": 2 },
    "waitMs": 12400,
    "bytes": 1024
  },
  "decide": [
    { "criterion": "at most four screens without a technical word", "outcome": "FAIL", "note": "1 hard hit on step 2" }
  ]
}
```

## `findings.json` and ticket text template

```json
{
  "schema": "lab-run-findings/1",
  "scenarioId": "F11-01",
  "filed": [
    {
      "kind": "lexicon-hard-hit",
      "owner": "fms-a",
      "ticket": "fms-a:S5601",
      "dedupQuery": "F11-01 host:port"
    }
  ]
}
```

Pass a plain-English `-TextFile` to `tools/harness/portfolio/spec-draft.ps1 -Project <owner> -TextFile <file> -DedupQuery "<scenario-id> <short-symptom>"`:

```text
[<scenario-id> / world <a|b|c>] <concise defect or hard novice-lexicon hit>

Scenario: <scenario-id> - <scenario title>
Equipment (TEST-LAB): <node / alias, program, build, version>
Observed: <what happened or exact UI string shown on screen in language <code>>
Expected: <scenario decide / failure expectation / novice-lexicon rule>
Proves: <CONTRACT:ITEM list>
Local evidence: <lab>\runs\<stamp>-<scenario-id>\ (step-NN.json, captures/..)
```
