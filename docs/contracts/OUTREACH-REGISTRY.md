# OUTREACH-REGISTRY - pointer

| Field | Value |
| --- | --- |
| Contract | `OUTREACH-REGISTRY` |
| Version | 0.1, draft |
| Home | the shared contracts catalog, domain `outreach-registry/` (the path is in [CLAUDE.md](../../CLAUDE.md)) |
| Role | **owner**: `sza-unified-rules` owns the contract for tracking public reviews, forum threads, promotions, replies, and release posts across portfolio outreach tooling |

## What this repo owns

`sza-unified-rules` is the contract owner (`since: 2026-12-20`). The contract defines the versioned JSON schema (`"1"`) and normative rules (rules 1-7) for five outreach record kinds (`review`, `forum-thread`, `promotion`, `reply`, `release-post`):

- deterministic `sourceId` tuples (`platform`, `kind`, `externalId`, and `url` when public) so re-observations correlate without duplicates;
- UTC ISO-8601 observation timestamps (`observedAt` required, `publishedAt`, `updatedAt`);
- closed state vocabulary (`discovered`, `drafted`, `pending-approval`, `published`, `updated`, `archived`, `unavailable`, `access-restricted`) with `pending-approval` and owner-approval provenance required before outward actions enter `published`;
- explicit `unavailable` and `access-restricted` handling so unreachable sources are never reported as zero activity;
- compliance boundaries prohibiting automated bypass of sign-in, CAPTCHA, anti-bot gates, or moderation queues.

## Pointers and references

Cite this contract everywhere by id and rule (`OUTREACH-REGISTRY` rules 1-7), never by catalog filesystem path.
