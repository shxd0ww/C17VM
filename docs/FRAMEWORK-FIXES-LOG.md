# Framework fixes log

This file is the record of **actually applied** fixes, each tied to a real log
line and a re-test. It is intentionally empty: no Android boot has been
attempted in this repository, so there are no observed crashes to fix yet.

Do not add speculative entries here. The anticipated first pass lives in
[`FRAMEWORK-FIXES.md`](FRAMEWORK-FIXES.md); this file is only for confirmed
work.

## Template

```
### Fix N — <short title>

- Milestone: <1..9>
- Trigger (exact log):
    <paste the serial/logcat line>
- Diagnosis:
    <missing service / library / property>
- Change:
    <file(s) and what changed>
- Re-test:
    <command and result; did system_server stay up past the previous point?>
```

## Entries

(none yet)
