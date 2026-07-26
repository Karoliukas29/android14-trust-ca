#!/usr/bin/env bash
# android14-trust-ca.sh — install a CA into the SYSTEM trust store on a rooted
# Android 14/15/16 device, where the store lives in the Conscrypt APEX and the
# old /system/etc/security/cacerts push no longer works.
#
# Method: stage (the on-disk system certs + your CA) into a labelled tmpfs dir,
# then bind-mount it over /apex/com.android.conscrypt/cacerts inside init + zygote
# only (so newly-launched apps inherit it). In-memory — re-run after each reboot.
#
# Re-run safe: it first UNMOUNTS any previous overlay and always sources the certs
# from the stable /system/etc/security/cacerts (which is never bind-mounted), so a
# second run can't cannibalise the live mount.
#
# Usage:  tools/android14-trust-ca.sh  path/to/cacert.der   # (.der or .pem)
# Verified on: Pixel 7, Android 16 (CP1A.260405.005), Magisk 30.7.
set -euo pipefail

CERT="${1:?usage: $0 <cacert.der|cacert.pem>}"
command -v adb >/dev/null || { echo "adb not found"; exit 1; }
adb get-state >/dev/null 2>&1 || { echo "no device via adb"; exit 1; }
adb shell 'su -c id' 2>/dev/null | grep -q 'uid=0' || { echo "root shell not available (check Magisk Superuser > Shell)"; exit 1; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# normalise to PEM, compute the hashed filename Android indexes by
if [[ "$CERT" == *.der ]] || file "$CERT" 2>/dev/null | grep -qi 'DER'; then
  openssl x509 -inform DER -in "$CERT" -out "$TMP/ca.pem"
else
  cp "$CERT" "$TMP/ca.pem"
fi
HASH="$(openssl x509 -inform PEM -subject_hash_old -noout -in "$TMP/ca.pem")"
cp "$TMP/ca.pem" "$TMP/$HASH.0"
echo "[*] CA -> $HASH.0"
adb push "$TMP/$HASH.0" /data/local/tmp/ >/dev/null

# device-side injector (pushed as a file to avoid su -c quoting pitfalls)
cat > "$TMP/inject.sh" <<'DEV'
#!/system/bin/sh
HASH="$1"
SRC="/data/local/tmp/${HASH}.0"
APEX="/apex/com.android.conscrypt/cacerts"
SYS="/system/etc/security/cacerts"          # stable on-disk store, never overlaid
STAGE="/data/local/tmp/newcacerts"
CTX="u:object_r:system_security_cacerts_file:s0"
[ -f "$SRC" ] || { echo "FATAL: $SRC missing"; exit 1; }

NS="1"
for z in $(pidof zygote) $(pidof zygote64); do NS="$NS $z"; done

# 0. Remove any previous overlay(s) so a re-run starts from the real store.
for PID in $NS; do
  for i in 1 2 3; do
    nsenter --mount="/proc/$PID/ns/mnt" -- umount "$APEX" 2>/dev/null || break
  done
done

# 1. Stage from the STABLE /system store (+ our CA) — independent of any mount.
rm -rf "$STAGE"; mkdir -p "$STAGE"
cp "$SYS"/* "$STAGE"/ 2>/dev/null
cp "$SRC" "$STAGE"/
chown 0:0 "$STAGE"/*; chmod 644 "$STAGE"/*; chcon "$CTX" "$STAGE"/* 2>/dev/null

# 2. Bind the staged store over the APEX cacerts in init + zygote.
for PID in $NS; do
  nsenter --mount="/proc/$PID/ns/mnt" -- mount --bind "$STAGE" "$APEX" && echo "  injected into pid $PID"
done

ZP="$(pidof zygote64)"
echo "[*] app-template trust store now: $(nsenter --mount=/proc/$ZP/ns/mnt -- ls $APEX | wc -l) certs"
nsenter --mount=/proc/$ZP/ns/mnt -- ls $APEX | grep -q "$HASH" && echo "[*] OK: CA present in app template namespace"
DEV
adb push "$TMP/inject.sh" /data/local/tmp/inject.sh >/dev/null
adb shell "su -c 'sh /data/local/tmp/inject.sh $HASH'"

adb shell "su -c 'rm -f /data/local/tmp/$HASH.0 /data/local/tmp/inject.sh'"
echo "[*] Done. Force-stop + relaunch the target app so it inherits the store."
echo "[*] In-memory only — re-run this after any reboot."
