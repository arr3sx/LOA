# Troubleshooting and recovery

Read logs before changing settings:

```bash
adb -s DEVICE_SERIAL shell "su -c 'cat /data/local/tmp/loa.log'"
adb -s DEVICE_SERIAL shell "su -c 'dmesg'"
adb -s DEVICE_SERIAL shell "su -c 'getprop'"
adb -s DEVICE_SERIAL shell "su -c 'ps -A'"
```

The previous startup log is retained as `/data/local/tmp/loa.previous.log`. Linux networking diagnostics are in `/tmp/loa-networkmanager.log`, `/tmp/loa-dispatcher.log`, and `/tmp/loa-wpa.log` inside the selected rootfs. Remove private information before sharing logs.

| Symptom | Next step |
| --- | --- |
| `adb` missing | Install Platform Tools and reopen the terminal with its directory in PATH. |
| Device unauthorized/offline | Unlock the device, authorize USB debugging, and check the data cable. |
| Root unavailable | Grant root access to shell commands and rerun diagnostics. |
| android_chroot missing | Place its updated checkout beside LOA. |
| Existing rootfs prevents installation | Use `--provision`; installation does not replace user data. |
| Lock rejects a known password | Update and run `--provision`, then restart. Check `/tmp/loa-auth.log` inside Linux and the dedicated `loa-denial` PAM stack; do not disable account checks. |
| Linux lock asks for a password | Use the password you selected for loa; change it with `--set-password` if needed. There is no universal PIN. |
| Missing LOA module/helper | Deploy with `--push`; sending only the launcher is insufficient. |
| Installation fails | Read the package/download error, verify free space and DNS, and retry only after checking that no previous provisioning command remains active. |
| `Protocol driver not attached` | Verify `/usr/local/lib/libudev.so.1` and rerun provisioning if absent. Some systemd utilities also remain incompatible with downstream kernels. |
| DRM master unavailable | Check the detected display composer service; specify `COMPOSER_SERVICE` only if detection is wrong. |
| Touch or output direction is wrong | Run `--configure-display`, follow the corner taps, and restart the session. |
| Renderer fails | Read the actual compositor error; `LOA_RENDERER="pixman"` requests software rendering explicitly. |
| Power button reaches Denial but screen remains lit | Check for the known KMS `clear_state`/`EINVAL` failure. LOA does not install a second screen-power implementation. |
| sudo cannot switch to root on Samsung | The tested kernel locks securebits and rejects the root-group transition. Use host-side `--provision` for administration; LOA does not override the kernel policy. |
| Native user has routes but no network traffic | Check the scoped Android UID policy preparation in the startup log and pending `network-policy.state`. |
| Wi-Fi has an address but no internet | Inspect DHCP routes, the dispatcher log, and DNS. The dispatcher adds only missing routes from the lease. |
| Brightness fails | Check the kernel backlight and login1 bridge; the bridge is not a full logind service. |
| Portal, FUSE, audio, or suspend errors | These features require separate validation; desktop startup does not establish that they work. |
| Android fails to resume | Preserve logs, then use `adb -s DEVICE_SERIAL reboot`. |

Use `python3 loa.py --serial DEVICE_SERIAL --stop` for normal cleanup. LOA sends TERM and does not escalate to SIGKILL. Do not start a second session while cleanup is in progress. A brief ADB reconnection during Android restoration does not by itself mean a reboot; compare `/proc/sys/kernel/random/boot_id`.

Vendor audio and ADSP services must remain running. Stopping them caused a watchdog reboot on previously tested Tab A9+ firmware. LOA stops framework audio/media services through Android init instead.

Normal cleanup restores the previous SELinux and Rescue Party settings. Abrupt termination can bypass it. Guest /dev mounts must be isolated from Android; keep both LOA and android_chroot updated. If old shared mounts remain busy, use a normal reboot rather than forced or lazy unmounts.
