---
level: L3
since: 2026-12-07
human-only: .github/workflows/, supabase/
---
Nocna pętla `/auto-autonomous-run` bierze issues z etykietą `agent-ready`
i merguje tylko zielone PR z etykietą `merge-ready`. CI i migracje Supabase
(`supabase/`) zostają dla człowieka, bo dotykają danych zsynchronizowanych
na wszystkich urządzeniach.
