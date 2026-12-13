# Installation guide

This guide covers the recommended **Arch Linux ARM64 + Denial WM** installation. Run commands on your computer unless stated otherwise. LOA does not flash an image or replace Android.

## 1. Prepare the device

1. Ensure the device has root access and a usable DRM/KMS display interface.
2. Enable USB debugging, connect a USB data cable, unlock the device, and authorize the computer.
3. Install Git, Python 3.10 or newer, and [Android Platform Tools](https://developer.android.com/tools/releases/platform-tools) on your computer. Ensure `adb` is in PATH.
4. Connect the device to the internet and leave enough space for the rootfs, package cache, installed applications, and updates. Requirements depend on the packages you choose.
5. Save Android application work. LOA stops the Android framework for the Linux session.

Keep the device charged and connected throughout installation. On Windows, replace `python3` with `python` if necessary.

## 2. Download the projects and inspect hardware

Clone both repositories into the same parent directory:

```bash
git clone https://github.com/arr3sx/android_chroot.git
git clone https://github.com/arr3sx/LOA.git
cd LOA
adb devices -l
python3 loa.py
python3 loa.py --compat
```

The report should show root access, `aarch64`, and DRM/KMS. A framebuffer-only device cannot use the recommended Denial workflow. Check the [recorded results](Tested_Devices.md); kernel version and GPU name alone do not establish compatibility.

Replace `DEVICE_SERIAL` in every following command. With several devices connected, LOA requires explicit selection before making changes.

## 3. Select Denial packages

The default installer uses the Denial Arch repository. The validated 90 Hz Qualcomm timing fix in the project tests came from [CI run 49015609898](https://github.com/denialwm/denial/actions/runs/49015609898).

To reproduce that build, install the GitHub CLI, authenticate using `gh auth login`, and download its ARM64 artifact:

```bash
gh run download 49015609898 --repo denialwm/denial --name denial-dev-validated-candidate-aarch64-49015609898 --dir denial-candidate
```

The download contains `denial-dev-aarch64-candidate.tar`. Pass that tar bundle to LOA; do not extract and install individual unmatched compositor/engine versions. Artifact retention and availability are controlled by upstream.

## 4. Install

For repository packages:

```bash
python3 loa.py --serial DEVICE_SERIAL --install
```

For the tested development candidate:

```bash
python3 loa.py --serial DEVICE_SERIAL --install --denial-bundle denial-candidate/denial-dev-aarch64-candidate.tar
```

Choose and confirm the Linux user's password when prompted. Interactive installation also offers display orientation and touch setup. LOA validates the password before installation and sends it through stdin, not a command-line argument. The desktop user is `loa`; neither root nor loa receives a shared default password. Password-authenticated sudo is configured inside Linux where the host kernel permits standard setuid privilege changes. The tested Samsung firmware locks securebits and rejects sudo's root-group transition; use host-side provisioning for administration on that configuration.

Installation downloads a rootfs through android_chroot, deploys LOA, installs packages and compatibility helpers, and sets the user password. The Denial repository currently uses `SigLevel = Never`; pacman does not signature-verify that repository's packages. Explicit development bundles are checked against their bundled `SHA256SUMS`; this checks integrity, not independent publisher authenticity.

An existing Arch rootfs is never automatically deleted. Use `--provision` to prepare or update an existing rootfs:

```bash
python3 loa.py --serial DEVICE_SERIAL --provision
python3 loa.py --serial DEVICE_SERIAL --set-password
```

Add `--denial-bundle ...` to provisioning when selecting a candidate. A candidate compositor/engine pair is pinned with `IgnorePkg` so a routine system update does not silently replace it. Provisioning preserves existing passwords unless you request a change.

For unattended installations, `--password-stdin` reads one password line from stdin. Keep credentials out of shell history, files committed to Git, and command-line arguments. Do not launch after a failed installation. A remote provisioning command can outlive an ADB timeout; inspect the device before retrying.

## 5. Start Linux

```bash
python3 loa.py --serial DEVICE_SERIAL --push --launch --profile mobile
```

Use `--profile desktop` for a desktop shell, or `--profile auto` to select from the configured transform. LOA waits for a running supervisor and a Wayland socket; this does not verify every application or hardware feature.

The desktop runs as `loa`, with its home at `/home/loa` and runtime directory at `/run/user/UID`. The installer chooses an unused UID in 60000–64999 to avoid Android's system accounts. Root manages hardware handover and system services.

Verify touch, brightness, networking, and a native Wayland application. Denial receives the power key directly; the current tested downstream Qualcomm screen-off limitation is documented in the [live test report](Live_Test_Report.md).

## 6. Configure orientation and touch

If orientation or touch mapping is wrong:

```bash
python3 loa.py --serial DEVICE_SERIAL --configure-display
```

Hold the device as you intend to use it. Select the output rotation and touchscreen, then tap and release the physical **upper-left**, **upper-right**, and **lower-left** corners when prompted. Each tap has a 60-second timeout.

The wizard infers the axis rotation/inversion from the three points. It does not stretch the touchscreen to compensate for imprecise corner taps. Confirm the result, stop the session, and launch again. Saved choices belong to this installation; no model-specific preset is added to LOA. See [configuration](Configuration.md) for details and limitations.

## 7. Stop, update, or recover

Use Denial's normal session exit action, or request it from your computer:

```bash
python3 loa.py --serial DEVICE_SERIAL --stop
```

LOA requests normal termination and waits for cleanup. It does not escalate to SIGKILL. Android services that were running are restarted, and the prior SELinux and Rescue Party values are restored. A brief USB/ADB reconnection can occur while Android returns.

To update LOA, stop the session, run `git pull --ff-only` in the checkout, and launch again with `--push`. To update Linux packages, use `sudo pacman -Syu` from a Linux terminal. Inspect any Denial package pin before changing the selected compositor/engine pair.

Change your Linux password later using `passwd` inside the user session or `python3 loa.py --serial DEVICE_SERIAL --set-password` from the computer.

If Android does not recover, collect logs and use `adb -s DEVICE_SERIAL reboot`. Read [troubleshooting](Troubleshooting.md) before starting another session. Reboots and abrupt termination do not run normal cleanup.
