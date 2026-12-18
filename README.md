# Machete aka Mac-hete

Machete targets dedicated Apple Silicon inference hosts, not daily drivers.
The goal is to leave more unified memory and compute time for the model by
removing unnecessary background work. **New here? Start with the [step-by-step guide](#step-by-step-guide).**

## Step-by-step guide

Use this if the Mac's main job is running AI models. You can control it from
another computer over your network. You do **not** need to delete Mac apps,
turn off Apple's security protections, or run every script in this repository.

**Before starting:** Back up the Mac, make sure you can get to it in person,
and check that your AI software runs while the Mac is logged out. A locked
screen is not the same as logging out. If your AI app closes when you log out,
stop here and set it up for remote use first. Do not use these profiles on a
work- or school-managed Mac.

### 1. Connect and download

Open Terminal on your other computer. Follow [Download and run over SSH](#download-and-run-over-ssh)
to connect to the Mac and download Machete. SSH means a remote Terminal window.
Once connected, commands run on the **AI Mac**, not your other computer.
If you already installed this version, just type `cd ~/machete` after connecting.

### 2. Save your starting numbers and preview the changes

Copy one line at a time and press Return. Do this when the Mac has settled down
and before loading a model. Neither command changes system settings.

```bash
./machete.sh --baseline
./machete.sh --inference-appliance --dry-run
```

The first command saves measurements. The second shows what would stop. Read the
plain-language descriptions on the right. **If you are unsure, stop here.**

| Choose one | What you give up |
|---|---|
| `--headless` | Lighter changes, including some diagnostic reporting, advance loading of apps and game features. Keeps Spotlight, printing and Time Machine out of the plan. |
| `--inference-appliance` | Broader changes. Also targets Spotlight search, **Time Machine backups**, printing, media controls, content caching, Apple account and model services. Some AI apps that use Apple's Core ML may stop working. |

To try the lighter option, replace `--inference-appliance` with `--headless` in
**all three** commands for preview, apply and verification. To keep Time Machine
with the broader option, add `--skip backupd,backupd-helper` to all three instead.
Neither profile changes Wi-Fi, SSH, the GPU memory limit or desktop login settings.

### 3. Apply only if you accept the trade-offs

```bash
sudo ./machete.sh --inference-appliance
```

Enter the Mac administrator password when asked. **No characters appear as you
type.** Press Return. Check the list again. Type `APPLY` and press Return to
proceed, or just press Return to cancel. Don't close the window while it runs.

If you see errors, some changes may already have happened. Read the messages;
do not run the command repeatedly. You can [undo the run](#5-undo-the-changes).
A second application is blocked while a recovery list exists.

### 4. Restart and check the result

Restart the Mac yourself when you have local access. SSH disconnects during a
restart. FileVault may require someone at the Mac to unlock it. Leave the desktop
logged out. Reconnect using the same SSH account, wait for the Mac to settle,
then run:

```bash
cd ~/machete
./machete.sh --inference-appliance --verify
./machete.sh --compare
```

**Verify** checks which selected services are actually off. If some are still
loaded, macOS may have refused or reversed the change. Do not turn off security
protections just to clear a warning. **Compare** shows your starting numbers,
today's numbers and the difference. Lower background CPU use and less memory
held by the system are encouraging, but the numbers fluctuate. Run your usual
model and check speed and reliability before deciding to keep the changes.

### 5. Undo the changes

```bash
cd ~/machete
sudo ./machete.sh --restore
```

Check the list, type `RESTORE`, press Return and restart the Mac. This re-enables
only the jobs recorded for the last `machete.sh` run, including any it tried to
change before an error. Jobs already disabled at the start are left alone. It does
not recreate an exact copy of the old settings, undo other scripts or recover
missed backups. If restoration fails, the list is kept so you can retry.

**You can stop here.** The rest of this README covers advanced options and
separate tools. The launchd inventory was inspected on macOS 27.2.1; results
vary by Mac and operating system version.

Includes SSV removal experiments, preference tuning, launchd service controls,
and a memory/CPU/GPU benchmark suite.

---

> [!WARNING]
> **`debloat.sh` makes irreversible changes to macOS internals.**
>
> - Requires **SIP disabled** and **authenticated-root disabled** (Recovery-only operations)
> - Modifies the **Sealed System Volume** — macOS software updates **will no longer work** after running `debloat.sh`
> - A failed or incomplete run can leave the system **unbootable**
> - A restore snapshot is attempted before SSV changes; retain an independent backup and copy `restore.sh` **and `apfs.sh`** to an accessible external drive
> - **Do not run on a machine you are not prepared to reinstall**

> [!NOTE]
> **No “safe on any Mac” guarantee.** `optimize.sh` and `disable.sh` avoid SSV edits, but private macOS settings and service dependencies vary by build. Preview first. `disable.sh --restore` enables service overrides and unsets preference keys; it does **not** restore previously saved values. OS updates or management profiles may replace overrides.

---

## Components

### Commands you run directly

| Script | Purpose |
|--------|---------|
| [`machete.sh`](machete.sh) | Start here. Measure, preview, apply, verify and undo the dedicated server profiles. Run `./machete.sh --help` for commands. |
| [`optimize.sh`](optimize.sh) | Preview and apply preferences and system settings. Includes the 23-item minimal desktop profile, memory reports, GPU budget and diagnostic controls. Start with `./optimize.sh --list`. |
| [`disable.sh`](disable.sh) | Inspect, disable, verify or re-enable launchd jobs and related preferences. `--system-only` excludes per-user and desktop targets. |
| [`debloat.sh`](debloat.sh) | Removes system binaries, disables services and cleans user data for features defined in [`manifest.yaml`](manifest.yaml). Modifies the Sealed System Volume (SSV). |
| [`cleanup.sh`](cleanup.sh) | Refreshes Spotlight, LaunchServices, CoreSpotlight and icon caches after removal. Also runs during `debloat.sh` Phase G. |
| [`snapshots.sh`](snapshots.sh) | Inspect System-volume APFS snapshots with `sudo ./snapshots.sh list`. Running without arguments opens an interactive **deletion** menu. Deleting snapshots can remove rollback options. |
| [`restore.sh`](restore.sh) | Selects a System-volume snapshot for boot from [macOS Recovery](#recovery). Keep `apfs.sh` alongside it. Does not restore user data or preferences. |
| [`uninstall.sh`](uninstall.sh) | Discovers and removes third-party apps, packages, development tools and services. Review `sudo ./uninstall.sh --list` first: your inference runtime may be among the targets. |
| [`membench/code/build.sh`](membench/code/build.sh) | Compiles the native [benchmark suite](#membench) into `membench/code/build/`. |
| [`membench/code/run.sh`](membench/code/run.sh) | Runs the compiled benchmarks. Select a test such as `--gpu-mem` or use `--sysinfo` for hardware information only. |
| [`tests/*.sh`](tests/) | Isolated [regression tests](#verification). Run without sudo; these are not tuning commands. |

### Helper scripts loaded by the commands

**Do not run these directly.** They define functions that the parent scripts load.
Keep them beside their parent scripts, including when copying files to another Mac.

| Helper | Loaded by | What it does |
|--------|-----------|--------------|
| [`appliance-report.sh`](appliance-report.sh) | `machete.sh` | Reads running jobs and startup files, measures memory and background activity, saves a baseline and compares later samples. Optional local llama.cpp speed test. |
| [`quiet-tuning.sh`](quiet-tuning.sh) | `optimize.sh` | Controls Tailspin performance sampling and unified-log persistence. Reads native status before and after changes. See [diagnostic controls](#diagnostic-controls). |
| [`memory-tuning.sh`](memory-tuning.sh) | `optimize.sh`, `machete.sh` | Reports wired memory, compressor use, swap, pressure and process RSS via `--memory-report`. Calculates and checks the runtime GPU wired-memory ceiling for [`--llm-memory`](#llm-unified-memory-budget). |
| [`preferences-backup.sh`](preferences-backup.sh) | `optimize.sh --backup` | Exports selected user preference domains as typed plists and generates a separate `restore.sh` inside the backup directory. That script restores whole preference domains, not APFS snapshots. |
| [`apfs.sh`](apfs.sh) | `snapshots.sh`, `restore.sh` | Validates snapshot UUIDs and parses `diskutil` output. Identifies current and next-boot snapshots to protect them from deletion. |
| [`uninstall-paths.sh`](uninstall-paths.sh) | `uninstall.sh` | Checks deletion paths, handles service unloading and limits package-file removal to receipt-listed files rather than recursively deleting an installation directory. |

---

## Download and run over SSH

On the **AI Mac**, open **System Settings → General → Sharing**. Turn on **Remote Login**.
Click the information button next to it, allow only your account, and note the
`ssh` command shown there. Use a trusted network or VPN. You need a Mac administrator
account to apply changes, but not to preview them.

On **your other computer**, open Terminal (on a Mac, press Command-Space and
type `Terminal`). Enter the command you noted. This is an example; replace `alex`
and `inference-mac.local` with the details from Remote Login:

```bash
ssh alex@inference-mac.local
```

Verify the Mac's identity on first connection, then enter your Mac password.
Once connected, choose **one** download method. Paste the commands into the
same window. Always download the whole project; the scripts need each other.

**First installation, no extra tools needed:** This downloads the current version.
For a specific reviewed version, replace `refs/heads/main` with its full
[commit ID](https://github.com/rayone/machete/commits/main/).

```bash
mkdir -m 700 "$HOME/machete" && cd "$HOME/machete" &&
  curl -fL https://codeload.github.com/rayone/machete/tar.gz/refs/heads/main -o source.tar.gz &&
  tar -xzf source.tar.gz --strip-components=1 && rm source.tar.gz
```

**Alternative if Git is installed:**

```bash
git clone https://github.com/rayone/machete.git "$HOME/machete" && cd "$HOME/machete"
git rev-parse HEAD
```

If the `machete` folder already exists, don't delete it. For an existing Git
checkout, `cd ~/machete && git pull --ff-only` downloads the latest changes.
For an older archive installation, keep the old folder and download into a new
folder instead, substituting its name throughout the instructions.

Stop if the download or extraction fails. Review the code and revision before
using `sudo`. Do not pipe a remote download into a privileged shell.

```bash
# On the inference Mac: check the installation
cd "$HOME/machete" && ./machete.sh --help
```

Stay connected and [return to step 2](#2-save-your-starting-numbers-and-preview-the-changes).

Optional: for a one-off preview from **your workstation** after installation:

```bash
ssh alex@inference-mac.local 'cd "$HOME/machete" && ./machete.sh --inference-appliance --dry-run'
```

For interactive prompts or `sudo`, use an interactive SSH session and
`cd "$HOME/machete"` again after reconnecting.

## Optional appliance checks

- `./machete.sh --audit` lists memory use, running launchd jobs and locally installed startup files. It does not stop anything. A listed startup file is not proof that it is running. Review other login items under **System Settings → General → Login Items & Extensions**.
- To avoid starting the desktop on restart, turn off automatic login in **System Settings → Users & Groups** if available. Machete never forces a logout or removes WindowServer.
- `--ethernet-only` is a **check**, not a switch. Connect a wired network and turn off Wi-Fi locally first. Add this flag to preview, apply and verify to require a detected Ethernet default route and Wi-Fi off. It refuses unrecognized adapters or routes rather than disconnecting SSH.
- `--skip` accepts comma-separated registry groups or labels, for example `--skip printing,caching,entertainment`. Keep the same options for preview, apply and verification. `--verify` alone checks the standard appliance selection, not a saved custom selection.
- `--pause LABEL` optionally includes **one** locally installed system daemon in the plan. It must match a root-owned, non-group/world-writable `/Library/LaunchDaemons/LABEL.plist` and its internal label. Do not use this for remote access, security, networking, drivers or your inference engine. Leave it out if unsure. Nothing is automatically removed, and user login items are not changed.

Both profiles use `disable.sh`'s system daemon inventory, protection rules and
launchd override machinery, not its user preference actions. They exclude the
updates and management groups. The appliance adds printing, content caching and
entertainment targets. The tool installs no monitor. Root-only logs, disk override
backups and the recovery list are in `/var/db/machete-appliance/`. macOS owns
these override databases and can rewrite them. A successful write is **not** proof
of persistence. Do not mix these profiles with manual service changes before restoring.

### Optional model speed test

If you already use a **llama.cpp server** at `127.0.0.1:8080`, run the first
command before tuning and the second after rebooting and restarting the same
server with the same model and settings. Skip this test for other engines.

```bash
./machete.sh --baseline --benchmark
./machete.sh --compare --benchmark
```

This sends a fixed prompt to the local `/completion` endpoint, requests 128 tokens
and reads the server's prompt and generation rates. Higher tokens per second is
better. No models are installed. Ordinary and benchmark measurements are saved
separately in `~/.machete/`. Repeating `--baseline` replaces that starting sample.
The short activity sample counts idle wakeups for processes seen in both readings
and disk writes across available block devices. It is not a sustained benchmark.
Wired, compressed and anonymous memory figures should not be added together.

## Dedicated inference host over SSH

**Advanced alternative, not another required step.** The following instructions
use `optimize.sh` and `disable.sh` directly, not the beginner profiles or their
recovery list. Use this path if you also want to change desktop and user services.

First test SSH, recovery access and your actual inference engine with the desktop
**logged out**, not just locked. A GUI login starts per-user apps and agents;
removing app files from disk does not by itself free resident memory. Confirm
Metal acceleration, model access and restart behavior before changing services.
FileVault may require local unlock after a reboot. Keep a separate backup.

**For the broadest service reduction, configure the full profile while logged
into the desktop, then run inference over SSH after logging out.** `--system-only`
is a narrower option for hosts without a desktop session, not a more aggressive
profile. Connecting over SSH does not end an existing desktop session.

| launchd domain | What runs there | Full `--minimal-desktop` | With `--system-only` |
|---|---|---|---|
| `system` | Machine-wide daemons, such as Spotlight indexing | Included | Included |
| `user/<uid>` | Per-user background jobs that can run without a desktop | Included | Excluded |
| `gui/<uid>` | Desktop agents, such as widgets and wallpaper | Included | Excluded |

### Full desktop profile: configure once, then run logged out

1. Over SSH with the desktop logged out, capture a baseline with `./optimize.sh --memory-report` and benchmark your model.
2. Log into the desktop as the inference user. Follow the [full profile instructions](#aggressive-minimal-desktop-for-scientific-work): preview both plans, apply preferences first, then disable services **without `--system-only`**.
3. Review failures and reboot manually. Log back into the same desktop account and run `./disable.sh --minimal-desktop --verify` with the same `--skip` exceptions. Recheck SSH access before logging out.
4. **Log out of macOS**, rather than locking the screen or disconnecting Screen Sharing. Reconnect over SSH, start inference and repeat the baseline measurements.

### Alternative: configure without a desktop session

Without a graphical login, `gui/<uid>` may not exist. Use `--system-only` to
avoid targeting unavailable desktop agents. It also excludes per-user background
jobs even when their domain is available. You do not need to run this as a second
apply after the full profile.

```bash
# Baseline, then inspect the installed system targets (no sudo)
./optimize.sh --memory-report
./disable.sh --minimal-desktop --system-only --list
./disable.sh --minimal-desktop --system-only --dry-run

# Only after reviewing the plan; check failures before rebooting manually
sudo ./disable.sh --minimal-desktop --system-only --yes

# After reboot, reconnect over SSH without starting a desktop session
./disable.sh --minimal-desktop --system-only --verify
./optimize.sh --memory-report
```

`disable.sh --system-only` limits listing, preview, apply, verification and restore
to installed launch daemons and system preferences. **A passing system-only check
does not verify the full profile.** The flag does not enable SSH, log anyone out,
prevent future graphical logins, stop WindowServer or disable loginwindow.

### Verification and measurement

Both workflows target indexing, software updates, backup and Apple model services.
Use `--skip` consistently for required features.
A disabled job still registered with launchd is reported as drift even without a
PID (`disabled+loaded`): it could activate later. To reset only the system selection use
`sudo ./disable.sh --minimal-desktop --system-only --yes --restore` with the same
exceptions. This enables jobs and deletes preference keys, not a prior-state restore.

Compare settled idle and loaded runs with the **same model, quantization, context,
batch size and prompt**. Record wired and compressor-resident MiB, swapout deltas
within each boot, time to first token and tokens/s. RSS ranks processes to inspect;
it is not additive. Test the [GPU ceiling](#llm-unified-memory-budget) separately.
Neither a clean verification nor a higher ceiling proves a performance gain.

## Prerequisites

Before running any script that modifies the SSV (`debloat.sh`):

1. **Boot to Recovery** — hold power until "Loading startup options" appears → Options → Continue
2. Open **Utilities → Terminal**
3. Disable SIP:
   ```
   csrutil disable
   ```
4. Disable authenticated-root:
   ```
   csrutil authenticated-root disable
   ```
5. **Reboot** back to normal macOS
6. Run scripts from the **live system** (except `restore.sh`, which runs from Recovery)

`optimize.sh`, `disable.sh`, and `uninstall.sh` do **not** require SIP/authenticated-root to be disabled and can be run on a stock system.

---

## Quick Start

### Preview everything (no changes made)
```bash
./optimize.sh --dry-run
./disable.sh --dry-run
sudo ./debloat.sh --dry-run
```

### Debloat specific features
```bash
# Preview
sudo ./debloat.sh --dry-run --features siri,maps,news

# Apply (creates restore snapshot, confirms each feature interactively)
sudo ./debloat.sh --features siri,maps,news

# Apply all features, skip confirmation prompts
sudo ./debloat.sh --yes
```

### Apply optimizations
```bash
# List optimization keys grouped by category
./optimize.sh --list

# Preview all (no sudo needed)
./optimize.sh --dry-run

# Apply a single group interactively
sudo ./optimize.sh --group trackpad

# Apply specific items non-interactively
sudo ./optimize.sh --yes --item touchid_sudo,key_repeat_rate

# Skip personal settings
sudo ./optimize.sh --yes --skip timezone,computer_name,dock_strip,wallpaper_black
```

`--backup` writes typed snapshots of selected **user preference domains**:
`sudo ./optimize.sh --backup`. Keep its generated directory intact. Restore imports
whole captured domains, replacing later changes to them; it is not a backup of
system preferences, power settings, sysctl, PAM, hosts, or deleted data.

### Aggressive minimal desktop for scientific work

This profile targets resident/activatable Apple consumer features, not GPU allocation.
It keeps the local login/input/display stack, Finder/Dock/LaunchServices, hardware
services, and remote-access services protected. It does **not** enable SSH if it is
currently off. Intended for an unmanaged, local-account research Mac.

```bash
# Optional typed USER-preference backup; keep the generated directory intact
sudo ./optimize.sh --backup

# Inspect both plans first
./optimize.sh --minimal-desktop --list
./optimize.sh --minimal-desktop --dry-run
./disable.sh --minimal-desktop --dry-run

# Apply preferences BEFORE stopping wallpaper/widget services
sudo ./optimize.sh --minimal-desktop --yes
sudo ./disable.sh --minimal-desktop --yes

# After reviewing errors and rebooting manually:
./disable.sh --minimal-desktop --verify
```

The resource profile selects 23 items: motion/animation/transparency reduction,
static black wallpaper, no configured widgets, hidden Finder previews, local rather
than iCloud saves/navigation, no login/app window restoration, Tailspin sampling
disabled and unified-log `persist:off`. Diagnostic history is reduced; this does
not disable every OS log writer or guarantee zero writes. It excludes
container/saved-state deletion, GPU settings, larger vnode/network caches, power
policy, identity changes and security/update changes. It does not forcibly restart
the desktop; log out/in or reboot to refresh session effects. Widget layout is
cleared; wallpaper changes require GUI automation permission.
Restore diagnostic collection explicitly with `sudo tailspin enable` and
`sudo log config --mode persist:default`, or select the respective optimization
key interactively and choose its recovery/default action. Tailspin enable is
not restoration of saved prior state (this host already reported Tailspin disabled).
Preference backups do not cover these native command settings. Their reboot
persistence and actual resource effects still require verification.

The service profile selects all registry groups, including `photolibraryd`,
`photoanalysisd`, cloud photo streams, Siri/AI, media sharing, account sync, Family/
Screen Time, Safari history, wallpaper extensions and Notification Center/widget UI.
It **also disables Spotlight UI/indexing**: launch apps from Finder, Dock, or
Terminal (`open -a Terminal`), not Cmd-Space. Keep classic Spotlight services with
`--skip indexing`; in-app search, App Intents and suggestions have separate targets.
Universal Control is disabled, but local keyboard/mouse services remain protected.
Some Apple-account, Store, Core ML, translation and other feature-dependent apps
may require their services to be re-enabled. This is deliberate aggressive feature
removal, not a guarantee that every app feature keeps working.

```bash
# Examples: keep indexing; or recover one feature after finding a dependency
sudo ./disable.sh --minimal-desktop --yes --skip indexing
sudo ./disable.sh --yes --restore --item photolibraryd,photoanalysisd
sudo ./disable.sh --minimal-desktop --yes --restore --group indexing
# Reset ALL profile service overrides and preference keys (not prior saved state)
sudo ./disable.sh --minimal-desktop --yes --restore
```

`--skip` also accepts optimization keys/groups in `optimize.sh`. Its profile cannot
be combined with `--group`, `--item`, `--backup`, or GPU modes. To reset one of its
preferences, run `sudo ./optimize.sh --item KEY` and select `d=default`, or use the
typed preference backup; previous wallpaper must be selected manually after
restoring `wallpaper.agent`.

No app bundles, frameworks, kernel/boot-policy files or user documents are removed.
Launchd override files are on the Data volume: a **System-volume-only snapshot is
not a rollback for these settings**. A successful `launchctl disable` and live
read-back do **not** prove reboot persistence: most overrides disappeared in this
host's reboot test with SIP enabled. Keep a complete backup, an accessible checkout,
and an already-tested Terminal/SSH recovery path. Apple silicon recoveryOS remains
a separate boot mode; these scripts do not modify it. A SIP-refused unload or
still-running child instance is reported as incomplete, not silently successful.
Review errors and verify again after reboot using the same selection/skip flags.
Root service apply and reboot verification have now been performed: SIP blocked
most live unloads, and most new overrides were absent after reboot. **The profile
has not demonstrated sustained memory savings or production-ready persistence.**
See the [post-reboot results](disable-audit/README.md#9-post-reboot-verification).
Root preference-profile apply and full interactive-function acceptance remain
unverified.
The original selected-label database-write mechanism has now been restored,
alongside live `launchctl` operations, with backups and checked disk read-back.
Native plist and service regressions passed; the corrected root apply was blocked
by sudo authentication, so its live apply/reboot acceptance is still pending.
See [the persistence repair](disable-audit/README.md#10-persistence-regression-repair).

On macOS 27, `campo` (Siri AI) also hosts Cmd-Space and the Apps gesture.
Disabling it removes those launch interfaces; use Finder's Applications folder or
the Dock. The memory-first selection still disables it and its AI providers.
The [v0.14.1 dependency-loop finding](https://github.com/OleksandrKrupko/mac-os-debloat/releases/tag/v0.14.1)
is incorporated: stop the consumer before its providers, restore the providers
before the consumer, and defer provider live changes if the consumer cannot be
unloaded. Subset/skip selections cannot disable those providers for the next boot
without also targeting an already-disabled or selected `campo`.

#### Barebones policy: no background enforcement

No recurring monitor, boot/login enforcement agent, delayed worker or scheduled
logging is installed. `disable.sh` runs once and exits. Logs and backups are
written during the explicit apply only, not continuously.

The selected policy is to prepare for SIP disabled so native service overrides
can be tested without adding an enforcement process. **SIP is currently enabled**;
the script never changes it. Disabling SIP weakens protection against privileged
system modification. On Apple silicon, enter recoveryOS by holding the power
button at shutdown, choose Options, open Terminal, run `csrutil disable`, and
restart. Reverse with `csrutil enable` in recoveryOS.
Apply and dry-run check `csrutil status` and warn when SIP is not confirmed
disabled. This check does not change the protection policy.

After the protection change, apply the profile explicitly:

```bash
sudo /bin/bash ./optimize.sh --minimal-desktop --yes
sudo /bin/bash ./disable.sh --minimal-desktop --yes
```

Reboot and verify the same selection. Persistence and actual resource reductions
must be measured on this macOS 27 host; SIP disabled is not itself proof that all
targets remain stopped. Required kernel, login, display and hardware services
still consume resources. This does not promise literally zero OS writes.

After reboot, run `./disable.sh --minimal-desktop --verify`, then collect
`vm_stat`, `sysctl vm.swapusage`, `/usr/bin/top -l 1` and target-process RSS with
the same workload as the saved baseline. Summed RSS double-counts shared pages;
do not equate it with uniquely reclaimed RAM.

Architecture/tool evidence and primary-source links are recorded in
[the audit report](disable-audit/README.md#7-minimal-desktop-profile-architecture-evidence).


### LLM unified-memory budget

This is a ceiling experiment, **not** a way to turn OS memory into VRAM. Apple
Silicon shares RAM between CPU, GPU, kernel and display. Apple documents that
[wired system memory must remain resident](https://support.apple.com/en-us/guide/activity-monitor/actmntr1004/mac);
compression and swap reclaim eligible memory, not arbitrary kernel/GPU pages.
Leaving only 2 GiB for the OS is not a reliable login/app-launch operating budget.

```bash
./optimize.sh --memory-report
./optimize.sh --llm-memory --dry-run
sudo ./optimize.sh --llm-memory --yes
# More aggressive experiment: preview before applying, not a safety guarantee
./optimize.sh --llm-memory --gpu-headroom-gib 4 --dry-run
```

For a machine with 96 GiB of physical memory:

| Headroom outside the GPU ceiling | Nominal GPU ceiling |
|---|---|
| 6 GiB (default) | 90 GiB |
| 4 GiB (explicit, higher risk) | 92 GiB |
| 2 GiB | Rejected by this tool's conservative policy |

The minimum is a policy guard, not an Apple guarantee. Headroom is **not reserved**
for the OS, and the ceiling does not guarantee allocatable model memory. Weights,
KV cache, inference scratch buffers, other GPU clients and macOS must all fit.
The script detects installed RAM rather than assuming 96 GiB.

`--llm-memory` selects only `iogpu_wired_limit`: no login/remote-access services,
app deletions, preference flushing, swap/compressor changes, kernel patches, SIP,
or Recovery changes. GPU tuning is excluded from an unfiltered apply and requires
this flag, `--group memory`, or `--item iogpu_wired_limit`. Avoid applying all
optimizations for this goal: larger vnode/network caches are not memory savings.

The driver interface is OS-private, although
[MLX documents its use](https://ml-explore.github.io/mlx/build/html/python/_autosummary/mlx.core.set_wired_limit.html).
Unsupported systems and failed/read-back-mismatched writes report failure.
Before a write, the log prints the previous value and an exact rollback command.
`sudo sysctl -w iogpu.wired_limit_mb=0` requests the driver-selected default, **not**
an unlimited budget. No GPU setting is added to `/etc/sysctl.conf`; previous boot
customizations can still reapply values and must be handled separately.

Inference-engine controls matter more than forcing OS paging. In MLX, a smaller
[allocator cache limit](https://ml-explore.github.io/mlx/build/html/python/_autosummary/mlx.core.set_cache_limit.html)
can reduce retained free buffers; `mx.set_cache_limit(0)` disables that cache,
not live tensor memory, and may cost allocation throughput. Configure this inside
the inference process, not a separate Python invocation. MLX's process-local wired
limit is separate from the system ceiling. Reduce model precision/context/KV-cache
size as supported by the inference engine before exhausting OS headroom.

Compare memory pressure, swap-counter deltas and tokens/sec under the intended
model/context load. Stop or unload the model if the UI/SSH becomes unresponsive;
do not deliberately generate system memory pressure or run `purge` loops.
The report is observational and cannot certify stability. Root writes and
near-capacity inference still require validation on a non-production machine.


### Disable non-essential services
```bash
# List all services with group
./disable.sh --list

# Preview all (no sudo needed)
./disable.sh --dry-run

# Disable default items only (protected services are refused)
sudo ./disable.sh --yes

# Disable a specific group
sudo ./disable.sh --yes --group telemetry

# Also include the opt-in aggressive group (may affect dependent features)
sudo ./disable.sh --yes --aggressive

# Check later (e.g. after an OS update) that disables still hold; no sudo needed
./disable.sh --verify

# Reset all registry service overrides, including aggressive; unset preference keys
sudo ./disable.sh --yes --restore

# Restore a specific group
sudo ./disable.sh --yes --restore --group siri
```

`--verify` exits 1 for enabled services, disabled jobs still loaded (even idle),
unqueryable state, or preference mismatches. SIP-denied `bootout` is incomplete,
not a successful stop: reboot and verify again. Absent and protected items are
reported separately, not counted as successfully disabled. Reuse the same
selection flags used for apply; include `--aggressive` when checking that group.

Apply logs use private, uniquely named `/var/log/machete-<script>.*` files.
Read-only list/preview/verify modes do not create logs. Run from a trusted checkout;
scripts executed as root and their manifest/helper files must not be writable by
untrusted users.

### Post-debloat cleanup
Runs automatically as Phase G of `debloat.sh`. Can also be run standalone:
```bash
sudo ./cleanup.sh --features siri,maps,news
```

---

## Customization

`optimize.sh` contains a **USER CONFIGURATION** block near the top of the file with variables for personal preferences. Edit these before running:

```bash
MACHETE_TIMEZONE="Australia/Perth"    # e.g. "America/New_York", "Europe/London"
MACHETE_COMPUTER_NAME="M5"            # ComputerName, LocalHostName, HostName
MACHETE_DOCK_APPS=(                   # Apps to pin in the Dock (applied by dock_strip)
    "/System/Applications/Utilities/Terminal.app"
    "/System/Applications/System Settings.app"
)
```

To skip these entirely:
```bash
sudo ./optimize.sh --skip timezone,computer_name,dock_strip
```

---

## Debloatable Features

List all features defined in `manifest.yaml`:
```bash
sudo ./debloat.sh --list
```

Each feature entry in the manifest contains:
- **SSV paths** — binaries and frameworks to delete from the sealed volume
- **Agents** — LaunchAgent labels to disable via `launchctl`
- **Daemons** — LaunchDaemon labels to disable via `launchctl`
- **PluginKit** — extension bundle IDs to suppress via `pluginkit -e ignore`
- **User data** — containers, group containers, preferences, caches to remove

Features include: `siri`, `maps`, `news`, `stocks`, `weather`, `translate`, `freeform`, `shortcuts`, `screen_time`, `icloud`, `facetime`, `messages_continuation`, `spotlight_suggestions`, `memoji_avatars`, `game_center`, `podcasts`, `music`, `tv_streaming`, `apple_arcade`, `notes_collaboration`, `reminders`, `calendar`, `contacts`, `photos_sharing`, `home`, `wallet`, `apple_pay`, `health`, `fitness`, `screen_saver`, `dictation`, `continuity_camera`, `handoff`, `follow_up`, `misc_daemons`, and more.

> [!CAUTION]
> Removing the wrong feature can break core macOS functionality.
> Always run with `--dry-run` first and review the output carefully.
> The `--verify` flag runs a read-only dependency audit using `otool -L`, `kextstat`, `plutil`, and `pluginkit` before any changes.

---

## Optimizations

Run `./optimize.sh --list` for the full annotated list. Groups:

| Group | Items | Examples |
|-------|-------|---------|
| `input` | 6 | Key repeat fastest, press-and-hold off, Touch ID sudo, sudo timeout |
| `trackpad` | 9 | Max speed, tap-to-click, tap-to-drag, natural scroll off |
| `spotlight` | 6 | Local app/file categories, external-volume indexing, suggestions preferences |
| `animations` | 8 | Window/scroll/motion effects, reduced transparency, menu-bar blur preference |
| `dock` | 12 | Auto-hide instant, no bounce, minimize into icon, hot corners off |
| `finder` | 28 | Hidden files, path bar, list view, no iCloud, DS_Store cleanup |
| `ui` | 20 | Night Shift 24/7, no widgets, disable login reopen, widget cleanup, ISO 8601 clock, black wallpaper |
| `power` | 13 | AC/battery sleep timers, Power Nap off, clamshell mode, hibernate mode |
| `network` | 6 | Socket/TCP buffers, vnode cache, CPU/network sysctl file, DNS flush |
| `memory` | 1 | Explicit-only runtime GPU wired ceiling; configurable headroom |
| `diagnostics` | 2 | Tailspin sampling and unified-log persistence; included in `--minimal-desktop` |
| `updates` | 3 | Apple SU off, AirDrop off, Handoff off |
| `security` | 7 | ALF firewall, retained SSH state, enabled Gatekeeper, mDNS discovery, telemetry hosts |

### Diagnostic controls

`optimize.sh` loads `quiet-tuning.sh` for two independent settings:

- `tailspin_disable` disables Tailspin performance sampling, reducing the diagnostic data available to investigate hangs.
- `unified_log_persistence` requests `persist:off` to reduce unified-log writes to disk. It does not stop all logging or guarantee fewer writes from other services.

Both are included in `--minimal-desktop` but excluded from an unfiltered
`optimize.sh --yes`. To inspect them or keep diagnostics while tuning the desktop:

```bash
./optimize.sh --group diagnostics --dry-run
./optimize.sh --minimal-desktop --skip diagnostics --dry-run
```

To change just one setting, run `sudo ./optimize.sh --item tailspin_disable` or
`sudo ./optimize.sh --item unified_log_persistence` and choose `o` to apply or
`d` to enable Tailspin or reset log persistence to its default, respectively.
These actions do not recover the previous state. `--backup` does not cover them.
Skipping this group does not exclude separate launchd jobs in `disable.sh`.

---

## Service Disables

Run `./disable.sh --list` for the full annotated list. Groups:

| Group | Items | What is disabled |
|-------|-------|-----------------|
| `telemetry` | 50 | Analytics, Biome, diagnostics, crash reporting, cloud telemetry, periodic stats reporters, MetricKit, spindump, tailspin, Spotlight knowledge graph |
| `siri` | 19 | Siri daemon stack, NLP, knowledge graph, TTS, suggestions, routine learning, Shortcuts, voice banking |
| `icloud` | 12 | iCloud Drive, Photos, CloudKit, push notifications, Keychain sync, background assets |
| `media` | 21 | iTunes Cloud, AirPlay, Continuity Camera, Music agents, Handoff prefs, Shazam, News, Sports, TV, Books |
| `apple_intel` | 24 | Generative AI, Private Cloud Compute, model catalog, intelligence context, text/visual understanding, ML suggestions, Spotlight web suggestions |
| `appstore` | 10 | Ad targeting, engagement tracking, A/B trials, commerce, promoted content, App Store auto-update |
| `mail` | 16 | Mail, Calendar, Contacts, Reminders, iMessage, FaceTime, Exchange, Safari bookmark sync, Voice Memos |
| `social` | 19 | Maps sync, Weather, Stocks, HomeKit, Find My, photo/media analysis, Screen Time, Wallet |
| `autolaunch` | 3 | Tips daemon, app pre-warming (warmd), speculative app launches |
| `gaming` | 4 | Game Mode policy, Game Center, game saves |
| `mdm` | 5 | Managed Settings, app distribution, Classroom student daemon, Lockdown Mode daemon |
| `updates` | 9 | Software Update auto-check/download, asset subscriptions, timezone updates, fraud defense |
| `desktop` | 64 | Opt-in consumer services including Safari, account/DRM, thumbnails, automatic app restoration, Time Machine and diagnostics; included by `--minimal-desktop` |
| `indexing` | 16 | Minimal-desktop-only Spotlight/indexing jobs, including bulk import |
| `aggressive` | 16 | Opt-in (`--aggressive`): mobileasset, corespotlight donations, App Intents, ML runtime, accounts, Duet. May affect dependent features; Platform SSO is excluded |

---

## Recovery

If the system fails to boot after debloating, use `restore.sh` from Recovery Terminal:

```bash
# In Recovery Terminal (hold power → Options → Recovery → Utilities → Terminal)
chmod +x /Volumes/<your-drive>/Machete/restore.sh
/Volumes/<your-drive>/Machete/restore.sh
```

Keep `apfs.sh` beside `restore.sh` (or copy the entire checkout). Restore refuses
multiple System-volume candidates rather than guessing, checks that the target
is not the live root, and only blesses a UUID confirmed on that volume. Recovery
mount/bless and a subsequent boot must still be tested on a disposable Mac.

Manual recovery (if the script is unavailable):
```bash
# 1. Mount Preboot (required by bless)
mount_apfs -o nobrowse /dev/diskXsY /System/Volumes/Preboot

# 2. Mount System volume
mount_apfs -o nobrowse /dev/diskAsB /System/Volumes/Update/mnt1

# 3. Set boot snapshot (UUID from debloat.sh output or RESTORE-CMD.txt)
bless --mount /System/Volumes/Update/mnt1 --setBoot --snapshot <UUID>

reboot
```

The restore snapshot UUID is also written to `debloat-<timestamp>-RESTORE-CMD.txt` alongside the log file.

---

## Membench

A benchmark suite for Apple Silicon to measure the impact of debloating on available memory and performance.

```bash
cd membench/code

# Build (requires Xcode Command Line Tools)
./build.sh

# Run all benchmarks
./run.sh
```

Benchmarks: memory bandwidth (sequential read/write), CPU compute (FLOPS), cache hierarchy (L1/L2/L3/RAM latency), inter-core latency, storage throughput, GPU memory bandwidth (Metal).

---

## Architecture

### debloat.sh phases

| Phase | Name | Description |
|-------|------|-------------|
| A | Pre-mount | Parse manifest, resolve device nodes, build SSV deletion list, create restore snapshot |
| B | SSV mount | **< 60s window** — mount SSV R/W, `rm -rf` all paths, patch plists, `bless --create-snapshot` |
| C | Post-mount | Verify new boot snapshot, clean stale bless snapshots |
| D | Live | `launchctl disable` all feature agents and daemons, bootout running instances |
| E | PluginKit | `pluginkit -e ignore` all feature extension bundle IDs |
| F | User data | Remove per-user containers, group containers, preferences, caches |
| G | Cleanup | Invoke `cleanup.sh` for Spotlight, LaunchServices, icon cache |

### manifest.yaml structure

```yaml
feature_name:
  description: Human-readable description
  apps: []          # /Applications/*.app paths
  helpers: []       # Helper/XPC app paths within frameworks
  frameworks: []    # System/Library/Frameworks and PrivateFrameworks
  appex: []         # Extension bundle names
  agents: []        # LaunchAgent labels (without com.apple. prefix)
  daemons: []       # LaunchDaemon labels
  pluginkit: []     # Extension bundle IDs for pluginkit suppress
  user_containers: []
  user_group_containers: []
  user_prefs: []
  user_caches: []
```

## Verification

Run isolated regression scenarios without sudo or live setting changes:

```bash
for test in tests/*.sh; do /bin/bash "$test" || exit; done
shellcheck -x --source-path=SCRIPTDIR -S warning *.sh tests/*.sh membench/code/*.sh
```

These cover system-only selection, loaded-but-idle jobs, VM page sizes,
failed service operations, strict verification, LoginWindow arrays,
typed preference backups and shell-injection isolation, snapshot protection,
receipt deletion boundaries, and debloat read-only routing. They do not certify
SSV modification, Recovery restoration, hardware, remote access, or reboot
persistence. Validate those end to end on a backed-up, non-production Mac before
deployment; an SSV snapshot does not roll back deleted user data.


---

## License

[MIT](LICENSE)
