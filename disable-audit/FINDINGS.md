# disable.sh audit findings (macOS 27.2.1, build 26B131)

Historical baseline, before the rewrite and quality fixes. Current implementation
status, regression coverage and untested integration boundaries are recorded in
[README.md](README.md); the findings below describe the audited version, not a
claim that every defect remains present.

Read-only investigation. No project files were modified. Data came from the
installed launchd plists, `launchctl print`, `ps`, `strings`, `otool -L`,
`shellcheck` and `security authorizationdb`. The machine used was an Apple
Silicon MacBook Pro with SIP enabled. sudo was not available, so nothing was
applied or tested as root.

## Requirements agreed with the user

- Turn a consumer Mac into a headless research server: minimize memory, CPU and
  GPU use, disk writes and periodic jobs.
- Must keep working: login to the desktop, SSH, Screen Sharing / Apple Remote
  Desktop, Spotlight search for apps and files, and all hardware (LAN, Wi-Fi,
  Bluetooth, USB, Thunderbolt, SD card reader, audio, displays).
- No Apple ID is used. iCloud and account services can be disabled.
- The script must be generic, with no model-specific or RAM-specific logic.
- Disables must persist across reboots and must not re-enable themselves.

## Defects in the current disable.sh

1. **Direct writes to launchd's database.** `_db_flush` edits
   `/var/db/com.apple.xpc.launchd/disabled*.plist` with PlistBuddy. launchd reads
   that file at boot and owns it, so edits made while it runs do not apply until
   reboot and can be overwritten. Use `launchctl disable <domain>/<label>`,
   which takes effect immediately and persists.
   **Correction after the reboot test:** the replacement's live overrides did not
   survive reboot on this host. Removing the original database-write path without
   validating its replacement was a regression; see the
   [persistence repair](README.md#10-persistence-regression-repair).
2. **18 labels target the wrong domain.** The script uses `system`, but the
   installed plist is a LaunchAgent (`gui/<uid>`): inputanalyticsd,
   siriknowledged, naturallanguaged, routined, duetexpertd,
   generativeexperiencesd, intelligencecontextd, privatecloudcomputed,
   triald_system, communicationtrustd, weatherd, financed, homed, homeenergyd,
   mediaanalysisd and jetpackassetd. assetsubscriptiond is the reverse: the
   script uses `gui`, but it is a LaunchDaemon. As a result, mediaanalysisd was
   still running at 471 MB RSS despite being "disabled".
3. **10 labels have no launchd plist on 27.2.1**, so they do nothing:
   PerfPowerTelemetryClientRegistrationService (an XPC service inside
   PowerLog.framework, which launchctl disable cannot control),
   CloudTelemetryService (the label is passed as a literal `$label`; the real
   daemon is `com.apple.cloudtelemetryd`), siri.context.service,
   SiriSuggestionsBookkeepingService, AppleIntelligenceReportingProcessingService,
   TrialArchivingService, SetStoreUpdateService, StocksKitService,
   PodcastContentService and noticeboard.agent/state.
4. **Duplicate functions.** apply_homeenergyd, apply_geoanalyticsd and
   apply_ecosystemanalyticsd are each defined twice. The later definition wins,
   and for homeenergyd the later one has the wrong domain.
5. **apply_wifip2pd exists but has no registry entry**, so it never runs. Leave
   it out anyway: Wi-Fi peer-to-peer must work under the hardware requirement.
6. **Wrong preference keys or files.**
   - Siri uses `"Assistant Enabled"` in com.apple.assistant.support, not
     `SiriEnabled`.
   - App Store auto-update is `AutoUpdate` in
     `/Library/Preferences/com.apple.commerce`. It was still set to 1.
   - Handoff keys live in `-currentHost` com.apple.coreservices.useractivityd,
     not com.apple.coreduetd.
7. **Restore uses `find -name "${label}.plist"`.** About 30 Apple plists have
   file names that differ from their labels, for example
   com.apple.cloudpaird.plist uses the label com.apple.BTServer.cloudpairing,
   and com.apple.macos.studentd.plist uses com.apple.studentd. Build a
   label-to-path index from each plist's `Label` key instead.
8. **Some entries break the requirements.**
   - sharingd, BTServer.cloudpairing and nearbyd are tied to hardware features.
   - remotemanagementd, RemoteManagementAgent and screensharing must stay for
     Apple Remote Desktop.
   - ReportCrash is harmless to keep.
9. **Shellcheck warnings across the project:** cleanup.sh (2), debloat.sh (5),
   disable.sh (2), optimize.sh (2), restore.sh (2). They are listed in
   "Shellcheck warnings" below.
10. **optimize.sh turns Spotlight indexing on** (`mdutil -i on`). That is fine
    now that Spotlight must keep working, but disable.sh must not turn it off.

## Largest memory users observed (RSS, launchd-managed)

| RSS | Label | Notes |
|---|---|---|
| 577 MB | metadata.mds.index (mds_stores) | Spotlight index. Keep, per user |
| 543 MB | corespotlightd | In-app CoreSpotlight donations. Candidate, test whether Finder and Spotlight file search survive |
| 471 MB | mediaanalysisd | Wrong domain in current script |
| 376 MB | system_installd | Transient installer |
| 295 MB | siriactionsd | Shortcuts |
| 227 MB | campo ("Siri AI.app") | New in 27, not covered |
| 216 MB | textunderstandingd | Not covered |
| 168 MB | spotlightknowledged.updater | Covered |
| 158 MB | mobileassetd | Covered |
| 122 MB | sirittsd | Covered |
| 116 MB | spindump | Not covered. Daemon, safe to stop |
| 105 MB | softwareupdated | Covered |
| 91 MB | linkd, chronod, homed | linkd (App Intents) is not covered |

The total RSS of launchd-managed processes was about 15 GB, including user
apps. Note that RSS includes shared pages, so freed memory will be less than
the sum.

## Services not covered that fit the requirements (verify each)

These are AI, intelligence and suggestion services, telemetry, and services for
features the user does not need.

- campo, textunderstandingd, textcomposerd, intelligenceflowd,
  intelligencetasksd, visualintelligenced, imageplaygroundd,
  GenerativeFunctions.agentstored, mlruntimed, modelmanagerd, linkd,
  siriappintentsd, hybridsearchd, searchtoold, sensingpredictd,
  reversetemplated, proactived, peopled, recentsd, ContextStoreAgent,
  synapse.contentlinkingd
- cloudtelemetryd, spindump, systemstats.analysis / daily / microstackshot,
  SubmitDiagInfo, DiagnosticsReporter, diagnosticspushd, enhancedloggingd,
  securityuploadd, sharereportingd, appleseed.seedusaged,
  loginwindow.LWWeeklyMessageTracer, pluginkit.pkreporter,
  libsqlite3.dbtelemetryd, usbctelemetryd, powerdatad, CSCSupportd
- parsecd and parsec-fbf (Spotlight web suggestions only), shazamd,
  shazameventsd, newsd, sportsd, tvremoted, watchlistd, videosubscriptionsd,
  bookassetd, bookdatastored, gamed, gamesaved, avatarsd, passd, ScreenTimeAgent,
  familycontrols agents, askpermissiond, icloudmailagent, exchangesyncd,
  SafariBookmarksSyncAgent, identityservicesd, imtransferagent, callhistoryd,
  mobiletimerd, voicememod

## Periodic jobs found (StartInterval, StartCalendarInterval)

- **Candidates to disable:** ap.adprivacyd, appleseed.seedusaged, geoanalyticsd,
  LWWeeklyMessageTracer, pluginkit.pkreporter,
  speech.speechdatainstallerd, talagent (calendar job), systemstats.daily,
  usbctelemetryd, corecaptured, peakpowermanagerd (verify first),
  ManagedClientAgent.enrollagent.
- **Keep:** newsyslog and tmp_cleaner (they prevent disk growth), timed
  (clock sync), locationd (time zone and Wi-Fi), and bsd.dirhelper.

## Never disable (login, remote access, hardware)

- **Login (from system.login.console):** loginwindow, WindowServer, opendirectoryd,
  authd, securityd, SecurityAgent and its plugins (HomeDirMechanism, MCX,
  CryptoTokenKit, LocalAuthentication), ctkd, coreauthd, tccd, trustd,
  cfprefsd, distnoted, notifyd, UserEventAgent, lsd, runningboardd,
  coreservicesd, diskarbitrationd, fseventsd, logd, plus every agent with
  `LimitLoadToSessionType = LoginWindow`. Those can be detected at runtime by
  reading each plist.
- **Remote access:** com.openssh.sshd, screensharing, RemoteDesktop.agent,
  RemoteDesktop.PrivilegeProxy, screensharing.agent, screensharing.menuextra,
  RFBEventHelper, remotemanagementd, RemoteManagementAgent, ARDAgent's
  dependencies, mDNSResponder, configd, and coreservices.useractivityd (which
  ScreensharingAgent links).
- **Hardware:** airportd, wifi.WiFiAgent, WirelessRadioManager, bluetoothd,
  bluetoothuserd, BTServer.le*, bluetoothaudiod, sharingd, wifip2pd, nearbyd,
  usbd, usbmuxd, usbpowerd, retimerd, thunderbolt and driverkit dexts,
  coreaudiod, audiomxd, corebrightnessd, displaypolicyd, powerd, thermalmonitord,
  hidd, kernelmanagerd, storagekitd, and any com.apple.driver.* job.
- **Spotlight:** metadata.mds, mds.index, mds.scan, mdworker.*, mdwrite,
  mdbulkimport, Spotlight.

## Design for a rewrite

1. At startup, build an index of label, domain and plist path by reading `Label`
   from every plist in /System/Library/Launch{Agents,Daemons},
   /Library/Apple/System/Library/Launch*, and
   /System/Cryptexes/App/System/Library/LaunchAgents. Skip labels that are not
   installed and log them as "absent". Never guess the domain.
2. Disable with `launchctl disable` plus `launchctl bootout`. Restore with
   `launchctl enable` plus `launchctl bootstrap <domain> <indexed path>`. Do not
   write to /var/db directly.
3. Keep a hard-coded protected allowlist, plus a runtime check for
   LoginWindow-session agents. The script refuses any match, even with
   `--item`.
4. Add `--verify` to report labels that are disabled but running again, for
   example after an OS update. That gives the "does not re-enable itself"
   requirement a test, which can run from a user LaunchAgent if wanted.
5. Persistent non-launchd settings:
   - `tailspin disable` (persists across reboots).
   - `log config --mode "level:default,persist:default"` to cut log writes
     without blocking `log stream`.
   - App Store `AutoUpdate=0`.
   - The SoftwareUpdate keys, which were already 0 on this machine.
6. Bash 3.2 is the system shell, so avoid associative arrays and `mapfile`.
7. Before applying, run `--dry-run`, then a full reboot, a login, SSH, Screen
   Sharing and a Spotlight search, then `--verify`. Only then consider the
   change done.

## Limits on a stock system

- With SIP enabled, some system jobs refuse `launchctl disable` or come back.
  `--verify` will show which ones.
- XPC services inside frameworks cannot be disabled with launchctl.
- Logging, WindowServer, cfprefsd and security daemons keep writing to disk. That
  cannot be stopped without breaking login.

## Shellcheck warnings

- cleanup.sh: lines 45 and 584 (SC2034)
- debloat.sh: lines 694, 964 and 1109 (SC2034); lines 985 and 1359 (SC2188)
- disable.sh: lines 1528 and 1531 (SC2034)
- optimize.sh: line 2615 (SC2155) and line 2771 (SC2034)
- restore.sh: lines 31 and 34 (SC2034)
