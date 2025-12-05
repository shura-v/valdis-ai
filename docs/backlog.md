# Backlog

## Jetsam after websocket alert + rename
- Repro: on iPhone, trigger realtime payload alert (websocket error), dismisses instantly, tap “Rename” in chat context menu → app is killed by jetsam.
- Need to profile memory (Allocations / debug memory graph) to find leaking components (alert flow vs rename sheet) and keep the alert visible until provider change.
- Owner TBD; track findings + fix plan here.
