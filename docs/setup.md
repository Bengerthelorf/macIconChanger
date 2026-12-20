---
title: Initial Setup
section: guide
order: 2
---


IconChanger uses a helper to change application icons. You need administrator approval to install it.

## First launch

1. If prompted, grant access to the Applications folder.
2. On the **Finish Setup** screen, choose **Install Helper Files**. Approve the macOS prompt. If you cancel, you can retry on the same screen.
3. If macOS requests App Management access, enable it for IconChanger in System Settings under Privacy & Security. Return to IconChanger and check again.

## Manual changes and automation

If background automation is paused, choose **Continue in Manual Mode** to change icons with administrator approval as needed. Scheduled restores, restores after updates and automatic appearance changes stay paused.

Choose **Repair Permissions** to enable automation. IconChanger checks whether the current user can run the installed helper without a password. On managed Macs, ask your administrator before installing a compatibility rule. If IconChanger reports an unrecognized legacy rule, have the administrator review it before retrying.

## Security

IconChanger uses several security measures to protect the helper pipeline:

- **Root-owned helper directory** — The helper files live in `/usr/local/lib/iconchanger/` with `root:wheel` ownership, preventing unprivileged modification.
- **SHA-256 integrity verification** — The helper script is verified against a known hash before every execution.
- **Scoped sudoers rule** — The sudoers entry only grants passwordless access to the specific helper script, not arbitrary commands.
- **Audit logging** — Successful icon changes and restores are appended to
  `~/Library/Application Support/com.zhuhaoyu.IconChanger/audit.log`.
- **Developer diagnostics** — After enabling Developer Mode, open the
  developer-only **Settings → Developer → Diagnostics** tab to independently enable
  `diagnostics.log`. You can choose which icon operations and event types are
  recorded, whether application paths are included, and whether restore entries
  include the selected icon type or its full cache path. Full icon paths are off
  by default.

The diagnostics log uses JSON Lines so each operation step is independently
searchable. It includes operation and batch identifiers for correlating a
restore with helper execution, Dock refreshes, failures, skips, and performance
timings. The file is owner-only (`0600`), rotates at 5 MiB, and retains three
archives. Developer Mode and **Enable Diagnostics Log** must both remain
enabled for diagnostics to be written.

## Verifying Setup

Open the **⋯** menu in the toolbar and select **Check Setup Status**. You can browse the app list in both manual mode and fully configured mode.

## Limitations

macOS may prevent changes to apps in `/System/Applications/` or on read-only volumes. If setup is ready and other apps work, repeating the permission repair is unlikely to help.

If Finder shows your custom icon but the Dock icon changes back when the app opens, check the app’s own icon settings. Apps such as Arc can select their own Dock icon at launch. IconChanger cannot enforce a Dock icon while the app is running.
