# Supported Environments

| Status | Meaning |
| :---: | :--- |
| ✅ | Supported / Verified |
| ❌ | Not supported |

## Host Privilege Requirement

- **Root Access:** Required on the target device (`uid 0` shell execution) to manage kernel mounts, suspend/restore the host graphics stack, and acquire DRM/KMS master access. Any standard root implementation that provides `uid 0` shell privileges is compatible; LOA does not depend on or mandate any specific root solution.

## Host Operating Systems (Android & AOSP-Based)

LOA distinguishes between proprietary OEM **Android** distributions and **AOSP-based** (Android Open Source Project) builds:

| Operating System | Type | Status |
| :--- | :--- | :---: |
| Android AOSP GSI | AOSP-based | ✅ |
| LineageOS (GSI / Native) | AOSP-based | ✅ |
| crDroid | AOSP-based | ✅ |
| OxygenOS 16 | Android (OEM) | ✅ |
| OneUI 7.0 | Android (OEM) | ✅ |
| NothingOS 3.2 | Android (OEM) | ✅ |

## Kernel Display Architecture

| Kernel Version | Display Architecture |
| :--- | :--- |
| `Linux 4.9` | Hybrid DRM/KMS & `fbdev` |
| `Linux 4.14` | Hybrid DRM/KMS & `fbdev` |
| `Linux 4.19` | DRM/KMS (Atomic KMS transition) |
| `Linux 5.4` | Modern DRM/KMS (Atomic Commit) |
| `Linux 5.10` | Modern DRM/KMS (Atomic Commit) |
| `Linux 5.15` | Modern DRM/KMS (Atomic Commit) |
| `Linux 6.1+` | Pure DRM/KMS (GKI Standard) |

**Minimum supported Linux kernel version:** `4.9` with DRM/KMS enabled.
