# Project structure and development

`loa.py` runs on the computer. It probes ADB devices, calls android_chroot for root filesystem deployment, uploads runtime files, and requests a detached device session.

`loa.sh` loads optional `device.conf` and three device modules:

- `lib/hardware.sh`: privileges, chroot selection, display/input discovery, renderer selection.
- `lib/android.sh`: mounts, Android takeover, network routing, and service restoration.
- `lib/session.sh`: privileged service preparation followed by an ordinary-user compositor, audio services, and Wayland applications.

`android/NetworkPolicy.java` and its bundled DEX helper use Android Connectivity APIs to save and restore only the dedicated Linux UID's network rules. No global firewall chain is disabled. Rebuild the helper after edits with `python3 tools/build-android-helper.py --build-tools /path/to/sdk/build-tools/VERSION`; a JDK and Android SDK are development tools only. Host tests check the DEX integrity and its source manifest.

`helpers/loa-auth.py` is a local PAM broker for kernels where a non-root PAM helper cannot regain the capabilities it expects. Its socket verifies `SO_PEERCRED` against the single configured session UID, accepts only a bounded password, and runs the distro's authentication and account checks. It exposes no command execution. Denial uses a dedicated PAM client stack; the desktop retains no Linux capabilities. Protocol authorization and bounds have host-side regression tests.

`helpers/` contains shared Linux programs for account setup, kernel capability metadata, explicit display calibration, DHCP route compatibility, and the limited login1 brightness bridge. Power-key policy is exclusively owned by Denial.

Provisioning scripts live in `installers/`. Deployment intentionally places them directly in `/data/local/tmp/loa/` to preserve device-side paths. The legacy `script.sh` wrapper is retained locally; use the host CLI for complete deployment. The installed legacy symlink resolves to the canonical launcher before modules are loaded.

## Local checks

```bash
python3 -m unittest discover -s tests -v
python3 -m py_compile loa.py
python3 loa.py --help
python3 loa.py --compat
```

Run `sh -n` on the runtime modules and provisioning scripts. CI runs the host tests on Linux, macOS, and Windows, plus shell syntax checks on Linux. Keep the sibling android_chroot checkout updated: guest mount propagation must be isolated before devpts and shared-memory mounts are created. Host tests use mocked ADB calls; syntax checks cannot establish Android service behavior, GPU compatibility, or successful firmware restoration. Record live results separately, including firmware, kernel, renderer, compositor version, and recovery behavior.

Live evidence and remaining limitations are recorded in [the test report](Live_Test_Report.md). Do not add model-name branches or publish a universal support claim from two devices.

Keep code, documentation, and commit messages in English. Document root access generically. Do not stop vendor audio or ADSP services. Restrict process cleanup to the selected chroot, and preserve device overrides when deploying updates.
