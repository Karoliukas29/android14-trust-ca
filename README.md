# android14-trust-ca

Install a CA certificate into the **system** trust store on a rooted **Android 14 / 15 / 16** device — where the store moved into the Conscrypt APEX and the classic `/system/etc/security/cacerts` push no longer works.

One command, and apps that trust only the system store (i.e. normal release apps with no user-CA opt-in) will accept your proxy's certificate — Burp, mitmproxy, ZAP, anything.

```bash
./android14-trust-ca.sh cacert.der     # .der or .pem
```

## The problem it solves

To intercept an app's HTTPS traffic you put your proxy's CA in the device's trust store. Android has **two** stores:

- **User store** — where "install a certificate" in Settings lands it. Since Android 7, apps ignore it unless they explicitly opt in via `network_security_config.xml`. Most release apps don't. So a user CA is useless against them.
- **System store** — apps trust it by default. This is the one you need.

Historically you'd drop the hashed CA file into `/system/etc/security/cacerts/` over a root shell and reboot. **Android 14 broke that:** the runtime trust store now lives in an updatable APEX at `/apex/com.android.conscrypt/cacerts`, which is not writable the same way, so the old push silently does nothing.

## How it works

The script stages a fresh copy of the on-disk system certs **plus your CA** into a labelled `tmpfs` directory, then **bind-mounts that over the APEX `cacerts`** — but only inside the mount namespaces of **`init` (pid 1) and the `zygote`/`zygote64` processes**. Newly-launched apps fork from the zygote, so they inherit the injected store; the rest of the system is left untouched.

Injecting into *every* process (including `system_server`) tends to soft-reboot the phone — so this deliberately targets init + zygote only.

Two properties worth knowing:

- **In-memory.** The bind-mount does not survive a reboot. Re-run the script after each boot.
- **Re-run safe (idempotent).** It first unmounts any previous overlay, and always sources the certs from the **stable** `/system/etc/security/cacerts` (which is never bind-mounted) rather than from the live APEX mount — so a second run can't cannibalise its own overlay and empty the store.

After it runs, **force-stop and relaunch** the target app so it forks a fresh process that inherits the new store.

## Requirements

- A **rooted** device (Magisk). Root is reached via `su`; the shell must be granted in **Magisk → Superuser**.
- `adb` and `openssl` on your host.
- `nsenter` on the device (present on modern Android via toybox).

## Usage

```bash
# 1. Export your proxy's CA (Burp: Proxy settings → Import/export CA certificate → DER)
# 2. Inject it:
./android14-trust-ca.sh cacert.der

# expected tail:
#   injected into pid 1
#   injected into pid <zygote>
#   injected into pid <zygote64>
#   [*] app-template trust store now: 146 certs
#   [*] OK: CA present in app template namespace
#   [*] Done. Force-stop + relaunch the target app so it inherits the store.

# 3. Force-stop + reopen the target app. Its HTTPS now flows through your proxy.
```

Verify by hand if you like — the CA should be visible in the zygote's namespace and under **Settings → Security → Trusted credentials → System**.

## Verified on

- Pixel 7 (`panther`), **Android 16** (`CP1A.260405.005`), Magisk 30.7.

The same mechanism applies to Android 14 and 15.

## Scope

Built for **authorized** mobile security testing on devices and apps you own or have written permission to assess. Adding a CA to a device's trust store is a powerful capability — use it only where you're allowed to.

---

Companion to a write-up on intercepting Android app traffic with Burp Suite. If it saved you an afternoon of fighting the APEX trust store, a ⭐ is appreciated.
