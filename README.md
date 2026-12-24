# Cafe

Cafe is a macOS 13+ menu bar utility. Opening the app starts a 30-minute session. Open the cup menu to check the end time, restart the timer for 30 minutes or 1, 2 or 5 hours, or stop. When off, choose Keep Awake Indefinitely to start without a timer.

Cafe uses the macOS `caffeinate` tool to keep your Mac awake while the lid is open. Ordinary sessions need no administrator permission and leave your system sleep settings alone. You can decline notifications and still use Cafe.

## Closed-lid mode

During a session, choose **Allow Closed Lid for This Session…** from the cup menu. Read the warning and approve the macOS administrator prompt if you want to continue. Cafe never sees or saves your password. If you cancel, the ordinary timer keeps running. Wait for **Lid can be closed** before closing your Mac.

This option disables sleep system-wide. A closed Mac can get hot and drain its battery. Keep it ventilated and out of bags. Changing the timer keeps your choice for the current session. To turn this mode off without ending the timer, choose **Stop Allowing Closed Lid**.

The helper tries to restore sleep when you stop, the timer expires, or Cafe exits, including after a crash. If both Cafe and the helper stop unexpectedly or power is lost, reopen Cafe. If you see a warning, choose **Restore Normal Sleep…** and approve the prompt. The setting can remain disabled until recovery succeeds.

Cafe leaves a pre-existing disabled sleep setting alone. Avoid running multiple utilities that change the same setting during a session, since Cafe cannot distinguish their changes from its own.

If you open two copies of Cafe 1.3 under the same macOS account, both can run timers. Only the first manages closed-lid mode. After it quits, open the other copy’s menu to check for any unfinished recovery.

## Install a test build

Stop your session and quit the previous version before replacing it. If you used closed-lid mode, check that sleep was restored first. You can check the `SleepDisabled` line in `pmset -g` in Terminal. A value of `0` means sleep is enabled.

Open `Cafe-1.3-Compact.dmg`. In the **Install Cafe** window, drag Cafe onto Applications, then eject the image. Open Cafe from Applications and look for the cup in the menu bar. There is no Dock icon.

Test builds use an ad hoc signature and have no Apple notarization. macOS may block a downloaded copy on first launch. If you trust the source and have verified the download, follow [Apple’s instructions for opening an unverified app](https://support.apple.com/en-us/102445). Managed Macs may restrict this option.

## Build and test

On a Mac with the Xcode Command Line Tools installed, run these commands from the project folder as needed.

| Command | Result |
| --- | --- |
| `./build.sh` | Builds and verifies `Cafe.app` for Apple Silicon and Intel Macs running macOS 13 or later. |
| `./package-dmg.sh` | Rebuilds Cafe, creates `dist/Cafe-<version>-Compact.dmg`, and verifies the image, Finder layout, background, app signature and Applications shortcut. |
| `bash test.sh` | Runs the session tests in a macOS desktop session with simulated power settings. |

Packaging needs Python 3 and internet access on the first run to download two pinned packages into the project’s `.dmg-tools/` environment. People installing Cafe from the DMG need neither Python nor these packages.

Neither build command installs or launches Cafe. The default bundle identifier is `io.github.yc-codes.Cafe`. Set `BUNDLE_ID` to override it. macOS treats a changed identifier as a separate app and may ask for notification permission again.

## Before sharing a build

- Test the downloaded disk image on Apple Silicon and Intel Macs. Check first launch, notifications, the timer and Quit from a standard user account.
- On a test Mac with sleep enabled, cancel the administrator prompt and confirm the timer continues without changing `SleepDisabled`.
- Approve a short closed-lid session while the Mac is attended. Check that it stays awake with the lid closed and that `SleepDisabled` returns to `0` after Stop, timer expiry and Quit in separate runs. Verify normal sleep before putting the Mac away.

Based on CaffeineOSS. The original documentation is in [UPSTREAM.md](UPSTREAM.md).
