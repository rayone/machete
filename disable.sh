#!/bin/bash
# ==============================================================================
# DISABLE: turn a consumer Mac into a quiet, remotely used research server.
#
# Disables Apple background services that cost memory, CPU, GPU, disk writes or
# periodic wake-ups and have no use on a machine driven over SSH / Screen Sharing:
# telemetry, Siri, Apple Intelligence, iCloud, media, App Store engagement,
# Mail/Calendar sync, social/home services, app pre-warming, gaming, MDM,
# software-update polling.
#
# HOW IT WORKS
#   * At startup the script reads the Label of every Apple launchd plist
#     (/System, /Library/Apple, and the App cryptex). Daemons use system;
#     Aqua agents use gui/<uid>, Background agents use user/<uid>.
#     Labels that are not installed on this macOS version are skipped.
#   * Disable = `launchctl disable` + `launchctl bootout` for live state.
#   * After processing, write selected overrides to launchd's on-disk database,
#     retaining unrelated keys and backing up each database before writing.
#   * Restore = `launchctl enable` + `launchctl bootstrap`, then persist false.
#   * Disk read-back is checked; reboot verification is still required because
#     launchd owns these files and can rewrite them.
#   * No boot/login monitor, recurring scheduler or background enforcement is
#     installed. SIP-enabled macOS may discard overrides or restart jobs.
#     SIP changes are never made by this script.
#   * Preference items use `defaults`; restore deletes the key (OS default).
#
# NEVER TOUCHED (hard-coded protected list, refused even with --item):
#   login (loginwindow, WindowServer, authd, securityd, opendirectoryd, ...),
#   remote access (sshd, Screen Sharing, Remote Desktop, mDNSResponder, ...),
#   hardware (Wi-Fi, Bluetooth, USB, Thunderbolt, audio, display, power, drivers,
#   sharingd, nearbyd), and any agent whose plist includes LoginWindow.
#   Spotlight is also protected EXCEPT in --minimal-desktop (use --skip indexing).
#
# USAGE
#   sudo ./disable.sh [OPTIONS]
#
# OPTIONS
#   --dry-run        Show state and planned action per item; change nothing
#   --yes            No prompts; apply the default action to every selected item
#   --restore        Re-enable instead of disable
#   --verify         Report enabled, still-running, or unqueryable services.
#                    Disabled-but-loaded is incomplete; exits 1. No root needed.
#   --system-only    Limit selection to installed daemons and system preferences
#                    (SSH without a desktop session; combine with --minimal-desktop)
#   --list           List all items, then exit
#   --group g1,g2    Only these groups
#   --item  k1,k2    Only these items (key, label, or label without com.apple.)
#   --skip  k1,g1    Skip these items or groups
#   --aggressive     Also include the opt-in "aggressive" group
#   --minimal-desktop  Include all consumer-feature groups and opt-in desktop jobs;
#                      keep protected interactive/session/hardware services
#                      disables Spotlight UI/indexing too; --skip indexing retains it
#   -h, --help       This text
#
# GROUPS
#   telemetry  siri  icloud  media  apple_intel  appstore  mail  social
#   autolaunch  gaming  mdm  updates  desktop (opt-in)  indexing (minimal-desktop only)
#   aggressive (opt-in): services that other features depend on, or that are
#   unverified on a headless machine. Enabled with --aggressive, --group
#   aggressive, or --item.
#   --minimal-desktop includes aggressive + desktop; --skip excludes exceptions.
#   Disabled Apple feature apps may stop working until their services are restored.
#
# EXAMPLES
#   ./disable.sh --list
#   ./disable.sh --dry-run
#   sudo ./disable.sh --yes
#   sudo ./disable.sh --yes --group telemetry,siri
#   ./disable.sh --verify
#   sudo ./disable.sh --yes --restore
#
# Requires only the macOS system bash (3.2).
# ==============================================================================

usage() {
    /usr/bin/awk 'NR > 2 && /^# ===/ { exit } NR > 2 { sub(/^# ?/, ""); print }' "${BASH_SOURCE[0]}"
}

need_arg() {
    if [ "$2" -lt 2 ] || [ -z "$3" ] || [[ $3 == -* ]] || [[ $3 == ,* || $3 == *, || $3 == *,,* ]]; then
        echo "Option $1 needs a nonempty comma-separated value" >&2
        exit 2
    fi
}

ts()     { date '+%H:%M:%S'; }
log()    { echo "  [$(ts)] $*"; }
ok()     { echo "  [$(ts)] OK   $*"; }
warn()   { echo "  [$(ts)] WARN $*"; }
err()    { echo "  [$(ts)] ERR  $*"; }
header() { echo ""; echo "======================================================================"; echo "  $*"; echo "======================================================================"; }
sep()    { echo "  ------------------------------------------------------------------"; }

# ---------------------------------------------------------------------------
# Real user (the GUI session owner), needed for the gui/<uid> domain and for
# per-user preferences.
# ---------------------------------------------------------------------------
resolve_user() {
    REAL_USER="${SUDO_USER:-}"
    if [ -z "$REAL_USER" ]; then
        if [ "$EUID" -ne 0 ]; then
            REAL_USER=$(id -un) || return 1
        else
            REAL_USER=$(stat -f "%Su" /dev/console 2>/dev/null) || REAL_USER=""
        fi
    fi
    REAL_UID=0
    USER_USABLE=false
    case "$REAL_USER" in
        ""|root|loginwindow|_mbsetupuser) return 0 ;;
    esac
    REAL_UID=$(id -u "$REAL_USER") || return 1
    [ "$REAL_UID" -ne 0 ] && USER_USABLE=true
    return 0
}

# Run a command as the real user when we are root; plain otherwise.
as_user() {
    if [ "$EUID" -eq 0 ] && [ "$USER_USABLE" = true ]; then
        sudo -H -u "$REAL_USER" "$@"
    else
        "$@"
    fi
}

# ---------------------------------------------------------------------------
# REGISTRY
# Format: "GROUP|SPEC|DESCRIPTION"
#   SPEC = launchd label(s), comma separated   (service item)
#        | pref:SCOPE:DOMAIN:KEY:TYPE:VALUE    (preference item)
#   SCOPE: user | currenthost | system. Restore deletes the key.
# The item key is the first label without "com.apple.", or pref.<domain>.<key>.
# ---------------------------------------------------------------------------
DISABLE_LIST=(
    # -- telemetry / diagnostics / periodic reporters ------------------------
    "telemetry|com.apple.analyticsagent|CoreAnalytics user agent, uploads usage data"
    "telemetry|com.apple.analyticsd|CoreAnalytics system daemon"
    "telemetry|com.apple.biomed|Biome behavioural event store"
    "telemetry|com.apple.BiomeAgent|Biome user-side ingestion"
    "telemetry|com.apple.biomesyncd|Biome cross-device sync"
    "telemetry|com.apple.UsageTrackingAgent|Per-app usage tracking"
    "telemetry|com.apple.inputanalyticsd|Keyboard/trackpad usage statistics"
    "telemetry|com.apple.wifianalyticsd|Wi-Fi quality telemetry (not the Wi-Fi stack)"
    "telemetry|com.apple.audioanalyticsd|Audio device usage telemetry"
    "telemetry|com.apple.diagnostics_agent|Queues crash/diagnostic data for Apple"
    "telemetry|com.apple.diagnosticextensionsd|Diagnostic extension host"
    "telemetry|com.apple.osanalytics.osanalyticshelper|Privileged helper for OS analytics"
    "telemetry|com.apple.ecosystemanalyticsd|Ecosystem telemetry"
    "telemetry|com.apple.geoanalyticsd|Geo analytics (periodic)"
    "telemetry|com.apple.tailspind|Tailspin helper (performance event buffer)"
    "telemetry|com.apple.rtcreportingd|Call-quality reporting"
    "telemetry|com.apple.cloudtelemetryd|Cloud telemetry uploader"
    "telemetry|com.apple.spindump|Spindump daemon (116 MB RSS observed)"
    "telemetry|com.apple.spindump_agent|Periodic hang reporter"
    "telemetry|com.apple.systemstats.analysis|System stats analysis (periodic)"
    "telemetry|com.apple.systemstats.daily|System stats daily job"
    "telemetry|com.apple.systemstats.microstackshot_periodic|Periodic microstackshot sampling"
    "telemetry|com.apple.SubmitDiagInfo|Diagnostic report submission daemon"
    "telemetry|com.apple.DiagnosticsReporter|Diagnostics reporter agent"
    "telemetry|com.apple.diagnosticspushd|Diagnostics push daemon"
    "telemetry|com.apple.enhancedloggingd|Enhanced logging collector"
    "telemetry|com.apple.securityuploadd|Security telemetry uploader"
    "telemetry|com.apple.sharereportingd|Share-sheet usage reporting"
    "telemetry|com.apple.appleseed.seedusaged|Beta seed usage reporting (periodic)"
    "telemetry|com.apple.loginwindow.LWWeeklyMessageTracer|Weekly login message tracer"
    "telemetry|com.apple.pluginkit.pkreporter|PlugInKit reporter (periodic)"
    "telemetry|com.apple.libsqlite3.dbtelemetryd|SQLite database telemetry"
    "telemetry|com.apple.usbctelemetryd|USB-C telemetry (periodic; not the USB stack)"
    "telemetry|com.apple.powerdatad|Power data collection"
    "telemetry|com.apple.corecaptured|Wi-Fi diagnostics capture (periodic)"
    "telemetry|com.apple.metrickitd|MetricKit uploads"
    "telemetry|com.apple.proactiveeventtrackerd|Event stream for suggestions"
    "telemetry|com.apple.feedbackd|Feedback Assistant uploads"
    "telemetry|com.apple.betaenrollmentagent|Beta enrollment user agent"
    "telemetry|com.apple.betaenrollmentd|Beta enrollment daemon"
    "telemetry|com.apple.milod|MILO observation framework"
    "telemetry|com.apple.ManagedClientAgent.enrollagent|MDM enrollment nag agent (periodic)"
    "telemetry|com.apple.spotlightknowledged|Spotlight knowledge graph (suggestions only, not file search)"
    "telemetry|com.apple.spotlightknowledged.importer|Knowledge graph importer"
    "telemetry|com.apple.spotlightknowledged.updater|Knowledge graph updater (168 MB RSS observed)"
    "telemetry|com.apple.knowledge-agent|On-device knowledge store"
    "telemetry|com.apple.knowledgeconstructiond|Knowledge construction pipeline"
    "telemetry|pref:system:/Library/Application Support/CrashReporter/DiagnosticMessagesHistory:AutoSubmit:-bool:false|Do not auto-submit crash reports"
    "telemetry|pref:system:/Library/Application Support/CrashReporter/DiagnosticMessagesHistory:ThirdPartyDataSubmit:-bool:false|Do not share crash data with app developers"
    "telemetry|pref:user:com.apple.AdLib:allowApplePersonalizedAdvertising:-bool:false|No personalised Apple advertising"

    # -- siri / suggestions ---------------------------------------------------
    "siri|com.apple.assistantd|Siri core daemon"
    "siri|com.apple.siriknowledged|Siri knowledge graph"
    "siri|com.apple.siriinferenced|Siri Suggestions inference"
    "siri|com.apple.sirittsd|Siri text-to-speech (122 MB RSS observed)"
    "siri|com.apple.assistant_cdmd|Siri dialogue manager"
    "siri|com.apple.naturallanguaged|Natural-language analysis service"
    "siri|com.apple.corespeechd|Speech recognition coordinator"
    "siri|com.apple.suggestd|Suggestions indexer"
    "siri|com.apple.routined|Routine learning"
    "siri|com.apple.duetexpertd|App-usage prediction"
    "siri|com.apple.ospredictiond|Resource prediction/prefetch"
    "siri|com.apple.siriactionsd|Shortcuts/VoiceShortcuts (295 MB RSS observed)"
    "siri|com.apple.siriappintentsd|App Intents bridge for Siri"
    "siri|com.apple.followupd|Follow Up suggestions"
    "siri|com.apple.liveactivitiesd|Live Activities"
    "siri|com.apple.StatusKitAgent|Focus status sync"
    "siri|com.apple.voicebankingd|Personal Voice"
    "siri|pref:user:com.apple.assistant.support:Assistant Enabled:-bool:false|Siri master switch"
    "siri|pref:user:com.apple.Siri:VoiceTriggerUserEnabled:-bool:false|No always-on Hey Siri listener"

    # -- iCloud (no Apple ID in use) ------------------------------------------
    "icloud|com.apple.bird|iCloud Drive sync"
    "icloud|com.apple.cloudd|CloudKit user daemon"
    "icloud|com.apple.cloudphotod|iCloud Photos"
    "icloud|com.apple.iCloudNotificationAgent|iCloud push notifications"
    "icloud|com.apple.syncdefaultsd|Preference sync via iCloud"
    "icloud|com.apple.FeatureAccessAgent|iCloud+ entitlement checks"
    "icloud|com.apple.cmfsyncagent|Message-filter sync"
    "icloud|com.apple.replicatord|Handoff state replication"
    "icloud|com.apple.ciphermld|Encrypted ML delivery for iCloud features"
    "icloud|com.apple.backgroundassets.user|Background asset downloads for apps"
    "icloud|com.apple.protectedcloudstorage.protectedcloudkeysyncing|iCloud Keychain sync"
    "icloud|pref:user:NSGlobalDomain:NSDocumentSaveNewDocumentsToCloud:-bool:false|Save new documents locally"

    # -- media / continuity (no hardware services) ----------------------------
    "media|com.apple.itunescloudd|iTunes Match / Music cloud library"
    "media|com.apple.AMPDeviceDiscoveryAgent|Apple media device discovery"
    "media|com.apple.AirPlayUIAgent|AirPlay menu UI"
    "media|com.apple.cmio.ContinuityCaptureAgent|iPhone as webcam"
    "media|com.apple.AMPArtworkAgent|Music artwork fetcher"
    "media|com.apple.AMPLibraryAgent|Music library agent"
    "media|com.apple.AMPDevicesAgent|Music device sync"
    "media|com.apple.stickersd|Stickers"
    "media|com.apple.businessservicesd|Business Chat"
    "media|com.apple.shazamd|Shazam"
    "media|com.apple.shazameventsd|Shazam events"
    "media|com.apple.newsd|News"
    "media|com.apple.sportsd|Sports"
    "media|com.apple.tvremoted|TV remote"
    "media|com.apple.watchlistd|TV watchlist"
    "media|com.apple.videosubscriptionsd|Video subscriptions"
    "media|com.apple.bookassetd|Books asset downloads"
    "media|com.apple.bookdatastored|Books data store"
    "media|com.apple.avatarsd|Memoji/avatars"
    "media|pref:currenthost:com.apple.coreservices.useractivityd:ActivityAdvertisingAllowed:-bool:false|Handoff: do not advertise activities"
    "media|pref:currenthost:com.apple.coreservices.useractivityd:ActivityReceivingAllowed:-bool:false|Handoff: do not receive activities"

    # -- apple_intel ----------------------------------------------------------
    "apple_intel|com.apple.generativeexperiencesd|Generative experiences runtime"
    "apple_intel|com.apple.intelligencecontextd|Intelligence context gathering"
    "apple_intel|com.apple.intelligenceplatformd|Intelligence platform"
    "apple_intel|com.apple.intelligencetasksd|Intelligence task queue"
    "apple_intel|com.apple.intelligenceflowd|Intelligence flow"
    "apple_intel|com.apple.privatecloudcomputed|Private Cloud Compute"
    "apple_intel|com.apple.ModelCatalogAgent|Model catalog downloads (user)"
    "apple_intel|com.apple.modelcatalogd|Model catalog (system)"
    "apple_intel|com.apple.griddatad|Grid data for ML features"
    "apple_intel|com.apple.campo|macOS 27 Cmd-Space/Apps host (Siri AI); use Finder or Dock"
    "apple_intel|com.apple.textunderstandingd|Text understanding (216 MB RSS observed)"
    "apple_intel|com.apple.textcomposerd|Writing tools composer"
    "apple_intel|com.apple.visualintelligenced|Visual intelligence"
    "apple_intel|com.apple.imageplaygroundd|Image Playground"
    "apple_intel|com.apple.GenerativeFunctions.agentstored|Generative function agent store"
    "apple_intel|com.apple.reversetemplated|Reverse templating"
    "apple_intel|com.apple.proactived|Proactive suggestions"
    "apple_intel|com.apple.peopled|People suggestions"
    "apple_intel|com.apple.recentsd|Recents suggestions"
    "apple_intel|com.apple.ContextStoreAgent|Context store"
    "apple_intel|com.apple.synapse.contentlinkingd|Content linking"
    "apple_intel|com.apple.sensingpredictd|Sensing prediction"
    "apple_intel|com.apple.parsecd|Spotlight web suggestions (not local search)"
    "apple_intel|com.apple.parsec-fbf|Spotlight web suggestion feedback"

    # -- appstore -------------------------------------------------------------
    "appstore|com.apple.ap.promotedcontentd|App Store promoted content"
    "appstore|com.apple.ap.adprivacyd|Ad attribution (periodic)"
    "appstore|com.apple.amsengagementd|Storefront engagement tracking"
    "appstore|com.apple.amsondevicestoraged|Engagement data buffer"
    "appstore|com.apple.amsaccountsd|Media services accounts"
    "appstore|com.apple.appstoreagent|App Store background agent"
    "appstore|com.apple.commerce|CommerceKit receipts/subscriptions"
    "appstore|com.apple.triald|Apple A/B feature trials"
    "appstore|pref:system:/Library/Preferences/com.apple.commerce:AutoUpdate:-bool:false|No App Store auto-update"
    "appstore|pref:system:/Library/Preferences/com.apple.commerce:AutoUpdateRestartRequired:-bool:false|No App Store auto-update restarts"

    # -- mail / accounts sync -------------------------------------------------
    "mail|com.apple.email.maild|Mail background fetch"
    "mail|com.apple.calaccessd|Calendar access"
    "mail|com.apple.contactsd|Contacts sync"
    "mail|com.apple.remindd|Reminders"
    "mail|com.apple.dataaccess.dataaccessd|Mail/Calendar/Contacts account broker"
    "mail|com.apple.imagent|iMessage"
    "mail|com.apple.telephonyutilities.callservicesd|Call relay / FaceTime"
    "mail|com.apple.communicationtrustd|Communication safety scoring"
    "mail|com.apple.contacts.donation-agent|Contact donations to suggestions"
    "mail|com.apple.icloudmailagent|iCloud Mail"
    "mail|com.apple.exchange.exchangesyncd|Exchange sync"
    "mail|com.apple.SafariBookmarksSyncAgent|Safari bookmark sync"
    "mail|com.apple.imcore.imtransferagent|iMessage file transfer"
    "mail|com.apple.callhistoryd|Call history"
    "mail|com.apple.mobiletimerd|Clock timers/alarms"
    "mail|com.apple.voicememod|Voice Memos"

    # -- social / home / find my ---------------------------------------------
    "social|com.apple.Maps.mapssyncd|Maps sync"
    "social|com.apple.weatherd|Weather"
    "social|com.apple.financed|FinanceKit"
    "social|com.apple.homeeventsd|HomeKit events"
    "social|com.apple.homed|HomeKit"
    "social|com.apple.homeenergyd|Home energy"
    "social|com.apple.findmymacd|Find My Mac"
    "social|com.apple.findmy.findmybeaconingd|Find My beaconing"
    "social|com.apple.findmy.findmylocateagent|Find My locate agent"
    "social|com.apple.icloud.searchpartyd|Find My network relay"
    "social|com.apple.icloud.searchpartyuseragent|Find My network user agent"
    "social|com.apple.sociallayerd|Social layer"
    "social|com.apple.ndoagent|New-device outreach prompts"
    "social|com.apple.photoanalysisd|Photo ML analysis"
    "social|com.apple.mediaanalysisd|Media ML analysis (471 MB RSS observed)"
    "social|com.apple.chronod|Widget/automation scheduler"
    "social|com.apple.ScreenTimeAgent|Screen Time"
    "social|com.apple.passd|Wallet passes"
    "social|com.apple.askpermissiond|Ask to Buy / Family permissions"

    # -- autolaunch -----------------------------------------------------------
    "autolaunch|com.apple.tipsd|Tips daemon"
    "autolaunch|com.apple.warmd|App pre-warming daemon"
    "autolaunch|com.apple.warmd_agent|App pre-warming agent"

    # -- gaming ---------------------------------------------------------------
    "gaming|com.apple.gamepolicyd|Game Mode policy"
    "gaming|com.apple.GamePolicyAgent|Game Mode agent"
    "gaming|com.apple.gamed|Game Center"
    "gaming|com.apple.gamesaved|Game saves in iCloud"

    # -- mdm (only if the Mac is not enrolled; Remote Management is protected)
    "mdm|com.apple.ManagedSettingsAgent|Managed settings enforcement"
    "mdm|com.apple.managedappdistributiond|MDM app distribution (system)"
    "mdm|com.apple.managedappdistributionagent|MDM app distribution (user)"
    "mdm|com.apple.studentd|Classroom student daemon"
    "mdm|com.apple.lockdownmoded|Lockdown Mode daemon"

    # -- updates / periodic polling ------------------------------------------
    "updates|com.apple.softwareupdated,com.apple.mobile.softwareupdated|Software Update checks and downloads"
    "updates|com.apple.SoftwareUpdateNotificationManager|Update banners"
    "updates|com.apple.assetsubscriptiond|Asset feed subscriptions"
    "updates|com.apple.jetpackassetd|JetCore asset downloads"
    "updates|com.apple.timezoneupdates.tzd|Timezone database updates"
    "updates|com.apple.frauddefensed|Device attestation refresh"
    "updates|pref:system:/Library/Preferences/com.apple.SoftwareUpdate:AutomaticCheckEnabled:-bool:false|No automatic update checks"
    "updates|pref:system:/Library/Preferences/com.apple.SoftwareUpdate:AutomaticDownload:-bool:false|No automatic update downloads"
    "updates|pref:system:/Library/Preferences/com.apple.SoftwareUpdate:AutomaticallyInstallMacOSUpdates:-bool:false|No automatic macOS installs"

    # -- aggressive (opt-in) --------------------------------------------------
    "aggressive|com.apple.mobileassetd|Asset delivery for all Apple features; other daemons may wait on it (158 MB RSS)"
    "aggressive|com.apple.corespotlightd|App content donations to Spotlight (543 MB RSS); may reduce in-app search results"
    "aggressive|com.apple.linkd|App Intents runtime (91 MB RSS); used by Shortcuts and Spotlight actions"
    "aggressive|com.apple.modelmanagerd|ML model manager; Core ML apps may use it"
    "aggressive|com.apple.mlruntimed|ML runtime daemon; Core ML apps may use it"
    "aggressive|com.apple.mlhostd|ML model host; Core ML apps may use it"
    "aggressive|com.apple.coreduetd|Duet scheduling signals; background activity scheduling may depend on it"
    "aggressive|com.apple.contextstored|Context store for coreduetd"
    "aggressive|com.apple.accountsd|Accounts framework; Exchange/CalDAV/Apple ID logins need it"
    "aggressive|com.apple.appleaccountd|Apple Account tokens"
    "aggressive|com.apple.cdpd|Device pairing for iCloud Keychain"
    "aggressive|com.apple.adid|Device identity used by iCloud/App Store"
    "aggressive|com.apple.seserviced|Secure Element service"
    "aggressive|com.apple.ecosystemd|Cross-device feature negotiation"
    "aggressive|com.apple.intelligentroutingd|Learned network routing preference"
    "aggressive|com.apple.photolibraryd|Photos library daemon"

    # -- desktop consumer extras (observed installed Labels, not plist basenames)
    # Plist MachServices and xcrun otool -L tie these to the named feature.
    "desktop|com.apple.AirPlayXPCHelper|AirPlay receiver helper; wireless media reception unavailable"
    "desktop|com.apple.CommCenter|iPhone cellular/SMS relay; no local input or networking control"
    "desktop|com.apple.CrashReporterSupportHelper|Crash-report support; reduced crash diagnostics"
    "desktop|com.apple.ReportCrash|Crash-report generation; crash reports unavailable"
    "desktop|com.apple.Safari.PasswordBreachAgent|Safari compromised-password checks unavailable"
    "desktop|com.apple.Safari.SafeBrowsing.Service|Safari unsafe-site list updates unavailable; avoid Safari browsing"
    "desktop|com.apple.SafariLaunchAgent|Safari background startup"
    "desktop|com.apple.ThreadCommissionerService|HomeKit/Matter commissioning unavailable"
    "desktop|com.apple.accessibility.axassetsd|Accessibility asset delivery; assistive asset downloads require restore"
    "desktop|com.apple.akd|Apple account authentication; iCloud and Store sign-in unavailable, not local login"
    "desktop|com.apple.appplaceholdersyncd|App placeholder synchronization"
    "desktop|com.apple.appstored|App Store downloads/installations require restore"
    "desktop|com.apple.assessmentagent|Assessment/managed exam sessions unavailable"
    "desktop|com.apple.backupd|Time Machine backups unavailable until restored; existing backups are not deleted"
    "desktop|com.apple.backupd-helper|Time Machine automatic scheduling disabled"
    "desktop|com.apple.corespeechd_system|System speech/dictation backend unavailable"
    "desktop|com.apple.diagnosticservicesd|Diagnostic collection services unavailable"
    "desktop|com.apple.donotdisturbd|Focus/Do Not Disturb service unavailable"
    "desktop|com.apple.fairplayd|FairPlay protected-media playback unavailable"
    "desktop|com.apple.fairplaydeviceidentityd|FairPlay device identity; protected Apple media unavailable"
    "desktop|com.apple.familycircled|Family Sharing unavailable"
    "desktop|com.apple.familycontrols|Family/parental restrictions unavailable; not for managed child accounts"
    "desktop|com.apple.identityservicesd|Apple identity/iMessage/FaceTime unavailable; not local account authentication"
    "desktop|com.apple.quicklook.ThumbnailsAgent|Finder thumbnail generation unavailable; file launching remains through LaunchServices"
    "desktop|com.apple.speechmaintenanced|Speech asset maintenance unavailable"
    "desktop|com.apple.symptomsd-diag|Network diagnostics collection; not network configuration"
    "desktop|com.apple.talagent|Automatic application/window restoration unavailable"
    "desktop|com.apple.triald.system|System Trial experiments/asset rollouts unavailable"
    "indexing|com.apple.metadata.mdbulkimport|Bulk Spotlight metadata import unavailable"
    "desktop|com.apple.wallpaper.agent|WallpaperAgent and wallpaper extension host; set a static background first; wallpaper changes require restore"
    "desktop|com.apple.notificationcenterui.agent|Notification Center UI and widget-observation host; clock-panel widgets and notification UI unavailable"
    "desktop|com.apple.mediastream.mstreamd|MediaStream photo sharing and shared-stream push"
    "desktop|com.apple.amp.mediasharingd|AMP home/media sharing"
    "desktop|com.apple.AMPSystemPlayerAgent|Music system-player control endpoints"
    "desktop|com.apple.mediacontinuityd|Media Continuity handoff"
    "desktop|com.apple.UserPictureSyncAgent|Account picture sync"
    "desktop|com.apple.icloud.findmydeviced.findmydevice-user-agent|Find My local finding and network endpoints"
    "desktop|com.apple.familycontrols.useragent|Parental Controls user UI; not for accounts requiring managed restrictions"
    "desktop|com.apple.FamilyControlsAgent|Family Controls and Screen Time service"
    "desktop|com.apple.ScreenTimeSettingsAgent|Screen Time settings sync and request endpoints"
    "desktop|com.apple.parentalcontrols.check|FamilyControls login-time check; not for managed child accounts"
    "desktop|com.apple.SafariNotificationAgent|Safari notification agent"
    "desktop|com.apple.SafariHistoryServiceAgent|Safari history maintenance; history features require restore"
    "desktop|com.apple.Safari.History|Safari history service and cloud-history push"
    "desktop|com.apple.guidedbrowsingd|Safari guided-browsing service"
    "desktop|com.apple.Siri.agent|Siri application activation endpoints"
    "desktop|com.apple.assistant_service|Siri flow/execution services"
    "desktop|com.apple.SiriTTSTrainingAgent|Siri text-to-speech training"
    "desktop|com.apple.translationd|Translation framework service; in-app translation unavailable"
    "desktop|com.apple.callintelligenced|Call assistant/intelligence runtime"
    "desktop|com.apple.callverificationd|Call-verification push"
    "desktop|com.apple.maps.destinationd|Maps destination predictions and donations"
    "desktop|com.apple.Maps.mapspushd|Maps push, shared trips and ETA endpoints"
    "desktop|com.apple.AddressBook.abd|AddressBook manager; Contacts integrations require restore"
    "desktop|com.apple.AddressBook.SourceSync|AddressBook account sync"
    "desktop|com.apple.AddressBook.AssistantService|AddressBook assistant bridge"
    "desktop|com.apple.calendar.CalendarAgentBookmarkMigrationService|Calendar bookmark migration"
    "desktop|com.apple.facetimemessagestored|FaceTime video-message storage"
    "desktop|com.apple.notes.exchangenotesd|Exchange Notes sync"
    "desktop|com.apple.messagesescrowd|Messages escrow service"
    "desktop|com.apple.CallHistoryPluginHelper|Call history plug-in helper"
    "desktop|com.apple.CallHistorySyncHelper|Call history cloud sync"
    "desktop|com.apple.appstorecomponentsd|App Store content/App Intents service; store UI features unavailable"
    "desktop|com.apple.ensemble|Universal Control; another Mac cannot drive this Mac's keyboard/mouse"
    "desktop|com.apple.LinkedNotesUIService|Linked Notes backlink indicators"

    # -- indexing (only --minimal-desktop removes the default search protection)
    "indexing|com.apple.Spotlight|Spotlight UI; Cmd-Space app/file search unavailable; launch via Finder/Dock/open instead"
    "indexing|com.apple.hybridsearchd|Hybrid/generative search indexing and search"
    "indexing|com.apple.searchtoold|OmniSearch tool service"
    "indexing|com.apple.metadata.mds|Spotlight metadata server"
    "indexing|com.apple.metadata.mds.index|Spotlight writable index store"
    "indexing|com.apple.metadata.mds.index.readonly|Spotlight read-only index store"
    "indexing|com.apple.metadata.mds.scan|Spotlight metadata scan/sync"
    "indexing|com.apple.metadata.mds.spindump|Spotlight metadata diagnostic worker"
    "indexing|com.apple.metadata.mdwrite|Spotlight metadata writer"
    "indexing|com.apple.mdworker.shared|Shared metadata importer template and instances"
    "indexing|com.apple.mdworker.application|Application metadata importer template"
    "indexing|com.apple.mdworker.mail|Mail metadata importer template"
    "indexing|com.apple.mdworker.single.arm64|ARM64 metadata importer template"
    "indexing|com.apple.mdworker.single.x86_64|x86 metadata importer template"
    "indexing|com.apple.mdworker.sizing|Metadata sizing worker template"
)

TOTAL_ITEMS=${#DISABLE_LIST[@]}

# ---------------------------------------------------------------------------
# Entry parsing. Sets E_GROUP E_SPEC E_DESC E_KEY from "GROUP|SPEC|DESC".
# ---------------------------------------------------------------------------
parse_entry() {
    local entry="$1" first dom pk
    E_GROUP="${entry%%|*}"
    local rest="${entry#*|}"
    E_SPEC="${rest%%|*}"
    E_DESC="${rest#*|}"
    case "$E_SPEC" in
        pref:*)
            IFS=: read -r _ _ dom pk _ <<< "$E_SPEC"
            E_KEY="pref.${dom##*/}.${pk}"
            E_KEY="${E_KEY// /_}"
            ;;
        *)
            first="${E_SPEC%%,*}"
            E_KEY="${first#com.apple.}"
            ;;
    esac
}

# Does the comma list $1 contain key $2?
csv_has() { case ",$1," in *",$2,"*) return 0 ;; esac; return 1; }

# Does the current entry match one name from --item?
item_matches() {
    local list="$1" l
    csv_has "$list" "$E_KEY" && return 0
    case "$E_SPEC" in pref:*) return 1 ;; esac
    local IFS=','
    for l in $E_SPEC; do
        csv_has "$list" "$l" && return 0
        csv_has "$list" "${l#com.apple.}" && return 0
    done
    return 1
}

# Is the current entry selected by the filters?
selected() {
    if [ "${SYSTEM_ONLY:-false}" = true ]; then
        case "$E_SPEC" in
            pref:system:*) ;;
            pref:*) return 1 ;;
            *)
                local label matched=false
                local -a labels
                IFS=',' read -r -a labels <<< "$E_SPEC"
                for label in "${labels[@]}"; do
                    if csv_has "$SYSTEM_LABELS" "$label"; then matched=true; break; fi
                done
                [ "$matched" = true ] || return 1 ;;
        esac
    fi
    if [ -n "$ITEM_FILTER" ]; then
        item_matches "$ITEM_FILTER" || return 1
    else
        case "$E_GROUP" in
            desktop|indexing)
                if [ "${MINIMAL_DESKTOP:-false}" = false ] && [ "$RESTORE_MODE" = false ]; then
                    csv_has "$GROUP_FILTER" "$E_GROUP" || return 1
                fi ;;
        esac
        if [ "$E_GROUP" = "aggressive" ] && [ "$AGGRESSIVE" = false ] && [ "$RESTORE_MODE" = false ]; then
            csv_has "$GROUP_FILTER" aggressive || return 1
        fi
    fi
    if [ -n "$GROUP_FILTER" ]; then csv_has "$GROUP_FILTER" "$E_GROUP" || return 1; fi
    if [ -n "$SKIP_FILTER" ]; then
        csv_has "$SKIP_FILTER" "$E_GROUP" && return 1
        item_matches "$SKIP_FILTER" && return 1
    fi
    return 0
}

# Reject filter names that match nothing, so a typo cannot silently do nothing.
validate_filters() {
    local name entry found bad=0 groups=","
    for entry in "${DISABLE_LIST[@]}"; do
        parse_entry "$entry"
        case "$groups" in *",$E_GROUP,"*) ;; *) groups="$groups$E_GROUP," ;; esac
    done
    local IFS=','
    for name in $GROUP_FILTER; do
        case "$groups" in *",$name,"*) ;; *) err "Unknown group: $name"; bad=1 ;; esac
    done
    for name in $ITEM_FILTER; do
        found=false
        for entry in "${DISABLE_LIST[@]}"; do
            parse_entry "$entry"
            if item_matches "$name"; then found=true; break; fi
        done
        [ "$found" = true ] || { err "Unknown item: $name"; bad=1; }
    done
    for name in $SKIP_FILTER; do
        case "$groups" in *",$name,"*) continue ;; esac
        found=false
        for entry in "${DISABLE_LIST[@]}"; do
            parse_entry "$entry"
            if item_matches "$name"; then found=true; break; fi
        done
        [ "$found" = true ] || { err "Unknown skip name: $name"; bad=1; }
    done
    [ "$bad" -eq 0 ] || exit 2
}

# ---------------------------------------------------------------------------
# Protected list: services this script must never disable.
# ---------------------------------------------------------------------------
PROTECTED_PATTERNS=(
    # login
    'com.apple.loginwindow' 'com.apple.WindowServer'
    'com.apple.opendirectoryd*' 'com.apple.authd' 'com.apple.securityd' 'com.apple.securityd.*'
    'com.apple.security.*' 'com.apple.SecurityAgent*' 'com.apple.ctkd' 'com.apple.coreauthd'
    'com.apple.tccd*' 'com.apple.trustd*' 'com.apple.cfprefsd*' 'com.apple.distnoted*'
    'com.apple.notifyd' 'com.apple.UserEventAgent*' 'com.apple.lsd' 'com.apple.runningboardd'
    'com.apple.coreservicesd' 'com.apple.diskarbitrationd' 'com.apple.fseventsd' 'com.apple.logd*'
    'com.apple.launchd*' 'com.apple.xpc.*'
    # Interactive desktop / app activation and conditional Platform SSO login.
    # Observed labels/MachServices in installed plists; see Apple TN2083.
    'com.apple.Finder' 'com.apple.Dock.*' 'com.apple.SystemUIServer.*'
    'com.apple.coreservices.launchservicesd' 'com.apple.pboard' 'com.apple.WindowManager.*'
    'com.apple.AppSSOAgent*' 'com.apple.AppSSODaemon' 'com.apple.loginwindow.*'
    'com.apple.FileVault*' 'com.apple.security.syspolicy*' 'com.apple.syspolicyd'
    'com.apple.installd' 'com.apple.installcoordinationd'
    # remote access
    'com.openssh.*' 'com.apple.screensharing*' 'com.apple.RemoteDesktop*' 'com.apple.RFBEventHelper'
    'com.apple.remotemanagement*' 'com.apple.RemoteManagement*' 'com.apple.mDNSResponder*'
    'com.apple.configd' 'com.apple.coreservices.useractivityd'
    # hardware
    'com.apple.airportd' 'com.apple.wifi.*' 'com.apple.WirelessRadioManager*' 'com.apple.bluetooth*'
    'com.apple.BTServer*' 'com.apple.sharingd' 'com.apple.wifip2pd' 'com.apple.nearbyd'
    'com.apple.usbd' 'com.apple.usbmuxd' 'com.apple.usbpowerd' 'com.apple.retimerd'
    'com.apple.thunderbolt*' 'com.apple.driver.*' 'com.apple.DriverKit*' 'com.apple.coreaudiod'
    'com.apple.audio.*' 'com.apple.audiomxd' 'com.apple.corebrightnessd' 'com.apple.displaypolicyd'
    'com.apple.powerd' 'com.apple.thermalmonitord' 'com.apple.hidd' 'com.apple.kernelmanagerd'
    'com.apple.storagekitd' 'com.apple.nfcd'
    # Search protection is conditional below; desktop/session protections are not.
    # clock, location, disk hygiene
    'com.apple.timed' 'com.apple.locationd' 'com.apple.newsyslog' 'com.apple.tmp_cleaner'
    'com.apple.bsd.dirhelper'
)

SEARCH_PROTECTED_PATTERNS=(
    'com.apple.metadata.*' 'com.apple.mds' 'com.apple.mds.*' 'com.apple.mdworker*' 'com.apple.mdwrite*'
    'com.apple.mdbulkimport' 'com.apple.Spotlight*'
)

is_protected_name() {
    local p
    local -a patterns=("${PROTECTED_PATTERNS[@]}")
    if [ "${MINIMAL_DESKTOP:-false}" = false ]; then
        patterns+=("${SEARCH_PROTECTED_PATTERNS[@]}")
    fi
    for p in "${patterns[@]}"; do
        # $p is an intentional glob pattern, so it must stay unquoted here.
        # shellcheck disable=SC2254
        case "$1" in $p) return 0 ;; esac
    done
    return 1
}

# Protect every agent that participates in LoginWindow, including array values.
is_loginwindow_agent() {
    local sessions
    sessions=$(plutil -extract LimitLoadToSessionType xml1 -o - "$1" 2>/dev/null) || return 1
    [[ $sessions == *'<string>LoginWindow</string>'* ]]
}

# ---------------------------------------------------------------------------
# launchd label index: label <TAB> domain-type <TAB> plist path.
# Daemons: system. Agents: inspect session type (Aqua/gui or Background/user).
# ---------------------------------------------------------------------------
IDX_FILE=""

# Apple TN2083: Background agents live in the per-user bootstrap; Aqua agents
# live in the GUI session. Agent directory alone does not determine the domain.
agent_domains() {
    local sessions
    # JSON serialization rejects scalar plist strings; XML supports both forms.
    sessions=$(plutil -extract LimitLoadToSessionType xml1 -o - "$1" 2>/dev/null) || {
        echo gui; return;
    }
    [[ $sessions != *'<string>Background</string>'* ]] || echo user
    [[ $sessions != *'<string>Aqua</string>'* && $sessions != *'<string>LoginWindow</string>'* ]] || echo gui
    return 0
}
build_index() {
    IDX_FILE=$(mktemp -t disable-idx.XXXXXX) || { err "mktemp failed"; exit 1; }
    trap 'rm -f "$IDX_FILE"' EXIT
    local dir kind dtype domains f label
    for dir in \
        /System/Library/LaunchAgents /System/Library/LaunchDaemons \
        /Library/Apple/System/Library/LaunchAgents /Library/Apple/System/Library/LaunchDaemons \
        /System/Cryptexes/App/System/Library/LaunchAgents /System/Cryptexes/App/System/Library/LaunchDaemons
    do
        [ -d "$dir" ] || continue
        case "$dir" in *LaunchAgents) kind=agent ;; *) kind=system ;; esac
        if [ "${SYSTEM_ONLY:-false}" = true ] && [ "$kind" = agent ]; then continue; fi
        for f in "$dir"/*.plist; do
            [ -e "$f" ] || continue
            label=$(plutil -extract Label raw -o - "$f" 2>/dev/null) || continue
            [ -n "$label" ] || continue
            if [ "$kind" = agent ]; then domains=$(agent_domains "$f"); else domains=system; fi
            [ -n "$domains" ] || continue
            while IFS= read -r dtype; do
                printf '%s\t%s\t%s\n' "$label" "$dtype" "$f" >> "$IDX_FILE" || { err "Cannot write launchd index."; exit 1; }
            done <<< "$domains"
        done
    done
    [ -s "$IDX_FILE" ] || { err "No launchd plists could be indexed; refusing a misleading empty result."; exit 1; }
    log "Indexed $(wc -l < "$IDX_FILE" | tr -d ' ') launchd labels"
}

# idx_lookup LABEL -> lines "dtype<TAB>path", one per domain the label exists in
idx_lookup() {
    awk -F'\t' -v l="$1" '$1==l && !seen[$2]++ { print $2 "\t" $3 }' "$IDX_FILE"
}

dom_of() {
    case "$1" in
        system) echo system ;;
        gui|user) printf '%s/%s\n' "$1" "$REAL_UID" ;;
        *) return 1 ;;
    esac
}

USER_USABLE=false

# Cached `launchctl print-disabled` output per domain.
DIS_GUI=""
DIS_SYS=""
DIS_GUI_OK=false
DIS_SYS_OK=false
DIS_USER=""
DIS_USER_OK=false

refresh_disabled() {
    case "$1" in
        system)
            DIS_SYS_OK=false
            DIS_SYS=$(launchctl print-disabled system 2>/dev/null) || return 1
            DIS_SYS_OK=true ;;
        gui)
            DIS_GUI_OK=false
            [ "$USER_USABLE" = true ] || return 1
            DIS_GUI=$(launchctl print-disabled "gui/$REAL_UID" 2>/dev/null) || return 1
            DIS_GUI_OK=true ;;
        user)
            DIS_USER_OK=false
            [ "$USER_USABLE" = true ] || return 1
            DIS_USER=$(launchctl print-disabled "user/$REAL_UID" 2>/dev/null) || return 1
            DIS_USER_OK=true ;;
        *) return 1 ;;
    esac
}

disabled_state_known() {
    case "$1" in
        system) [ "$DIS_SYS_OK" = true ] ;;
        gui) [ "$DIS_GUI_OK" = true ] ;;
        user) [ "$DIS_USER_OK" = true ] ;;
        *) return 1 ;;
    esac
}

load_disabled() {
    refresh_disabled system || warn "Cannot read system launchd overrides; state will be unknown."
    [ "${SYSTEM_ONLY:-false}" = false ] || return 0
    refresh_disabled gui || warn "Cannot read target GUI domain; state will be unknown."
    refresh_disabled user || warn "Cannot read target per-user domain; state will be unknown."
}

is_disabled() {
    local db
    case "$1" in gui) db="$DIS_GUI" ;; user) db="$DIS_USER" ;; system) db="$DIS_SYS" ;; *) return 1 ;; esac
    printf '%s\n' "$db" | awk -v label="\"$2\"" '
        $1 == label && $2 == "=>" && ($3 == "disabled" || $3 == "true") { found=1 }
        END { exit !found }'
}

# launchd templates can have no PID while their child instances still run.
# Parse only the explicit instances block, never arbitrary service names.
parse_job_instances() {
    printf '%s\n' "$2" | awk -v prefix="$1." '
        $1 == "copy" && $2 == "count" && $3 == "=" { copies=$4+0 }
        /^[[:space:]]*instances = [{]/ { inside=1; next }
        inside && /^[[:space:]]*[}]/ { inside=0; next }
        inside {
            name=$0
            sub(/^[[:space:]]*/, "", name)
            sub(/,[[:space:]]*$/, "", name)
            sub(/[[:space:]]*$/, "", name)
            if (name == "") next
            if (index(name, prefix) != 1 || name ~ /[^A-Za-z0-9_.-]/) { bad=1; next }
            print name; count++
        }
        END { if (bad || inside || (copies > 0 && count == 0)) exit 1 }'
}

job_instances() {
    local output
    if output=$(launchctl print "$(dom_of "$1")/$2" 2>&1); then
        parse_job_instances "$2" "$output"
    elif [[ $output == *"Could not find service"* ]]; then
        return 0
    else
        return 1
    fi
}

# Consume the complete launchctl output: grep -q can SIGPIPE launchctl under pipefail.
runtime_state() {
    local output instances instance child_state result=idle depth="${3:-0}"
    [ "$depth" -lt 4 ] || { echo unknown; return; }
    if output=$(launchctl print "$(dom_of "$1")/$2" 2>&1); then
        if printf '%s\n' "$output" | grep -E '^[[:space:]]*pid = [0-9]+' >/dev/null; then
            echo running
        else
            instances=$(parse_job_instances "$2" "$output") || { echo unknown; return; }
            if [ -n "$instances" ]; then
                while IFS= read -r instance; do
                    child_state=$(runtime_state "$1" "$instance" "$((depth + 1))")
                    case "$child_state" in
                        running) echo running; return ;;
                        unknown) result=unknown ;;
                    esac
                done <<< "$instances"
            fi
            echo "$result"
        fi
    elif [[ $output == *"Could not find service"* ]]; then
        echo unloaded
    else
        echo unknown
    fi
}

is_loaded() { launchctl print "$(dom_of "$1")/$2" >/dev/null 2>&1; }

# Preserve the worst state across all domains. Unknown is never a successful check.
svc_state() {
    local found dtype path st rank worst=-1 out=absent run
    found=$(idx_lookup "$1")
    [ -n "$found" ] || { echo absent; return; }
    while IFS=$'\t' read -r dtype path; do
        st=unknown
        if disabled_state_known "$dtype"; then
            if is_protected_name "$1" || is_loginwindow_agent "$path"; then
                st=protected
                is_disabled "$dtype" "$1" && st=protected+disabled
            else
                run=$(runtime_state "$dtype" "$1")
                if [ "$run" != unknown ]; then
                    st="enabled+$run"
                    [ "$run" != unloaded ] || st=enabled+idle
                    if is_disabled "$dtype" "$1"; then
                        case "$run" in
                            unloaded) st=disabled ;;
                            idle) st=disabled+loaded ;;
                            running) st=disabled+running ;;
                        esac
                    fi
                fi
            fi
        fi
        case "$st" in
            protected) rank=0 ;; disabled) rank=1 ;; disabled+loaded|disabled+running) rank=2 ;;
            enabled+idle) rank=3 ;; enabled+running) rank=4 ;;
            protected+disabled) rank=5 ;; *) rank=6 ;;
        esac
        if [ "$rank" -gt "$worst" ]; then worst=$rank; out=$st; fi
    done <<< "$found"
    echo "$out"
}

# ---------------------------------------------------------------------------
# Preference helpers. SPEC = pref:SCOPE:DOMAIN:KEY:TYPE:VALUE
# ---------------------------------------------------------------------------
pref_read() {   # scope domain key
    case "$1" in
        user)        as_user defaults read "$2" "$3" ;;
        currenthost) as_user defaults -currentHost read "$2" "$3" ;;
        system)      defaults read "$2" "$3" ;;
    esac
}
pref_write() {  # scope domain key type value
    case "$1" in
        user)        as_user defaults write "$2" "$3" "$4" "$5" ;;
        currenthost) as_user defaults -currentHost write "$2" "$3" "$4" "$5" ;;
        system)      defaults write "$2" "$3" "$4" "$5" ;;
    esac
}
pref_delete() { # scope domain key
    case "$1" in
        user)        as_user defaults delete "$2" "$3" >/dev/null 2>&1 ;;
        currenthost) as_user defaults -currentHost delete "$2" "$3" >/dev/null 2>&1 ;;
        system)      defaults delete "$2" "$3" >/dev/null 2>&1 ;;
    esac
}
# Value as `defaults read` prints it.
pref_norm() {
    if [ "$1" = "-bool" ]; then
        case "$2" in true) echo 1 ;; false) echo 0 ;; *) echo "$2" ;; esac
    else
        echo "$2"
    fi
}

# Live read-back alone does not establish disk persistence on SIP-enabled macOS.
_DB_QUEUE=()
_DB_COUNT=0
_DB_BACKED_UP=""

override_db_path() {
    case "$1" in
        system) printf '/var/db/com.apple.xpc.launchd/disabled.plist\n' ;;
        gui|user)
            [[ $REAL_UID =~ ^[0-9]+$ ]] && [ "$REAL_UID" -gt 0 ] || return 1
            printf '/var/db/com.apple.xpc.launchd/disabled.%s.plist\n' "$REAL_UID" ;;
        *) return 1 ;;
    esac
}

queue_override() {
    # Labels become PlistBuddy keys, never commands or key-path expressions.
    case "$2" in ''|*[!a-zA-Z0-9_.-]*) return 1 ;; esac
    case "$3" in true|false) ;; *) return 1 ;; esac
    override_db_path "$1" >/dev/null || return 1
    _DB_QUEUE[$_DB_COUNT]="$1:$2:$3"
    _DB_COUNT=$((_DB_COUNT + 1))
}

flush_overrides() {
    [ "$_DB_COUNT" -gt 0 ] || return 0
    local i dtype label value db backup current output command
    # Track backups across an early restore flush and the final flush.
    log "Persisting $_DB_COUNT selected launchd overrides to disk."
    for ((i = 0; i < _DB_COUNT; i++)); do
        IFS=: read -r dtype label value <<< "${_DB_QUEUE[$i]}"
        db=$(override_db_path "$dtype") || return 1
        # Never follow a substituted database or replace a corrupt one.
        if [ -L "$db" ] || [ ! -f "$db" ] || ! /usr/bin/plutil -lint "$db" >/dev/null; then
            err "Refusing missing, symlinked or invalid override database: $db"
            return 1
        fi
        if [[ $_DB_BACKED_UP != *"|$db|"* ]]; then
            backup="${LOG}.${db##*/}.before.plist"
            if ! /bin/cp -p "$db" "$backup" || ! /bin/chmod 600 "$backup"; then
                err "Cannot back up $db; no further disk writes."
                return 1
            fi
            _DB_BACKED_UP="${_DB_BACKED_UP}|$db|"
            log "Override backup: $backup"
        fi
        current=$(/usr/libexec/PlistBuddy -c "Print :$label" "$db" 2>/dev/null) || current=""
        if [ "$current" != "$value" ]; then
            if [ -n "$current" ]; then
                command="Set :$label $value"
            else
                command="Add :$label bool $value"
            fi
            if ! output=$(/usr/libexec/PlistBuddy -c "$command" "$db" 2>&1); then
                err "$label: disk override write failed: $output"
                return 1
            fi
        fi
    done
    # Verify the whole selection after all writes, not just the last edited key.
    for ((i = 0; i < _DB_COUNT; i++)); do
        IFS=: read -r dtype label value <<< "${_DB_QUEUE[$i]}"
        db=$(override_db_path "$dtype") || return 1
        current=$(/usr/libexec/PlistBuddy -c "Print :$label" "$db" 2>/dev/null) || current=""
        if [ "$current" != "$value" ]; then
            err "$label: disk override read-back mismatch in $db"
            return 1
        fi
    done
    ok "All $_DB_COUNT selected disk overrides verified; reboot verification remains required."
    _DB_QUEUE=()
    _DB_COUNT=0
}

# ---------------------------------------------------------------------------
# Counters
# ---------------------------------------------------------------------------
C_DONE=0; C_SKIP=0; C_ABSENT=0; C_FAIL=0; C_REFUSED=0; C_STILL=0
V_OK=0; V_BAD=0

# macOS 27 campo retries XPC lookups aggressively when either provider stops.
# Stop the consumer first on disable; restore its providers before the consumer.
ordered_entries() {
    local action="$1" entry host=""
    for entry in "${DISABLE_LIST[@]}"; do
        case "$entry" in apple_intel\|com.apple.campo\|*) host="$entry"; break ;; esac
    done
    if [ "$action" = disable ] && [ -n "$host" ]; then printf '%s\n' "$host"; fi
    for entry in "${DISABLE_LIST[@]}"; do
        [ "$entry" = "$host" ] || printf '%s\n' "$entry"
    done
    if [ "$action" != disable ] && [ -n "$host" ]; then printf '%s\n' "$host"; fi
    return 0
}

campo_is_unloaded() {
    local output
    [ -n "$(idx_lookup com.apple.campo)" ] || return 0
    [ "$USER_USABLE" = true ] || return 1
    refresh_disabled gui && is_disabled gui com.apple.campo || return 1
    if output=$(launchctl print "gui/$REAL_UID/com.apple.campo" 2>&1); then
        return 1 # Idle but loaded can still be activated through XPC.
    fi
    [[ $output == *"Could not find service"* ]]
}
campo_will_be_disabled() {
    local i db value
    [ -n "$(idx_lookup com.apple.campo)" ] || return 0
    # Subset/--skip runs must not disable providers for an enabled host at boot.
    for ((i = _DB_COUNT - 1; i >= 0; i--)); do
        case "${_DB_QUEUE[$i]}" in
            gui:com.apple.campo:*)
                [ "${_DB_QUEUE[$i]}" = gui:com.apple.campo:true ]; return $? ;;
        esac
    done
    db=$(override_db_path gui) || return 1
    value=$(/usr/libexec/PlistBuddy -c 'Print :com.apple.campo' "$db" 2>/dev/null) || return 1
    [ "$value" = true ]
}


campo_providers_enabled() {
    local label db value
    refresh_disabled gui || return 1
    db=$(override_db_path gui) || return 1
    /usr/bin/plutil -lint "$db" >/dev/null 2>&1 || return 1
    for label in com.apple.generativeexperiencesd com.apple.GenerativeFunctions.agentstored; do
        is_disabled gui "$label" && return 1
        value=$(/usr/libexec/PlistBuddy -c "Print :$label" "$db" 2>/dev/null) || value=""
        [ "$value" != true ] || return 1
    done
    return 0
}

# ---------------------------------------------------------------------------
# Actions
# ---------------------------------------------------------------------------
act_one() {   # action label dtype path
    local action="$1" label="$2" dtype="$3" path="$4" dom output run instances instance child_state
    dom=$(dom_of "$dtype")
    if [ "$dtype" != system ] && [ "$USER_USABLE" = false ]; then
        err "$label: no valid target user; not changing the root user's domain"
        C_FAIL=$((C_FAIL + 1)); return
    fi
    if [ "$action" = disable ]; then
        if is_protected_name "$label" || is_loginwindow_agent "$path"; then
            if [ "${MINIMAL_DESKTOP:-false}" = true ] && [ -z "${ITEM_FILTER:-}" ]; then
                log "$label: preserved interactive/session/hardware service"
                C_SKIP=$((C_SKIP + 1))
            else
                err "$label: PROTECTED (login, remote access, hardware or Spotlight); refused"
                C_REFUSED=$((C_REFUSED + 1))
            fi
            return
        fi
        case "$label" in
            com.apple.generativeexperiencesd|com.apple.GenerativeFunctions.agentstored)
                if ! campo_will_be_disabled; then
                    err "$label: campo must also be persistently disabled; include --item campo,generativeexperiencesd,GenerativeFunctions.agentstored"
                    C_REFUSED=$((C_REFUSED + 1)); return
                fi ;;
        esac
        instances=$(job_instances "$dtype" "$label") || {
            err "$label: cannot inspect launchd instances; no change"
            C_FAIL=$((C_FAIL + 1)); return;
        }
        if ! queue_override "$dtype" "$label" true; then
            err "$label: invalid disk override target"
            C_FAIL=$((C_FAIL + 1)); return
        fi
        case "$label" in
            com.apple.generativeexperiencesd|com.apple.GenerativeFunctions.agentstored)
                if ! campo_is_unloaded; then
                    warn "$label: queued for disk disable only; campo is loaded or unconfirmed. Live provider left unchanged to avoid the macOS 27 retry loop."
                    C_STILL=$((C_STILL + 1)); return
                fi ;;
        esac
        if ! output=$(launchctl disable "$dom/$label" 2>&1); then
            err "$label: disable failed: $output"
            C_FAIL=$((C_FAIL + 1)); return
        fi
        if ! refresh_disabled "$dtype" || ! is_disabled "$dtype" "$label"; then
            err "$label: could not confirm live disable"
            C_FAIL=$((C_FAIL + 1)); return
        fi
        if [ -n "$instances" ]; then
            while IFS= read -r instance; do
                output=$(launchctl bootout "$dom/$instance" 2>&1) || warn "$instance: bootout: $output"
            done <<< "$instances"
        fi
        output=$(launchctl bootout "$dom/$label" 2>&1) || warn "$label: bootout: $output"
        run=$(runtime_state "$dtype" "$label")
        if [ -n "$instances" ]; then
            while IFS= read -r instance; do
                child_state=$(runtime_state "$dtype" "$instance")
                if [ "$child_state" = running ]; then run=running; break
                elif [ "$child_state" = unknown ] && [ "$run" != running ]; then run=unknown
                elif [ "$child_state" = idle ] && [ "$run" = unloaded ]; then run=idle; fi
            done <<< "$instances"
        fi
        if [ "$run" = running ] || [ "$run" = idle ]; then
            warn "$label: override is disabled, job is still loaded ($run); reboot and verify"
            C_STILL=$((C_STILL + 1)); return
        elif [ "$run" = unknown ]; then
            err "$label: disabled, but cannot determine runtime state"
            C_FAIL=$((C_FAIL + 1)); return
        fi
        ok "$label: disabled and stopped ($dom)"
    else
        if [ "$label" = com.apple.campo ]; then
            # Commit preceding provider restores before starting their consumer.
            if ! flush_overrides || ! campo_providers_enabled; then
                err "campo: restore its providers first: --restore --item generativeexperiencesd,GenerativeFunctions.agentstored,campo"
                C_FAIL=$((C_FAIL + 1)); return
            fi
        fi
        if ! queue_override "$dtype" "$label" false; then
            err "$label: invalid disk override target"
            C_FAIL=$((C_FAIL + 1)); return
        fi
        if ! output=$(launchctl enable "$dom/$label" 2>&1); then
            err "$label: enable failed: $output"
            C_FAIL=$((C_FAIL + 1)); return
        fi
        if ! refresh_disabled "$dtype" || is_disabled "$dtype" "$label"; then
            err "$label: could not confirm enable"
            C_FAIL=$((C_FAIL + 1)); return
        fi
        if ! is_loaded "$dtype" "$label"; then
            if ! output=$(launchctl bootstrap "$dom" "$path" 2>&1); then
                err "$label: enabled, but bootstrap failed: $output"
                C_FAIL=$((C_FAIL + 1)); return
            fi
        fi
        ok "$label: enabled ($dom)"
    fi
    C_DONE=$((C_DONE + 1))
}

act_svc() {   # action
    local action="$1" label found dtype path
    local -a labels
    IFS=',' read -r -a labels <<< "$E_SPEC"
    for label in "${labels[@]}"; do
        found=$(idx_lookup "$label")
        if [ -z "$found" ]; then
            log "$label: not installed on this macOS, skipped"
            C_ABSENT=$((C_ABSENT + 1)); continue
        fi
        # A label can exist as both an agent and a daemon; handle each.
        while IFS=$'\t' read -r dtype path; do
            act_one "$action" "$label" "$dtype" "$path"
        done <<< "$found"
    done
}

act_pref() {  # action
    local action="$1" scope dom key type val now
    IFS=: read -r _ scope dom key type val <<< "$E_SPEC"
    if [ "$scope" != system ] && [ "$USER_USABLE" = false ]; then
        err "$key: no valid target user; not changing root preferences"
        C_FAIL=$((C_FAIL + 1)); return
    fi
    if [ "$action" = disable ]; then
        if ! pref_write "$scope" "$dom" "$key" "$type" "$val"; then
            err "$E_KEY: defaults write failed"; C_FAIL=$((C_FAIL + 1)); return
        fi
        now=$(pref_read "$scope" "$dom" "$key")
        if [ "$now" = "$(pref_norm "$type" "$val")" ]; then
            ok "$E_KEY: $key = $val"; C_DONE=$((C_DONE + 1))
        else
            err "$E_KEY: wrote $val but read back '$now'"; C_FAIL=$((C_FAIL + 1))
        fi
    else
        if now=$(pref_read "$scope" "$dom" "$key" 2>&1); then
            if ! pref_delete "$scope" "$dom" "$key"; then
                err "$E_KEY: defaults delete failed"; C_FAIL=$((C_FAIL + 1)); return
            fi
            if now=$(pref_read "$scope" "$dom" "$key" 2>&1); then
                err "$E_KEY: preference still present after delete"; C_FAIL=$((C_FAIL + 1)); return
            fi
        fi
        case "$now" in
            *"does not exist"*|*"Could not find key"*) ;;
            *) err "$E_KEY: cannot confirm preference removal: $now"; C_FAIL=$((C_FAIL + 1)); return ;;
        esac
        ok "$E_KEY: $key unset (OS fallback, not a backup of the previous value)"
        C_DONE=$((C_DONE + 1))
    fi
}

# ---------------------------------------------------------------------------
# State display (dry-run / prompt) and verification
# ---------------------------------------------------------------------------
describe_state() {
    local label scope dom key type val cur out=""
    case "$E_SPEC" in
        pref:*)
            IFS=: read -r _ scope dom key type val <<< "$E_SPEC"
            cur=$(pref_read "$scope" "$dom" "$key" 2>/dev/null) || cur=""
            echo "$key=${cur:-(unset)} (want $(pref_norm "$type" "$val"))"
            ;;
        *)
            local IFS=','
            for label in $E_SPEC; do out="$out ${label#com.apple.}=$(svc_state "$label")"; done
            echo "${out# }"
            ;;
    esac
}

verify_item() {
    local label scope dom key type val cur st bad=0 skipped=true detail=""
    case "$E_SPEC" in
        pref:*)
            skipped=false
            IFS=: read -r _ scope dom key type val <<< "$E_SPEC"
            if [ "$scope" != system ] && [ "$USER_USABLE" = false ]; then
                bad=1; detail="no valid target user"
            else
                cur=$(pref_read "$scope" "$dom" "$key" 2>/dev/null) || cur=""
                if [ "$cur" = "$(pref_norm "$type" "$val")" ]; then detail="$key=$cur"
                else bad=1; detail="$key is '${cur:-unset}', want $(pref_norm "$type" "$val")"; fi
            fi
            ;;
        *)
            local IFS=','
            for label in $E_SPEC; do
                st=$(svc_state "$label")
                detail="$detail ${label#com.apple.}:$st"
                case "$st" in
                    absent|protected) ;;
                    disabled) skipped=false ;;
                    *) bad=1; skipped=false ;;
                esac
            done
            ;;
    esac
    if [ "$bad" -ne 0 ]; then
        V_BAD=$((V_BAD + 1))
        printf "  DRIFT %-44s %s\n" "$E_KEY" "$detail"
    elif [ "$skipped" = true ]; then
        V_SKIP=$((V_SKIP + 1))
        printf "  SKIP  %-44s %s\n" "$E_KEY" "$detail"
    else
        V_OK=$((V_OK + 1))
        printf "  OK    %-44s %s\n" "$E_KEY" "$detail"
    fi
}

# ---------------------------------------------------------------------------
# Interactive prompt. Sets ACTION: disable | restore | skip
# ---------------------------------------------------------------------------
_accept_all=false
ACTION="disable"
confirm_item() {  # n total
    local default_action ans
    default_action=$([ "$RESTORE_MODE" = true ] && echo restore || echo disable)
    if [ "$YES_ALL" = true ] || [ "$_accept_all" = true ]; then ACTION="$default_action"; return; fi
    echo ""; sep
    printf "  [%d/%d] %s  (%s)\n" "$1" "$2" "$E_KEY" "$E_GROUP"
    printf "  What:    %s\n" "$E_DESC"
    printf "  State:   %s\n" "$(describe_state)"
    printf "  Action? [d=disable r=restore n=skip a=all q=quit] (default %s): " "${default_action:0:1}"
    IFS= read -r ans < /dev/tty || ans=q
    ans=$(printf '%s' "$ans" | tr -d '\r' | tr '[:upper:]' '[:lower:]' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
    case "$ans" in
        "")        ACTION="$default_action" ;;
        d|disable) ACTION="disable" ;;
        r|restore) ACTION="restore" ;;
        n|no)      ACTION="skip" ;;
        a|all)     _accept_all=true; ACTION="$default_action" ;;
        q|quit)    log "Quit at $E_KEY."; summary; return 2 ;;
        *)         warn "Unrecognised '$ans', skipping"; ACTION="skip" ;;
    esac
}

summary() {
    header "SUMMARY"
    if [ "$VERIFY_ONLY" = true ]; then
        log "In place: $V_OK   Drift: $V_BAD   Absent/protected: $V_SKIP"
    elif [ "$DRY_RUN" = true ]; then
        log "DRY RUN: no changes made"
    else
        log "Done: $C_DONE  Skipped: $C_SKIP  Not installed: $C_ABSENT  Still loaded/deferred: $C_STILL  Refused: $C_REFUSED  Failed: $C_FAIL"
        log "Log: $LOG"
    fi
}

# ---------------------------------------------------------------------------
# MAIN
# ---------------------------------------------------------------------------
apply_status() {
    [ "$C_FAIL" -eq 0 ] && [ "$C_REFUSED" -eq 0 ] && [ "$C_STILL" -eq 0 ]
}

finish_apply() {
    flush_overrides || C_FAIL=$((C_FAIL + 1))
}

main() {
    set -uo pipefail
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin
    export LC_ALL=C
    DRY_RUN=false; YES_ALL=false; LIST_ONLY=false; RESTORE_MODE=false
    VERIFY_ONLY=false; AGGRESSIVE=false; READ_ONLY=false
    MINIMAL_DESKTOP=false; SYSTEM_ONLY=false; SYSTEM_LABELS=""
    GROUP_FILTER=""; ITEM_FILTER=""; SKIP_FILTER=""; LOG=""
    C_DONE=0; C_SKIP=0; C_ABSENT=0; C_FAIL=0; C_REFUSED=0; C_STILL=0
    V_OK=0; V_BAD=0; V_SKIP=0; _accept_all=false
    _DB_QUEUE=(); _DB_COUNT=0; _DB_BACKED_UP=""
    local entry kind current_group="" total=0 n=0 action sip_status

    while [ $# -gt 0 ]; do
        case "$1" in
            --dry-run) DRY_RUN=true ;;
            --yes) YES_ALL=true ;;
            --list) LIST_ONLY=true ;;
            --restore) RESTORE_MODE=true ;;
            --verify) VERIFY_ONLY=true ;;
            --aggressive) AGGRESSIVE=true ;;
            --system-only) SYSTEM_ONLY=true ;;
            --minimal-desktop) MINIMAL_DESKTOP=true; AGGRESSIVE=true ;;
            --group) need_arg "$1" "$#" "${2:-}"; GROUP_FILTER="$2"; shift ;;
            --item) need_arg "$1" "$#" "${2:-}"; ITEM_FILTER="$2"; shift ;;
            --skip) need_arg "$1" "$#" "${2:-}"; SKIP_FILTER="$2"; shift ;;
            -h|--help) usage; return 0 ;;
            *) err "Unknown option: $1 (see --help)"; return 2 ;;
        esac
        shift
    done
    if [ "$VERIFY_ONLY" = true ] && { [ "$RESTORE_MODE" = true ] || [ "$DRY_RUN" = true ]; }; then
        err "--verify cannot be combined with --restore or --dry-run"
        return 2
    fi
    validate_filters
    if [ "$SYSTEM_ONLY" = true ]; then
        # Restrict the index itself, including labels shared by an agent and daemon.
        build_index
        SYSTEM_LABELS=$(cut -f1 "$IDX_FILE" | paste -sd, -) || return 1
        log 'System only: installed daemons and system preferences; no user or GUI changes.'
    fi
    if [ "$LIST_ONLY" = true ]; then
        header "DISABLE: $TOTAL_ITEMS registry items (including opt-in aggressive)"
        for entry in "${DISABLE_LIST[@]}"; do
            parse_entry "$entry"
            if [ -n "$GROUP_FILTER$ITEM_FILTER$SKIP_FILTER" ] || [ "$MINIMAL_DESKTOP" = true ] || [ "$SYSTEM_ONLY" = true ]; then selected || continue; fi
            if [ "$E_GROUP" != "$current_group" ]; then
                printf '\n  -- %s --\n' "$E_GROUP"; current_group="$E_GROUP"
            fi
            case "$E_SPEC" in pref:*) kind=defaults ;; *) kind=launchctl ;; esac
            printf '  %-52s [%-9s] %s\n' "$E_KEY" "$kind" "$E_DESC"
        done
        return 0
    fi
    [ "$(uname -s)" = Darwin ] || { err "This script requires macOS."; return 1; }
    { [ "$DRY_RUN" = true ] || [ "$VERIFY_ONLY" = true ]; } && READ_ONLY=true
    if [ "$READ_ONLY" = false ] && [ "$EUID" -ne 0 ]; then
        err "Must run as root to apply: sudo ./disable.sh"
        return 1
    fi
    resolve_user || { err "Cannot resolve target user: ${SUDO_USER:-console}"; return 1; }
    if [ "$READ_ONLY" = false ]; then
        if [ "$YES_ALL" = false ] && ! { : </dev/tty; } 2>/dev/null; then
            err "No controlling terminal; use --yes or --dry-run."
            return 1
        fi
        umask 077
        LOG=$(mktemp /var/log/machete-disable.XXXXXX) || { err "Cannot create protected log."; return 1; }
        exec > >(tee -a "$LOG") 2>&1
    fi
    for entry in "${DISABLE_LIST[@]}"; do
        parse_entry "$entry"; selected && total=$((total + 1))
    done
    [ "$total" -gt 0 ] || { err "No items match the filters."; return 2; }
    header "DISABLE: macOS $(sw_vers -productVersion) build $(sw_vers -buildVersion)"
    log "User: ${REAL_USER:-none} (uid $REAL_UID); items: $total of $TOTAL_ITEMS"
    action=disable
    [ "$RESTORE_MODE" = true ] && action=restore
    log "Action: $action; dry-run: $DRY_RUN; verify: $VERIFY_ONLY"
    if [ "$action" = disable ] && [ "$VERIFY_ONLY" = false ]; then
        if ! sip_status=$(csrutil status 2>&1); then
            warn "Cannot determine SIP status; persistent disabling is not established."
        elif [ "$sip_status" = "System Integrity Protection status: disabled." ]; then
            log "SIP disabled; reboot verification is still required."
        else
            warn "$sip_status"
            warn "SIP is not confirmed disabled. macOS may reject unloads, discard overrides at boot or restart jobs; no enforcement monitor is installed."
        fi
    fi
    if [ "$MINIMAL_DESKTOP" = true ]; then
        warn "Minimal desktop: consumer/cloud/AI/media/account features will be unavailable; use --restore --item KEY to re-enable."
        log "Core login, Finder/Dock, hardware and remote access remain protected. No app bundles or recovery settings are removed."
        [ "$SYSTEM_ONLY" = true ] || log "Disabling campo removes macOS 27 Cmd-Space/Apps gestures."
    fi
    [ "$SYSTEM_ONLY" = true ] || build_index
    load_disabled
    while IFS= read -r entry; do
        parse_entry "$entry"
        selected || continue
        n=$((n + 1))
        if [ "$VERIFY_ONLY" = true ]; then
            verify_item
        elif [ "$DRY_RUN" = true ]; then
            printf '  [%3d/%d] %-44s action=%s %s\n' "$n" "$total" "$E_KEY" "$action" "$(describe_state)"
        else
            if ! confirm_item "$n" "$total"; then
                finish_apply
                apply_status; return $?
            fi
            log "Before $E_KEY: $(describe_state)"
            case "$ACTION" in
                skip) log "$E_KEY: skipped"; C_SKIP=$((C_SKIP + 1)) ;;
                *)
                    case "$E_SPEC" in pref:*) act_pref "$ACTION" ;; *) act_svc "$ACTION" ;; esac ;;
            esac
        fi
    done < <(ordered_entries "$action")
    if [ "$READ_ONLY" = false ]; then
        finish_apply
    fi
    summary
    if [ "$VERIFY_ONLY" = true ]; then
        [ "$V_BAD" -eq 0 ]; return $?
    fi
    if [ "$READ_ONLY" = false ]; then
        if [ "$RESTORE_MODE" = false ]; then
            log "Reboot, test required features, then repeat this selection with --verify instead of --yes."
            log "To reset only this selection, repeat the same flags with --restore."
        fi
        apply_status; return $?
    fi
    return 0
}

# Sourcing exposes the same functions to isolated tests; it never runs system operations.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
