#!/bin/bash
# Creates the release signing key in keystore/ (once). Keep a backup: every future update
# of the app must be signed with this same key, or Android will refuse to install it over the old one.
set -euo pipefail
cd "$(dirname "$0")"

if [ -z "${JAVA_HOME:-}" ]; then
  for c in "$HOME/.local/opt/jdk-21" /opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home /usr/lib/jvm/java-21-openjdk-amd64; do
    if [ -x "$c/bin/keytool" ]; then JAVA_HOME="$c"; break; fi
  done
fi
KEYTOOL="${JAVA_HOME:+$JAVA_HOME/bin/}keytool"

mkdir -p keystore
chmod 700 keystore
if [ -f keystore/release.jks ]; then
  echo "keystore/release.jks already exists; not overwriting it." >&2
  exit 1
fi

KS_PASS=$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 32)
export KS_PASS
"$KEYTOOL" -genkeypair -v \
  -keystore keystore/release.jks -storetype PKCS12 \
  -alias notessync -keyalg RSA -keysize 4096 -validity 36500 \
  -dname "CN=NotesSync AI" \
  -storepass:env KS_PASS -keypass:env KS_PASS >/dev/null 2>&1

umask 077
cat > keystore/keystore.properties <<PROPS
storeFile=keystore/release.jks
storePassword=$KS_PASS
keyAlias=notessync
keyPassword=$KS_PASS
PROPS
chmod 600 keystore/release.jks keystore/keystore.properties
echo "Created keystore/release.jks and keystore/keystore.properties"
"$KEYTOOL" -list -v -keystore keystore/release.jks -storepass:env KS_PASS | grep -E "SHA256:|Alias name"
