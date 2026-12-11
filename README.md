# Lightscale Connector

## Disclaimer

Lightscale Connector is an independent, unofficial bridge between [Lightscale](https://github.com/MaximKotliar/lightscale) and [NotProton](https://github.com/NotProtonNot/NotProton). It is a temporary workaround while neither project offers an official way to use them together. If either project releases an official integration, use that instead.

Lightscale Connector opts one Steam game into Lightscale’s frame-generation hook when it runs through NotProton. It creates a NotProton plugin descriptor and can optionally add hook and tuning settings to that game’s Steam launch options. It does not include Lossless Scaling, start Steam or the game, or install a proxy DLL. Compatibility and successful frame generation are not guaranteed. Use only with offline games without anti-cheat.

## Quick start

On an Apple silicon Mac with macOS 15 or later and Xcode 16 or later (or matching Apple Command Line Tools), build and open the app:

```sh
./build-app.sh
open 'dist/Lightscale Connector.app'
```

The app is ad-hoc signed and is not installed in `/Applications`.

Install Rosetta and a supported CrossOver runner through **NotProton v1.3.0**. The Connector requires the stock v1.3.0 launch script, runner, and plugin host in their standard user paths; FEX, modified scripts, and other NotProton versions are unsupported. Install Lightscale at `/Applications/Lightscale.app`, or deliberately choose a trusted alternate payload. For frame generation, import your licensed `Lossless.dll` into Lightscale first; the Connector expects its copy at `~/Library/Application Support/Lightscale/lossless/`. In Steam’s per-game Compatibility settings, choose a Rosetta NotProton tool and D3DMetal in NotProton’s graphics settings. The Connector cannot verify these per-game choices, so confirm them when prompted.

## Connect and verify a game

Click **Choose Game EXE…** and select the game’s actual rendering `.exe`, not its publisher launcher. The Connector checks that it is a 64-bit x86-64 Windows executable and locates the Steam app manifest for its install, including on external libraries. If several manifests match, select the right app; you can also select its `appmanifest_<AppID>.acf` directly. The executable must still be inside the install described by that manifest. An App ID alone is insufficient.

Choose **New Config…**, review the selected source and effective hook folder, file, and process name, then confirm compatibility settings and click **Create Config**. This creates `~/Library/Application Support/notproton/plugins/lightscale-connector-<AppID>.conf` without overwriting another file. Creating a descriptor does not activate it: opt in through the matching Steam launch option, or use a NotProton switch instead. Do not enable both. Do not install a second proxy in the game.

After copying or applying the launch options below, start the game from Steam. In the game library’s `steamapps/compatdata/<AppID>/notproton-run.log`, check for the Connector plugin’s DLL and exact EXE. This means NotProton configured the load, not that loading succeeded. Check a fresh `~/Library/Logs/Lightscale.log` for `lsfghook loaded` and `frame generation ready`, plus generated-frame stats from that session. Check the HUD or motion in gameplay too. Lightscale profile or environment settings can disable frame generation; a cap near half the display refresh may help verify it.

## Review, paste, apply, and rollback

**Before** is the selected account and game’s last-saved `LaunchOptions` value, not unsaved text in Steam. If multiple accounts exist, choose by SteamID and `userdata` folder.

**After** updates the inline NotProton switch and known Lightscale entries in `WINEDLLPATH`, preserving unrelated settings and arguments. The merge requires one unquoted `%command%` or inserts it before arguments-only text. Existing `LSFG_…` values stay unless explicitly overridden. **Use Lightscale setting** does not undo an override already saved in Steam.

If the Connector cannot safely merge the command, edit it manually in Steam.

To paste manually, choose **Copy Merged**. In Steam → Properties → General → Launch Options, compare the live field with **Before** and paste **After** only if they match exactly. If they differ, do not paste; reload the preview and review again.

For offline Apply, close the game and choose **Steam → Quit Steam**. **Reload Preview** reads last-saved settings but does not quit Steam. Review the final text, choose **Apply to Steam…**, confirm, and keep Steam closed until it finishes. The Connector does not quit or kill processes. It checks Steam processes and saved account/settings against the preview, backs up `localconfig.vdf`, atomically updates only the selected app’s launch-options entry, and reads it back. The narrow exception is Valve’s verified native `ipcserver` running as your user under launchd (parent PID 1) at `~/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/ipcserver`. Other Steam processes, an unverified helper, or unverifiable settings block Apply. There is no Steam-coordinated lock: reopening Steam during Apply can still race and overwrite the edit.

Keep the backup path if you may roll back. If readback fails, the Connector reports the backup path and does not overwrite uncertain state. Restore only that app’s original launch options in Steam; do not replace the whole file with an old backup, which could discard unrelated settings saved since then.

## Launch overrides

Overrides are optional. **Use Lightscale setting** adds no assignment and leaves existing profile and environment settings alone. Explicit values set hook environment options for frame generation, frame rate limit, mode, upscaler replacement, display scaling, HUD, and advanced motion, pacing, NSS quality, sharpness, or HUD size settings. The hook gives explicit environment values precedence over Lightscale’s global, per-EXE, and game-folder profiles, including live profile changes. The Connector does not read or edit those profiles; overrides are not saved by the Connector and reset when you select another game. Changing a value updates the preview; it does not write to Steam.

NSS requires installed NSS assets and is subject to Arm’s license and acceptable-use terms in Lightscale Help. Several scaling modes require Lossless Scaling assets. File checks do not establish per-game support or verify payload behavior. The frame rate limit uses `LSFG_FPS_CAP` with Off, Auto, or a listed FPS value. It was verified in the Lightscale v0.25 hook; older or alternate payloads may not honor it.

## Payload sources and trust

The default source is `/Applications/Lightscale.app/Contents/Resources/Hook` (confirmed for v0.25). A missing or invalid installed app is an error, not a reason for silent fallback. Other choices include Lightscale’s shared payload at `~/Library/Application Support/Lightscale/wine/x86_64-windows/`, a trusted local build, or a complete hook folder. Keep the DLL, native hook, bridges, and companion assets together from one build. Basic file checks do not prove ABI compatibility, trust, or game support. A local build can be copied to a stable versioned location and selected with **Choose Local Source…**; the Connector uses selected files in place, so do not move or replace a copy referenced by a config.

You can optionally fetch and build a public GitHub branch. This runs upstream code with your permissions, not in a sandbox. Prerequisites are an Apple silicon Mac, full Xcode 16 or later, Swift 6, the Xcode Metal toolchain (`xcrun --find metal`), Python 3, and Homebrew `llvm` and `lld@21` at the script’s default `/opt/homebrew/opt/` paths. The Connector does not install prerequisites or change developer settings. Local `Lossless.dll`, `spirv-cross`, and GPTK can provide optional assets.

Enter a public `owner/repo` and simple branch name, then choose **Fetch Branch**. URLs, private repositories, tags, and raw commits are unsupported. Fetch shows the full commit without checking out files or running repository code. Review the commit and source before **Review and Build…** and **Build This Commit**. Build uses the displayed commit detached, then runs upstream build code. Pinning prevents branch movement but does not establish safety or reproducibility: scripts, dependencies, and tools may read local files, write outside staging, fetch dependencies, or use caches.

A successful build selects a separate copy under `~/Library/Application Support/Lightscale Connector/Builds/`. It does not overwrite prior builds, change Steam, or create a config. Failed operations leave the selected source unchanged.

## Existing configs and removal

Choose an existing descriptor under **Matching configs** instead of creating one. **Previewing** shows your selection, not what’s active. **Last saved by Steam** names a descriptor only if its switch and hook directory match unambiguously. Overrides require an unchanged Connector config that matches the selected source.

To remove an existing descriptor, close the game, right-click its row or open **More** in its preview, choose **Move to Trash…**, and confirm the exact path. The Connector rechecks file identity and contents and refuses if they changed. It will not trash a descriptor containing multiple plugin entries or hard links. This leaves payloads, game files, and Steam settings alone; remove or restore old launch assignments and disable any matching NotProton switch separately.

**Undo or switch sources** is different: **Remove Config…** removes only an unchanged Connector-owned config. Close the game, restore the saved Steam launch options or remove only the Connector switch, Lightscale path, and overrides you added; restore any previous value you replaced. Turn off a NotProton switch before removing the config. Use **Advanced → Undo or switch sources** for the selected app, or **Help and Maintenance…** from the app menu without a game selected. Modified, replaced, or unmarked files need manual review. The Connector leaves NotProton’s `plugins` directory in place if it created it.

To change a Connector config’s source, remove the unchanged owned config, select the new source, and create a replacement. Reload and review launch options before applying. Existing tuning remains unless explicitly changed. The Connector never overwrites a descriptor; if it conflicts with the selected source or game, launch text is withheld until the conflict is resolved.

## Support and reporting

Support is best effort. For non-security problems, use the repository’s issue tracker if available and include the Connector revision, macOS, Lightscale, and NotProton versions, plus steps to reproduce. Do not post raw VDF files, Steam account IDs, or private logs; share only details you have reviewed and redacted.

A private vulnerability reporting route must be configured before publication. Do not disclose vulnerabilities in public issues.

## Offline checks

Fixtures use temporary files and simulated Steam processes. They do not require Steam or a game.

```sh
xcrun swift test
./build-app.sh
codesign --verify --strict 'dist/Lightscale Connector.app'
```
