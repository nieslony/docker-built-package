#!/bin/bash

set -eu

. /etc/os-release

HERE_DIR=$( dirname $0 )
SRC_DIR=$HERE_DIR
REPO_DIR=$PWD/repos
BUILD_DISTRO="$ID:$VERSION_ID"
BUILD_DIR=$( dirname $0 )/build-scripts

. $HERE_DIR/options.sh

function usage {
cat <<EOF
Usage
=====

$(basename $0) [-s|--source SOURCE_DIR] [-r|--repodir REOPO_DIR] [-d|--distro DISTRO]
EOF
    exit 0
}

while [ -n "${1:-}" ]; do
    case "$1" in
        -s|--sourcedir)
            shift
            SRC_DIR=$1
            ;;
        -r|--repodir)
            shift
            REPO_DIR=$1
            ;;
        -d|--distro)
            shift
            BUILD_DISTRO="$1"
            ;;
        *)
            usage
    esac
    shift
done

if [ ! -e "$REPO_DIR" ]; then
    mkdir -v $REPO_DIR
fi

if netstat -tln | grep 3128 -q ; then
    my_ip="$( host $HOSTNAME | awk '{ print $NF; }' | head -1 )"
    HTTP_PROXY=http://$my_ip:3128
fi

if [ -d ~/.m2 ]; then
    MOUNT_M2="--volume $HOME/.m2:/root/.m2:Z"
else
    MOUNT_M2=""
fi

export GNUPGHOME=$HERE_DIR/gpg
if [ ! -e "$GNUPGHOME" ]; then
    echo "=== $GNUPGHOME does not exists, creating ==="
    mkdir -pv $GNUPGHOME
    chmod -v 700 $GNUPGHOME
    SIGN_PASSPHRASE=$( pwgen --secure  24 )
    gpg  --passphrase bla12345 --batch --gen-key <<EOF
Key-Type: 1
Key-Length: 2048
Subkey-Type: 1
Subkey-Length: 2048
Name-Real: $SIGN_FULL_NAME
Name-Email: $SIGN_MAIL
Expire-Date: 0
Passphrase: $SIGN_PASSPHRASE
EOF
    echo SIGN_PASSPHRASE=$SIGN_PASSPHRASE > $GNUPGHOME/gpg.env
else
    echo "=== $GNUPGHOME already exists, don't create GPG key ==="
fi

echo "=== Build $SRC_DIR for disto $BUILD_DISTRO ==="
HTTP_PROXY=$HTTP_PROXY http_proxy=$HTTP_PROXY \
    podman run \
        -ti \
        --rm \
        --workdir=/source \
        --volume $SRC_DIR:/source:ro,Z \
        --volume $REPO_DIR:/repos:Z \
        --volume $BUILD_DIR:/build:ro,Z \
        --volume $GNUPGHOME:/gpg:Z \
        $MOUNT_M2 \
        --network=host \
        --http-proxy \
        --env HTTP_PROXY=$HTTP_PROXY \
        --env http_proxy=$HTTP_PROXY \
        --env SIGN_FULL_NAME="$SIGN_FULL_NAME" \
        --env SIGN_MAIL="$SIGN_MAIL" \
        --env-file=$GNUPGHOME/gpg.env \
        $BUILD_DISTRO \
        /build/build-rpm.sh
