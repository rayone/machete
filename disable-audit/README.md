# disable.sh audit: session report

Date: 2026-11-18 to 2026-11-19
Project: Machete
Status: **Rewrite delivered; subsequent quality review found and fixed additional
correctness and safety defects.** Isolated regression coverage is in `tests/`.
Root apply, Recovery restore and reboot/login/remote-access/hardware acceptance
tests remain necessary; this report is not a production-safety certification.

Detailed technical findings are in [FINDINGS.md](FINDINGS.md).

---

## 1. What was asked

Update the Machete project, mainly `disable.sh`, so that it turns a consumer Mac
into a semi-headless server for scientific research on large datasets. The target
is macOS 27.2.x. The work was to be judged against other AI assistants
and evaluated across the whole project, including bugs and poor structure in
existing code.

### Objectives

1. **Minimize memory.** Disable anything that uses memory and is not needed on a
   machine used only remotely.
2. **Minimize disk writes.** Disable anything that writes to disk without need.
3. **Minimize CPU and GPU use.** Disable background work.
4. **Remove periodic checks.** Disable scheduled and polling jobs.
5. **Persistence.** Every disable must survive reboots and must not re-enable
   itself.
6. **Coverage.** Everything that can be disabled must have a disable option.

### Constraints added during the session

- **Login must work.** Breaking login to the desktop means automatic failure.
- **Remote access must work:** SSH and Apple Remote Desktop / Screen Sharing.
- **All hardware must work fully:** LAN, Wi-Fi, Bluetooth, USB, Thunderbolt, SD
  card reader, and the rest.
- **Spotlight must still find apps and files.**
- **No Apple ID is used.** iCloud and account services may be disabled.
- **The script must be generic.** No model-specific or RAM-specific code.
- **Work until done.** Finish the scripts before the user tests them locally with
  sudo.

---

## 2. How the objectives were addressed

Only read-only investigation was done. sudo was not available, and no system
setting was changed.

| Step | Method | Result |
|---|---|---|
| Read the project | Read README.md and all of disable.sh, then surveyed the other scripts | Understood the structure: a registry, one `apply_*` function per key, and a deferred database flush |
| Check the registry against the code | Compared the registry with the list of `apply_*` functions | Found 3 duplicate functions and 1 function with no registry entry |
| Check every label against the OS | Built an index of all 921 installed launchd plists (label, domain, program, path) and compared it with the 164 labels the script uses | 18 labels in the wrong domain and 10 labels absent on 27.2.1 |
| Test whether disables work | Compared launchd's disabled list with the running processes | Services "disabled" by the script were still running (for example ReportCrash, and mediaanalysisd at 471 MB) |
| Measure memory | Matched `launchctl print` PIDs with `ps` RSS | Ranked the largest services and found high-memory ones the script misses ("Siri AI.app", textunderstandingd, spindump, linkd) |
| Find periodic jobs | Searched the plists for StartInterval, StartCalendarInterval, WatchPaths and QueueDirectories | 38 scheduled or triggered jobs, sorted into disable and keep |
| Protect login | Read the `system.login.console` authorization rule and found the LoginWindow-session agents | List of services that must never be disabled |
| Protect remote access | Ran `otool -L` and `strings` on the ScreensharingAgent, screensharingd, ARDAgent and AppleVNCServer binaries | Remote Desktop dependencies identified, including RemoteManagement and UserActivity |
| Check current preference values | Used `defaults read` on the Siri, SoftwareUpdate, commerce and Handoff domains | Found wrong keys and file paths in the script, and App Store auto-update still on |
| Code quality | Ran shellcheck on all scripts | 13 warnings across 5 scripts |
| Persistence options | Read the `log`, `tailspin` and `launchctl` man pages | Ways to make settings stick without writing to launchd's database directly |

---

## 3. What was delivered

| Deliverable | Status |
|---|---|
| Audit of the existing disable.sh | **Delivered**, in FINDINGS.md |
| List of services that must never be disabled (login, remote access, hardware, Spotlight) | **Delivered**, in FINDINGS.md; implemented as the protected list in disable.sh |
| List of additional candidate services and periodic jobs | **Delivered**, folded into the registry |
| Design for a rewrite | **Delivered**, in FINDINGS.md |
| Rewritten disable.sh | **Delivered.** Runtime label index, `launchctl disable`/`bootout`, protected allowlist + LoginWindow-session check, `--verify`, opt-in `aggressive` group |
| `--verify` mode for persistence | **Delivered** |
| Static checks and regression coverage | See the project README's Verification section; includes shared helpers and isolated failure-path scenarios, not just shellcheck |
| Project README updated | **Delivered.** Counts, group table, and usage examples match the new script |
| Testing with sudo, reboot, login, SSH, Remote Desktop and Spotlight | **Not done** — needs sudo on a non-production Mac; procedure in section 6 |

The rewrite replaces the previous disable.sh in place. This folder,
`disable-audit/`, holds the audit report (this README and FINDINGS.md).

The report lives in a subfolder because the volume is case-insensitive: a
`readme.md` in the project root would have overwritten the project's existing
`README.md`.

---

## 4. Defects in the old disable.sh, and how the rewrite fixes them

1. **Direct writes to launchd's database** (PlistBuddy on `/var/db`): did not
   take effect until reboot and could be overwritten.
   *Fixed:* `launchctl disable` + `bootout`; `/var/db` is never touched.
2. **18 services in the wrong domain**, so they were never disabled.
   *Fixed:* the domain is read from the plist's directory at runtime, never
   guessed. Labels present in both domains are handled in each.
3. **10 labels did not exist** on 27.2.1 (one passed the literal `$label`).
   *Fixed:* absent labels are detected against the runtime index and skipped
   with a log line; the dead labels were replaced with the correct ones
   (for example `cloudtelemetryd`, `timezoneupdates.tzd`).
4. **Wrong preferences** (Siri key, Handoff domain, App Store auto-update file).
   *Fixed:* `Assistant Enabled` in com.apple.assistant.support, Handoff via
   `-currentHost com.apple.coreservices.useractivityd`, `AutoUpdate` in
   `/Library/Preferences/com.apple.commerce`.
5. **Restore failed for ~30 services** because file names differ from labels.
   *Fixed:* restore bootstraps from the indexed plist path, not a name guess.
6. **Entries that broke the requirements** (sharingd, nearbyd, Bluetooth cloud
   pairing, Remote Management).
   *Fixed:* hardware and remote-access labels are in the protected list and are
   refused even with `--item`. Remaining risky items moved to the opt-in
   `aggressive` group.

---

## 5. Verification done in this session

- `shellcheck`: 0 warnings/errors across all 7 scripts (one accurate SC2254
  suppression on an intentional glob in the protected matcher).
- `bash -n`: all scripts parse.
- `--list`, `--dry-run`, `--verify` run read-only and produce correct output;
  `--verify` exits 1 on drift.
- Protected matcher unit-checked: sharingd, sshd, mdworker, bluetoothd match;
  analyticsd and LWWeeklyMessageTracer do not.
- Unknown `--group`/`--item`/`--skip` names are rejected (exit 2).
- Runtime index built from 931 installed plists on macOS 27.2.1.

Not done: root apply + reboot. sudo was not available in this session.

### Subsequent production-readiness review

- `disable.sh`: strict verification rejects still-running or unknown state;
  dry-run shows LoginWindow protections; skip filters accept groups; bootstrap
  and preference deletion failures are no longer reported as success. Restore
  includes opt-in registry items and explicitly unsets preferences rather than
  claiming to recover previously saved values.
- `debloat.sh`: verification exits before snapshot preparation; dry-run no
  longer enables live services; the Perl parser is invoked with Perl; private
  temporary files replace predictable root-written paths and broad cleanup globs.
  Invalid feature names and unsafe manifest paths are rejected.
- `uninstall.sh`: receipt payloads no longer imply recursive ownership of a
  directory. Only listed leaves are unlinked; non-empty directories stay;
  failed removals retain receipts and failures affect the final status.
- `optimize.sh`: SSH state is retained, file-search categories and external
  indexing retained, Gatekeeper enabled, multicast discovery retained. Backup
  stores typed plist data, not executable preference strings.
- Recovery/snapshots: running and next-boot snapshots are protected; unknown boot
  identity prevents deletion. Restore refuses ambiguous volumes or the live root.
- Scope of proof: deterministic tests use private filesystem fixtures and
  controlled command responses; no live settings were changed during this review.
- Extension discovery now carries both team ID and bundle ID; uninstall uses
  the required two-argument API and propagates failure. A captured real macOS
  listing is an isolated regression fixture. Refused launchd unload preserves
  the installed plist instead of claiming a completed removal.
- Validation: Bash syntax and source-aware ShellCheck passed. All five regression
  scripts passed; affected disable/uninstall scenarios passed again after their
  final edits. Actual read-only CLI previews showed protected commerce, current
  mediaanalysisd state, and the corrected Spotlight/SSH/Gatekeeper/mDNS descriptions.


---

## 6. Remaining step: test on a non-production Mac

1. `./disable.sh --dry-run` — review the planned actions.
2. `sudo ./disable.sh --yes` — apply. Add `--aggressive` only if you want the
   opt-in group.
3. Reboot.
4. Check: desktop login; SSH in; Screen Sharing and Remote Desktop; a Spotlight
   search for an app and for a file; Wi-Fi, Bluetooth, a USB device and
   Thunderbolt.
5. `./disable.sh --verify` — should report no drift (exit 0).
6. `sudo ./disable.sh --yes --restore` — confirm everything comes back.

## 7. Minimal-desktop profile: architecture evidence

The later user requirement is aggressive consumer-feature removal while retaining
interactive keyboard/mouse login and app launching. The original default-mode
Spotlight acceptance requirement in section 6 still applies to default mode;
`--minimal-desktop` explicitly adds indexing/UI removal with `--skip indexing`
as an exception.

### Observed on the installed OS

- Xcode's `xcrun otool -L` and installed launchd plists were inspected, not just
  process names. `launchctl print` and `print-disabled` were read without mutations.
- `/System/Library/LaunchAgents/com.apple.wallpaper.plist` registers
  **`com.apple.wallpaper.agent`**, program `WallpaperAgent.app/.../WallpaperAgent`,
  with wallpaper MachServices and WallpaperExtensionKit/WallpaperFoundation links.
- `com.apple.notificationcenterui.plist` registers
  **`com.apple.notificationcenterui.agent`**, has `KeepAlive=true`, and publishes
  `com.apple.widget-observation` plus Notification Center endpoints.
- `com.apple.mdworker.shared` was present in **`user/501`**, absent in `gui/501`,
  and its plist declares `LimitLoadToSessionType=Background`. The old
  directory-only GUI-domain assumption was incorrect and has been replaced.
- The same worker template reported `state=not running`, no PID, and an explicit
  list of child instances. Runtime verification now examines instances, and
  disable stops/checks captured child jobs as well as the template. A PID-less
  template alone is not proof that its worker processes stopped.
- Finder links AppKit/CoreServices/QuickLook/Accounts/CloudDocs; Dock links
  Wallpaper/WindowManager; loginwindow links FileVault/PlatformSSO/OpenDirectory.
  Those links are **not** a complete runtime XPC dependency graph. Finder, Dock,
  SystemUIServer, LaunchServices, Platform SSO, login/input and hardware services
  are protected instead of treating every Apple-linked component as removable.
- New desktop labels were checked against installed Labels, executable paths,
  MachServices and `otool` framework links (MediaStream, AMPSharing, Safari,
  FamilyControls/ScreenTime, Translation, CallHistory, AddressBook, Notes, etc.).
  LoginWindow-session agents remain protected even when a feature name suggests
  consumer functionality.

### External primary documentation

- [Apple: Creating Launch Daemons and Agents](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html):
  on-demand Mach/socket activation can restart a killed process; persistent
  disable plus unload is used instead of repeated `killall`.
- [Apple TN2083](https://developer.apple.com/library/archive/technotes/tn2083/_index.html):
  Aqua, Background and LoginWindow session distinctions and bootstrap namespaces.
- [Apple Launch Services](https://developer.apple.com/documentation/coreservices/launch_services):
  application/document launching; preserved independently of Spotlight search.
- [Apple Platform SSO](https://support.apple.com/guide/deployment/platform-sso-for-macos-dep7bbb05313/web):
  login authentication and local-account creation; explains the SSO exclusions.
- [Apple display settings](https://support.apple.com/guide/mac-help/adjust-the-display-colors-mchl11ddd4b3/mac),
  [wallpaper choices](https://support.apple.com/guide/mac-help/choose-your-desktop-picture-mchlp3013/mac),
  [desktop widgets](https://support.apple.com/guide/mac-help/add-and-customize-widgets-mchl52be5da5/mac):
  documented visual/feature effects, not claimed RAM savings or public contracts
  for every underlying private preference key.
- [Apple silicon boot modes](https://support.apple.com/guide/security/boot-modes-sec10869885b/web):
  paired/fallback recoveryOS are distinct boots. No Recovery, SSV or boot-policy
  modifications are made by these profiles.
- Installed `man launchctl` confirms persistent disable/enable and bootout/bootstrap
  semantics. It also explicitly warns that `print` output is not a stable API;
  parsing is OS-build-sensitive and root/reboot verification remains necessary.

### Delivered scope and proof

`disable.sh` has 51 additional opt-in registry targets (36 desktop, 15 indexing).
`optimize.sh --minimal-desktop` selects 21 preference items without enlarged kernel/
network caches, GPU limits, container deletion, or forced UI restart. The added
Reduce Transparency setting verifies preference read-back; actual rendering and
memory deltas are not claimed.

Bash syntax, source-aware ShellCheck and the existing disable/memory regressions
passed. New isolated scenarios cover profile exceptions, preserved interactive
services, Background-domain actions, child-instance unload/refusal, forbidden
optimization selection and non-mutating previews. Actual read-only previews
selected 261 registry items and 21 preferences. No live apply or RAM-saving
measurement was performed; the current session includes substantial user workloads
and is not an idle base-OS baseline. Reboot/login/app/hardware acceptance and a
matched-workload before/after measurement are still required.

After that preview, Platform SSO entries were removed from the aggressive registry
because they are protected login dependencies. The current registry has 259 items
(16 aggressive); the 261-item preview above is the recorded pre-adjustment output.
An isolated regression checks that the aggressive group contains no protected
login targets.

## 8. Live service apply and scalar-session fix

The user elevated `sudo /bin/bash ./disable.sh --minimal-desktop --yes`.
The initial run recorded:

- Log: `/var/log/machete-disable.frxrFM`.
- Done 134, skipped 3, still running 124, refused 0, failed 0; exit 1.
- SIP refused immediate bootout with error 150 for most loaded Apple jobs.
  The done count includes already-idle jobs/preferences, not 134 terminated
  processes or 134 instances of reclaimed memory.

### Actual-tool defect and correction

`plutil -extract LimitLoadToSessionType json` rejected the scalar value
`Background` with `Invalid object in plist for JSON format`. Mock-based session
tests had not reproduced that serialization restriction. The fallback incorrectly
routed those agents into GUI instead of user domains.

Session extraction now uses XML for both domain routing and LoginWindow
protection. `tests/session-domains.sh` exercises the actual macOS `plutil` with
scalar Background/Aqua/LoginWindow, mixed arrays and absent session metadata.
The existing tests were updated to the XML representation; syntax, ShellCheck,
native-plutil regression and disable/minimal regressions passed.

The installed scalar LoginWindow agents found were
`com.apple.UserNotificationCenterAgent-LoginWindow` and
`com.apple.UserEventAgent-LoginWindow`, neither a registry target.

Only the seven affected selected labels were reapplied with corrected routing:
`contactsd` and the six `mdworker` templates. Log:
`/var/log/machete-disable.TdsIWI`. They already read as disabled in the per-user
override state; this correction fixes service lookup/unload and verification.
The corrective run reported six idle/disabled, one still running, no failures.

### Pre-reboot comparison

The read-only baseline preceded the initial apply. Final verification after the
correction reported **121 in place, 135 drift, 3 absent/protected**; every drift
entry was disabled-but-running, not enabled or unqueryable. The number of running
jobs can change as still-loaded on-demand services activate.

| Measurement | Before apply | After corrective apply |
|---|---:|---:|
| Wired memory (16 KiB pages) | 228718 pages | 227286 pages |
| `top` PhysMem used (rounded) | 15G | 16G |
| Swap used | 0 | 0 |
| Compressor pages | 0 | 0 |

The wired difference is about 22.4 MiB, not evidence of a substantial or causal
RAM saving. The host reports 128 GiB physical RAM. User workloads/cache activity
are not controlled and `top` totals are not an idle OS footprint.

Finder, Dock and SystemUIServer were still running after apply. At this stage no
logout/login, application-launch acceptance or reboot had been performed. No SIP
settings were changed and no forced-kill bypass was attempted. The subsequent
reboot test is recorded below.

## 9. Post-reboot verification

The user rebooted on 2026-11-20. At 19:52–19:55 AWST, read-only checks found:

| Measurement | Before reboot | After reboot |
|---|---:|---:|
| Profile entries in place | 121 | 14 |
| Profile entries in drift | 135 | 242 |
| Absent/protected entries | 3 | 3 |
| Distinct running target PIDs sampled | 109 | 123 |
| Summed target RSS (MiB) | 2226.5 | 2623.6 |

The post-reboot process sample used the saved pre-reboot drift-key selection,
current launchd domains/instances and PID-deduplicated RSS. Shared pages may still
be counted in multiple processes; RSS is not uniquely reclaimable physical RAM.
The samples were not controlled idle-workload benchmarks.

Most new overrides disappeared, rather than merely remaining disabled while
processes ran. Raw `launchctl print-disabled` comparisons confirmed missing
entries in system and per-user domains. The readable on-disk
`/private/var/db/com.apple.xpc.launchd/disabled.plist` and `disabled.501.plist`
matched the surviving overrides. Photos, wallpaper, Siri and metadata services
were enabled and running again. Existing unrelated overrides survived.

Native `/usr/bin/top` reported 14G used, 3534M wired and 113G unused.
Swap and compressor usage were zero. The host has 128 GiB physical RAM.
The lower aggregate total after a fresh boot is **not evidence of script savings**:
the intended service state did not survive and target RSS increased.

The earlier successful live read-back established in-memory launchd state, not
durable persistence. No matching launchd override-write messages were returned by
the scoped boot-log query; the precise component responsible for dropping the
entries has not been established.

External corroboration: another project's
[v0.13.0 release report](https://github.com/OleksandrKrupko/mac-os-debloat/releases/tag/v0.13.0)
describes SIP-on overrides being dropped at boot on macOS 26.5 and introduces a
boot/login reapplication daemon. That is third-party evidence, not an Apple
guarantee or proof of the exact mechanism on this host. Its daemon and process-kill
workaround have **not** been installed here.

No settings were reapplied after reboot. SIP remains unchanged; `optimize.sh`'s
minimal preference profile remains unapplied. This profile cannot currently be
described as a production-ready persistent reduction in OS memory.

## 10. Persistence regression repair

Compared the rewrite with the original `_db_flush` and `_lctl` in repository
commit `b95dcc0`. The original queued selected overrides and used PlistBuddy to
write launchd's disk databases after processing services. That path had been
removed without demonstrating equivalent reboot persistence.

`disable.sh` now queues each selected, installed, non-protected service for a disk
write as well as performing its live launchctl operation. After service processing:

- System services use `disabled.plist`; GUI and Background agents share
  `disabled.<uid>.plist`.
- Each affected database is copied to the private run log's
  `.disabled[.<uid>].plist.before.plist` backup before writing.
- Only selected keys change. Disable records boolean true; restore records false
  to agree with `launchctl enable`, including jobs disabled by their own plist.
- Missing, symlinked and malformed databases are refused, not recreated.
- Write errors propagate to a failed apply. Every queued value is read back after
  the writes; disk persistence is not inferred from live launchctl state.
- Dry-run, list and verify do not write databases. Interactive quit flushes changes
  already selected.

The native regression `tests/disable-persistence.sh` uses temporary databases and
the real macOS PlistBuddy/plutil. It passed selected-key persistence, shared
GUI/Background storage, restore, preservation of unrelated keys, pre-write backup,
and symlink/corrupt-file refusal. Syntax, ShellCheck, the existing disable tests,
minimal-desktop tests and native session-domain tests also passed.

An attempted corrected root apply was aborted at sudo authentication
(`sudo: a password is required`); the repaired disk-write path has **not** yet run
against the host databases. Apply and reboot acceptance remain pending.

These are private launchd-owned database files. Direct writes restore Machete's
original mechanism, not an Apple-supported persistence guarantee: launchd can
rewrite them. The reboot test must establish whether the repair actually works.
No boot/login enforcement daemon, process-kill loop or SIP change was added.

## 11. mac-os-debloat v0.14.1 findings incorporated

Sources: [release](https://github.com/OleksandrKrupko/mac-os-debloat/releases/tag/v0.14.1),
[measured failure and fix](https://github.com/OleksandrKrupko/mac-os-debloat/pull/32),
and [implementation](https://github.com/OleksandrKrupko/mac-os-debloat/blob/v0.14.1/debloat).
Upstream measured over 100% CPU from `campo` repeatedly looking up
`agentSessionStore` / `ExternalProviderService` when
`GenerativeFunctions.agentstored` / `generativeexperiencesd` stopped underneath it.
Its balanced preset now leaves those providers enabled.

This host's installed `com.apple.campo` job points to Siri AI.app and was running.
The memory-first Machete selection retains all three disable targets rather than
enabling AI providers permanently:

- Process `campo` first when disabling, last when restoring.
- If its job remains loaded (even idle) or cannot be inspected, queue provider
  disk overrides without changing their live state. Report the apply incomplete.
- Do not queue those provider disables unless `campo` is also queued for disk
  disable, or its disk override already records true. This covers subset/skip
  invocations that would otherwise break the consumer after reboot.
- Commit pending provider restores before enabling/bootstrap of `campo`; refuse
  to start it if providers remain disabled in live or disk state.
- Preserve the original pre-write backup across an early restore flush and final
  flush. No repeated termination attempts or resident enforcement process added.

The registry description and minimal-profile warning now identify `campo` as the
macOS 27 Cmd-Space/Apps host, not merely an optional AI daemon. Finder/Dock and
core app activation remain protected; those particular launch interfaces do not.

`tests/siri-dependencies.sh` passed consumer-first teardown, fully unloaded versus
idle/running/unqueryable consumers, disk-only deferral, unsafe provider-only
selection refusal, and provider-first restore with native temporary plists.
Native persistence, existing service/minimal/session regressions, syntax and
ShellCheck passed. An actual read-only CLI preview showed `campo` before both
providers. These tests establish transition behavior, **not measured RAM savings**.
Root apply remains blocked by sudo authorization; no new live service changes
or reboot persistence claim is made.

## 12. Scheduled enforcement added (subsequently removed; see §13)

Disk writes alone remain vulnerable to launchd's own rewrites. Root apply now
also saves desired service targets and installs a LaunchDaemon to reapply them,
rather than treating an immediate plist read-back as reboot acceptance.

`disable-persistence.sh` implements:

- Root-owned installed program copies and atomic state/program/plist replacement;
  the daemon never executes the user-writable checkout.
- `RunAtLoad` plus a 60-second schedule. Each invocation exits; no permanently
  resident Python or shell monitor waits for login. System jobs are handled at
  boot, and the active console user's GUI/user jobs on a later available tick.
- Native `shlock` exclusion shared with apply/restore, including stale-PID handling.
- Per-domain override snapshots and disk writes only for mismatched stored values.
  Unchanged ticks still take a PID lock, but do not create override backups or
  append action logs.
- Label-directed kill requests after failed bootout, at most once per job per boot.
  A running process after that attempt is reported, not killed repeatedly.
- Template instances captured before parent bootout, with one child batch per
  template per boot rather than killing a stream of new worker instances.
- The macOS 27 `campo` dependency guard, including disk-only provider changes when
  the consumer remains loaded or its state is unknown.
- Partial restore removes only selected enforcement targets; an empty saved set
  unloads the scheduler before deleting its managed program/state files.
- Literal privileged deployment paths, symlink/write-permission checks, private
  state/logs and propagated scheduler load/unload failures.

Normal apply and interactive quit synchronize enforcement before releasing the
apply lock, even when a requested live unload remains incomplete. The saved set
represents requested disables, not a claim that SIP allowed every operation.

Verification passed: Bash syntax; ShellCheck; `tests/scheduled-persistence.sh`;
native disk-persistence tests; Siri dependency transitions; existing disable,
minimal-desktop and native session-domain regressions. The scheduled fixtures
exercise actual temporary program/plist/state files and native PID locking, with
launchctl fully simulated. They cover partial/full restore, malformed input,
boot/login domain availability, respawn/kill budgets, protected labels, the
SIP-style `campo` failure and template instances.

No host LaunchDaemon has been installed: root authorization is still required.
Fixture success does not demonstrate actual root installation, reboot persistence
or RAM savings on this machine. Apply and install with:

```bash
sudo /bin/bash ./disable.sh --minimal-desktop --yes
```

Then inspect `/var/log/machete-enforcement.log` and verify the same profile.
After reboot/login, allow the first scheduled tick (up to 60 seconds) before the
comparison. SIP remains unchanged; jobs it restarts may remain resident despite
the bounded termination attempt.

## 13. Approved barebones policy: no enforcement monitor

The user selected preparation for SIP disabled with no monitoring. The scheduled
helper, its fixtures and apply/restore integration have been removed. No boot,
login, delayed or recurring enforcement job is installed by `disable.sh`.
The previously proposed one-shot replacement was not applied.

Read-only inspection confirmed no `local.machete.disable` job, deployment
directory, LaunchDaemon plist or login-agent plist on this host. SIP was still
enabled; no protection change was attempted. Recovery instructions are in the
main README. Disabling authenticated root is not required for service disabling;
that separate protection is relevant to `debloat.sh`'s sealed-system modifications.

The selected-label disk persistence and macOS 27 dependency guards remain.
Syntax, ShellCheck, native persistence, Siri transitions, disable/minimal/session
regressions and the actual read-only CLI preview passed after removing monitoring.
Root apply, post-SIP-change reboot persistence and resource savings remain
unverified. Apply-time logs/backups are retained; no continuous measurement or
logging process was added.

Apply and dry-run now check SIP before service processing and explicitly warn
when it is enabled or unknown. Native CLI preview on this host displayed the
SIP-enabled/no-monitor warning; syntax and ShellCheck passed. This adds no
background process and makes no protection changes.

## 14. Additional resource controls and upstream-only selection

The 41 installed, running upstream-only labels sampled at 20:22 were filtered
against protected login, remote access and hardware requirements. Added 28
desktop targets plus the indexing-only `com.apple.metadata.mdbulkimport` target.
Installed-label/session-domain discovery and existing restore handling apply to
every new target; no hard-coded wrong-domain aliases were introduced.

Excluded AppSSOAgent/AppSSODaemon (login), both GameController daemons (hardware),
fskitd (filesystem support), nearbyd/sharingd/rapportd (hardware/Continuity and
remote-related dependencies), nfcd, mediaremoted/mediaremoteagent (media-key and
hardware integration), and security.keychain-circle-notification (protected
security namespace). New targets deliberately break optional Apple account,
Store/DRM, Safari protection, Family, speech, thumbnails, Time Machine and app
restoration features; core local authentication and LaunchServices remain protected.
This is not proof that every third-party app's optional integrations survive.

Native `log help config` documents `persist:off` and `persist:default`; native
Tailspin help documents disable/enable, and its info command on this host already
reported disabled. `quiet-tuning.sh` adds selectable controls to optimize.sh's
minimal profile, with checked command failures and sampling read-back. Unified-log
off requests are checked against native status; default recovery reports native
status. No log archives are deleted. No daemon/monitor is added.

Syntax, ShellCheck, diagnostic transition fixtures, existing minimal-optimize and
disable/minimal/Siri/native-persistence regressions passed. Actual full dry-runs
selected 288 service/preference entries and 23 optimization controls. Saved
previews: `local://barebones-services-preview.log` and
`local://barebones-settings-preview.log`. Root application, native log-status
parsing on this build after a write, reboot persistence, hardware/login acceptance
and resource reductions remain unverified.

Sequence: disable SIP manually in recoveryOS (leave authenticated root intact),
reboot, run optimize.sh's minimal profile before disable.sh's minimal profile,
reboot again, verify the same selection and compare matched-workload counters/RSS
against the saved pre-apply baselines. Inspect native logging/Tailspin status
after reboot as well; no timer is present to reinstate a reset command setting.
