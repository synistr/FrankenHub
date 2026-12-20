<p align="center">
  <img src="assets/frankenhub.png" width="160" height="160" alt="FrankenHub mascot with a green face and a purple roof">
</p>

<h1 align="center">FrankenHub</h1>

Use a spare jailbroken iPhone or iPad as an Apple Home hub. The goal is to control accessories from the Home app over cellular data, without opening a router port or connecting the controlling phone to a VPN.

**Experimental alpha.** An earlier build controlled lights over cellular using one arm64e iPhone on iOS 17.4.1 with a rootless jailbreak. These packages have passed build and archive checks only. The Settings pane, removal workflow, rootful layout, iPads and other OS versions still need device tests. An OS update can break the tweak.

## Before you enable it

- Use a device you trust with the home owner's Apple Account and Home data. Leave it on power and connected to the home network. After a full restart, restore the jailbreak and tweak loading before relying on remote control.
- **Enabling can modify multiple homes.** FrankenHub looks for homes you own with no other detected hub. There is no home picker. It writes linked hub and Apple TV records to Home data synced through iCloud. Other members can see the chosen name. An Apple TV setup prompt or tile may appear.
- Apple's private interfaces can change. A failed write or cleanup may leave an unresponsive hub in Home. Try a test home first. Avoid using this for critical automations. Keep another way to operate the accessories.
- Use only one hub tweak on a device. Other tweaks for the same device may use the same record identifiers.

## Install and check

The packages target iOS or iPadOS 16.2 and later. This number is a **build target**, not a list of working versions. You need PreferenceLoader and a jailbreak that loads tweaks into the Home service (`homed`). Choose the package suffix for your jailbreak layout. Both builds contain arm64 and arm64e code.

| Jailbreak layout | Package suffix | Settings directory |
| --- | --- | --- |
| Rootless | `_iphoneos-arm64.deb` | `/var/jb/etc/frankenhub` |
| Rootful | `_iphoneos-arm.deb` | `/etc/frankenhub` |

1. On the spare device, sign in as the owner. Open Home and verify that the accessories respond locally.
2. Install the matching package with your package manager and reopen Settings. **FrankenHub starts off.**
3. Open **Settings → FrankenHub**. Tap the displayed name to change it if desired. Turn on **Enabled** and review the confirmation. The default name is FrankenHub.
4. Restart `homed` after saving, then open Home. Settings changes take effect at the next service launch. The package does not restart the service for you.
5. On another device, check **Home → Home Settings → Home Hubs & Bridges**. If prompted to add yourself to the Apple TV, decline. Once the hub shows as connected, turn off Wi-Fi and any VPN on that second device, switch a light, and verify that it physically responds.

On a setup with a root shell and the foreground launchd domain, restart the service with

```sh
killall homed
launchctl kickstart user/foreground/com.apple.homed
```

If that domain is unavailable, use your jailbreak's userspace restart and verify that tweak loading is active.

## Disable or uninstall

**Turning off Enabled stops the tweak on the next service launch. The iCloud entry remains.** To remove it, do the following while the device is still signed in and the package is installed.

1. Choose **Settings → FrankenHub → Remove Hub from Home** and confirm. This selects cleanup for this device across the homes you own, including homes that now have another hub.
2. Restart `homed`, open Home and allow time for iCloud to sync. Check each affected home from a second device. The removal button requests cleanup and cannot verify that iCloud accepted it.
3. Only after the entry disappears, tap **Finish Removal**. Uninstall the package and restart `homed`. Uninstalling alone removes local settings and cannot clean up the cloud records.

If Home keeps crashing, create an empty file named `disable` in the settings directory above and restart the service. This skips all FrankenHub changes, including cleanup. Remove the file before retrying cleanup. If you already uninstalled, reinstall on the same device and account to try removal again.

## Implementation and privacy

The [tweak](src/FrankenHub.m) loads only in `homed`. It changes local hub capability reports and presents an Apple TV when constructing hub capabilities. Apple's Home service handles communication. The [home selection rules](src/Policy.h) skip non-owner homes and avoid adding a hub when another one is detected. Cleanup matches the resident and accessory IDs derived from the home and this device. It cannot distinguish records written by another tweak with those same IDs.

The [Settings pane](prefs/Controller.m) saves only `Mode` and `HubName` in `Settings.plist`. Missing or unknown modes default to off. Diagnostic messages use the system log and omit home names, device names, record IDs and exception details. The project includes no analytics. Keep Home databases, account details, unredacted logs and screenshots of your home out of issue reports.

## Build on Linux

Use Bash, a host C compiler, Python 3, GNU core utilities, dpkg-deb, and Theos with its Linux iPhone toolchain, vendor headers and an SDK containing the private Preferences framework. The [build script](build.sh) defaults to Theos under `$HOME/theos` and the iPhoneOS 26.5 SDK. Set `THEOS`, `SDKROOT`, `THEOS_BIN` or `CLANG` to override those paths.

```sh
./build.sh
```

The script runs the [home selection tests](tests/policy.c), compiles both layouts and [checks the packages](tests/packages.py). It puts the two Debian packages in `build/`. No phone or Apple Account is required to build. Test enablement, renaming, remote control and full removal on a spare device before using a new build in a real home.

## Credits

FrankenHub is an iOS port of [HomeRoost](https://github.com/phuanh004/homeroost) by Anh Pham. See the [Apache 2.0 license](LICENSE) and [attribution and changes](NOTICE). This is an independent project with no affiliation with Apple.
