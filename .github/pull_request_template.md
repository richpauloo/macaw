**What this changes, and why**


**How I tested it**
- [ ] `swift test`
- [ ] `scripts/smoke-test.sh` (paste the summary line)
- [ ] By hand, if it touches the app: dictate with the shortcut and with fn fn, cancel with Esc, copy from Recent, change the shortcut

**Checklist** (see CONTRIBUTING.md)
- [ ] No dictated text is logged, printed or stored
- [ ] No new network access; any new download is pinned to a version and checksum
- [ ] New logic in DictateCore has tests (property tests for parsers and state machines)
