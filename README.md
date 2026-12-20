<p align="center">
  <img src="assets/frankenhub.png" width="160" height="160" alt="FrankenHub mascot with a green face and a purple roof">
</p>

<h1 align="center">FrankenHub</h1>

<p align="center">
  <strong><a href="https://synistr.github.io/FrankenHub/">Add to Sileo</a></strong>
  &nbsp; · &nbsp;
  <a href="https://github.com/synistr/FrankenHub/releases">Download packages</a>
</p>

Got a spare jailbroken iPhone or iPad lying around? FrankenHub turns it into an Apple Home hub, so you can control your accessories from the Home app over cellular. No port forwarding, no VPN.

> **This is an early alpha.** Tested on an iPhone XS running iOS 17.4.1 with a rootless jailbreak.

## Before you turn it on

- **It touches every home you own that doesn't already have a hub.** There's no picker. It adds hub and Apple TV records that sync through iCloud, so everyone in those homes sees the hub's name, and you might get an Apple TV setup prompt or tile.
- **The device stays signed in to the owner's Apple Account**, so use one you trust. Keep it plugged in and on your home network. If it reboots, re-jailbreak it before counting on remote access.
- **One hub tweak per device.** Others may use the same record IDs and clash.

## Install

You'll need iOS or iPadOS 16.2+ (that's the build target, not a guarantee it works there), PreferenceLoader, and a jailbreak that loads tweaks into `homed`. Both packages include arm64 and arm64e.

**[Add FrankenHub to Sileo](https://synistr.github.io/FrankenHub/)** on the spare device, or paste `https://synistr.github.io/FrankenHub/` into **Sileo → Sources → +**. Confirm the source and search for **FrankenHub**. Sileo picks the package for your jailbreak and shows updates, including prereleases.

For a manual install, download the matching package from [Releases](https://github.com/synistr/FrankenHub/releases), then open **Files → Share → Sileo**.

| Jailbreak | Package | Settings folder |
| --- | --- | --- |
| Rootless | `_iphoneos-arm64.deb` | `/var/jb/etc/frankenhub` |
| Rootful | `_iphoneos-arm.deb` | `/etc/frankenhub` |

1. Sign in on the spare device as the home owner and make sure your accessories work in Home locally.
2. Tap **Get → Queue → Confirm** in Sileo and reopen Settings. FrankenHub starts **off**.
3. In **Settings → FrankenHub**, rename the hub if you like (it's "FrankenHub" by default) and turn on **Enabled**.
4. Restart `homed`. Changes only kick in when it starts, and the package won't restart it for you.
5. On another device, check **Home → Home Settings → Home Hubs & Bridges**. If it asks you to add yourself to the Apple TV, say no. Once the hub shows as connected, turn off Wi-Fi and VPN, flip a light, and make sure it actually changes.

To restart `homed` from a root shell:

```sh
killall homed
launchctl kickstart user/foreground/com.apple.homed
```

If the foreground launchd domain isn't available, do a userspace reboot from your jailbreak and make sure tweaks are loading again.

## Removing it

Turning off **Enabled** only stops the tweak, and uninstalling only deletes local settings. Either way, the hub stays in iCloud. To actually get rid of it, keep the device signed in and the package installed, then:

1. Tap **Settings → FrankenHub → Remove Hub from Home**. This queues removal of this device's hub from all your homes, even ones that have another hub now.
2. Restart `homed` and give iCloud time to sync. Check from another device that the hub is gone from each home, since the button can't tell whether iCloud accepted the change.
3. Once it's gone, tap **Finish Removal**, uninstall, and restart `homed`.

If Home keeps crashing, drop an empty file named `disable` in the settings folder and restart `homed`. FrankenHub will sit everything out, cleanup included, so delete the file before trying removal again. Already uninstalled? Reinstall on the same device and account and start over.

## Under the hood

The [tweak](src/FrankenHub.m) only loads in `homed`. It adjusts the hub capabilities the device reports and presents an Apple TV while they're built, and Apple's Home service does the actual talking. The [selection rules](src/Policy.h) skip homes you don't own and homes that already have a hub. Cleanup matches records by IDs derived from the home and the device, so it can't tell its own records apart from another tweak using the same IDs.

The [Settings pane](prefs/Controller.m) saves only `Mode` and `HubName` to `Settings.plist`, and anything missing or unrecognized means off. Logs leave out home names, device names, record IDs and exception details, and there are no analytics. Please keep Home databases, account details, raw logs and screenshots of your home out of issues.

## Building

You can build on Linux with Bash, a C compiler, Python 3, GNU coreutils, dpkg-deb, and Theos with its Linux iPhone toolchain, vendor headers and an SDK that has the private Preferences framework. [build.sh](build.sh) assumes `$HOME/theos` and the iPhoneOS 26.5 SDK; override with `THEOS`, `SDKROOT`, `THEOS_BIN` or `CLANG`.

```sh
./build.sh
```

It runs the [selection tests](tests/policy.c), builds both packages, [checks them](tests/packages.py) and drops them in `build/`. No phone or Apple Account needed. Before using a new build in a real home, give it a full run on a spare device: enable, rename, remote control and removal.

## Credits

FrankenHub is an iOS port of [HomeRoost](https://github.com/phuanh004/homeroost) by Anh Pham. It's licensed under [Apache 2.0](LICENSE), with attribution and changes in [NOTICE](NOTICE). Not affiliated with Apple.
