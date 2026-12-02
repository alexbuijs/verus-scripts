#!/bin/bash
source $(dirname $BASH_SOURCE)/verus.sh

INFO=$(_verus_info); exit_1=$?
CURRENT_VERSION=v$(echo $INFO | jq -er .VRSCversion); exit_2=$?
if (( $exit_1 || $exit_2 )); then exit 1; fi

LATEST_RELEASE=$(curl -s $LATEST_RELEASE_URL); exit_1=$?
LATEST_VERSION=$(echo -E "$LATEST_RELEASE" | jq -er .tag_name); exit_2=$?
if (( $exit_1 || $exit_2 ))
then
  SUBJECT="verus-cli failed to get latest release"
  BODY="Failed to get the latest release of verus-cli.\n\n$(echo -E "$LATEST_RELEASE")"
  _verus_email "$SUBJECT" "$BODY"

  exit 1
fi

if [[ $CURRENT_VERSION == $LATEST_VERSION ]]; then exit 0; fi

SUBJECT="verus-cli update available"
BODY="There is a new version of verus-cli available!\n\nGoing to update from version $CURRENT_VERSION to version $LATEST_VERSION."
_verus_email "$SUBJECT" "$BODY"

# Sends an email that says why the update failed, then stops the script.
# $1: one-line reason, $2: optional details (command output, file contents, ...)
function _update_failed() {
  local reason="$1"
  local details="$2"

  SUBJECT="verus-cli failed to update"
  BODY="Failed to update verus-cli from version $CURRENT_VERSION to version $LATEST_VERSION.\n\nReason: $reason"
  if [[ -n $details ]]; then BODY="$BODY\n\n$details"; fi
  _verus_email "$SUBJECT" "$BODY"

  exit 1
}

# Download and extract in a fresh directory, so files left behind by an earlier
# failed run can never be picked up. It is removed when the script exits.
WORK_DIR=$(mktemp -d "$HOME_DIR/.verus-update.XXXXXX") || _update_failed "Could not create a work directory in $HOME_DIR."
trap 'rm -rf "$WORK_DIR"' EXIT
cd "$WORK_DIR" || _update_failed "Could not enter work directory $WORK_DIR."

ASSET_FILTER='[.assets[] | select(.name | test("Linux.*arm64.*\\.tgz$"))][0]'
ASSET_NAME=$(echo -E "$LATEST_RELEASE" | jq -r "$ASSET_FILTER.name // empty")
DOWNLOAD_LINK=$(echo -E "$LATEST_RELEASE" | jq -r "$ASSET_FILTER.browser_download_url // empty")
if [[ -z $ASSET_NAME || -z $DOWNLOAD_LINK ]]
then
  _update_failed "Release $LATEST_VERSION has no Linux arm64 .tgz download." \
    "Available assets:\n$(echo -E "$LATEST_RELEASE" | jq -r '.assets[].name')"
fi

ARCHIVE_FILE="${ASSET_NAME%.tgz}"
SIGNATURE_FILE="$ARCHIVE_FILE.tar.gz.signature.txt"

OUTPUT=$(wget -nv -O "$ASSET_NAME" "$DOWNLOAD_LINK" 2>&1); STATUS=$?
if (( STATUS ))
then
  _update_failed "Downloading $ASSET_NAME failed (wget exit code $STATUS)." \
    "URL: $DOWNLOAD_LINK\n\nwget output:\n$OUTPUT"
fi

OUTPUT=$(tar xzf "$ASSET_NAME" 2>&1); STATUS=$?
if (( STATUS ))
then
  _update_failed "Extracting $ASSET_NAME failed (tar exit code $STATUS)." \
    "Downloaded file: $(ls -l "$ASSET_NAME" 2>&1)\n\ntar output:\n$OUTPUT"
fi

for FILE in "$ARCHIVE_FILE.tar.gz" "$SIGNATURE_FILE"
do
  if [[ ! -f $FILE ]]
  then
    _update_failed "$FILE is missing from $ASSET_NAME." \
      "Contents of $ASSET_NAME:\n$(tar tzf "$ASSET_NAME" 2>&1)"
  fi
done

SIGNER=$(jq -er .signer "$SIGNATURE_FILE" 2>&1); exit_1=$?
SIGNATURE=$(jq -er .signature "$SIGNATURE_FILE" 2>&1); exit_2=$?
if (( $exit_1 || $exit_2 ))
then
  _update_failed "Could not read the signer and signature from $SIGNATURE_FILE." \
    "Contents of $SIGNATURE_FILE:\n$(cat "$SIGNATURE_FILE")\n\njq output:\n$SIGNER\n$SIGNATURE"
fi

ARCHIVE_HASH=$(sha256sum "$ARCHIVE_FILE.tar.gz" | cut -d' ' -f1)
if [[ ! $ARCHIVE_HASH =~ ^[0-9a-f]{64}$ ]]
then
  _update_failed "Could not compute the SHA-256 hash of $ARCHIVE_FILE.tar.gz." \
    "sha256sum output:\n$(sha256sum "$ARCHIVE_FILE.tar.gz" 2>&1)"
fi

# verifyhash checks the same signature as verifyfile, but takes the file's
# SHA-256 hash instead of a path. verifyfile only works when verusd runs with
# -enablefileencryption, which is off by default.
OUTPUT=$(verus verifyhash "$SIGNER" "$SIGNATURE" "$ARCHIVE_HASH" 2>&1); STATUS=$?
if [[ $OUTPUT != true ]]
then
  if [[ $OUTPUT == false ]]
  then
    REASON="The signature does not match $ARCHIVE_FILE.tar.gz (verifyhash returned false)."
  else
    REASON="verus verifyhash could not check the signature of $ARCHIVE_FILE.tar.gz."
  fi

  _update_failed "$REASON" \
    "verifyhash exit code: $STATUS\nverifyhash output:\n$OUTPUT\n\nSigner: $SIGNER\nSignature: $SIGNATURE\nFile: $(ls -l "$ARCHIVE_FILE.tar.gz" 2>&1)\nSHA-256: $ARCHIVE_HASH\nDownloaded from: $DOWNLOAD_LINK"
fi

OUTPUT=$(tar xzf "$ARCHIVE_FILE.tar.gz" 2>&1); STATUS=$?
if (( STATUS )) || [[ ! -d verus-cli ]]
then
  _update_failed "Extracting $ARCHIVE_FILE.tar.gz did not produce a verus-cli directory." \
    "tar exit code: $STATUS\n\ntar output:\n$OUTPUT\n\nContents of $ARCHIVE_FILE.tar.gz:\n$(tar tzf "$ARCHIVE_FILE.tar.gz" 2>&1 | head -20)"
fi

cd "$HOME_DIR" || _update_failed "Could not enter $HOME_DIR."
rm -rf .verus-cli.old

_verus_stop

mv .verus-cli .verus-cli.old
mv "$WORK_DIR/verus-cli" .verus-cli

_verus_start
_verus_wait_for_available

SUBJECT="verus-cli has been updated"
BODY="Successfully updated verus-cli from version $CURRENT_VERSION to version $LATEST_VERSION.\n\n$(echo -E "$LATEST_RELEASE" | jq -r .body)"
_verus_email "$SUBJECT" "$BODY"
