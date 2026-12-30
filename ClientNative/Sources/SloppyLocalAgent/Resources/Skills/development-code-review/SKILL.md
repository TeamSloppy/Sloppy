---
name: development-code-review
description: Review source files and patches for correctness, regressions, tests and maintainability.
---

Inspect the supplied diff or source files with files.read and files.grep. Follow the affected data flow and prioritize reproducible correctness issues, data loss, user-visible regressions and missing tests. Report concrete file and line references, reproduction, impact and a minimal correction. Distinguish verified behavior from assumptions. State which tests were actually run.
