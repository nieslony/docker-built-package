#!/bin/bash

set -eu

. /etc/os-release

export GNUPGHOME=/gpg

if [ -z "${PLATFORM_ID+x}" ]; then
    PLATFORM=$ID:$VERSION_ID
else
    PLATFORM=${PLATFORM_ID/platform:/}
fi

RPM_DIR="/repos/$PLATFORM"

function log {
    echo "--- $@ ---"
}

function error {
    echo "--- Error ---"
    echo $@
    exit 1
}

function create_spec {
    mkdir -p /build-tar
    dnf install -y rsync
    rm -rf /build-tar
    rsync -a /source/ /build-tar
    pushd /build-tar

    log "Spec file is missing, try to generate from .spec.in"
    VERSION_INFO=$(
        cat configure.ac \
            | grep "^AC_INIT" \
            | grep -o '\[[a-z0-9.\-]*\]' \
            | tr -d '[]' \
            | tr '\n' ' '
    )
    PROG_NAME=$( echo $VERSION_INFO | cut -d ' ' -f1 )
    PROG_VERSION=$( echo $VERSION_INFO | cut -d ' ' -f2 )
    cat *spec.in \
        | sed -E "s/@PACKAGE_NAME@/$PROG_NAME/ ; s/@PACKAGE_VERSION@/$PROG_VERSION/" \
        > $PROG_NAME.spec
    popd
}

function create_build_nr {
    chars=()
    for c in {0..9} {a..z} ; do
        chars+=($c)
    done

    for i in $( echo "obase=36 ; $(date +%s)" | bc | sed -e 's/ 0/ /g' ) ; do
        echo -n "${chars[$i]}"
    done
}

log "Prepare Environment"
mkdir -pv "$RPM_DIR"

for i in ${ID_LIKE:-} ${ID:-} ; do
    case $i in
        rhel|fedora)
            family=rhel
            break
            ;;
        suse)
            family=suse
            break
            ;;
        debian)
            family=debian
            break
            ;;
    esac
done
if [ -z "$family" ]; then
    echo Unkwnoen OS family.
    exit 1
fi

if [ "$family" == "rhel" ]; then
    if grep -q "^proxy=" /etc/dnf/dnf.conf ; then
        sed -i "s#^proxy=.*#proxy=${http_proxy}#" /etc/dnf/dnf.conf
    else
        echo "proxy=${http_proxy}" >> /etc/dnf/dnf.conf
    fi

    if [ "$ID" = "almalinux" ]; then
        echo "--- Install almalinux extras ---"
        dnf install -y 'dnf-command(config-manager)'
        dnf config-manager --set-enabled crb
        dnf install -y epel-release
    fi

    log "Install rpmbuild"
    dnf install -y rpm-build which createrepo bc git gpg rpm-sign

    SPEC_FILE="$( ls *spec 2> /dev/null ; true )"
    SPEC_IN_FILE="$( ls *spec.in 2> /dev/null ; true )"
    if [ -z "$SPEC_FILE" -a -n "$SPEC_IN_FILE" ]; then
        create_spec
        dnf builddep -y /build-tar/*spec
    else
        log "Install Build Dependencies"
        dnf builddep -y /source/*spec
    fi

    RELEASE=$( create_build_nr )
    log Replacing build release: $RELEASE
    TAR_FILE="$( ls *.tar.* ; true )"
    if [ -z "$TAR_FILE" ]; then
        log "Tar file does not exist, preparing tar folder"
        mkdir -p /build-tar
        dnf install -y rsync
        rsync -a /source/ /build-tar
        pushd /build-tar

        if [ -e "configure.ac" ]; then
            log "Creating tar with auto tools"
            dnf install -y automake libtool autoconf-archive
            ./gen-auto.sh
            ./configure
            for i in /build-tar/*spec ; do
                log "Setting release $RELEASE in $i"
                sed -i "s/^Release: .*/Release: $RELEASE/" $i \
                    || error "No 'Release:" found in spec file
            done
            make dist
        else
          log "Creating tarfile"
            for i in /build-tar/*spec ; do
                log "Setting release $RELEASE.$PLATFORM in $i"
                sed -i "s/^Release: .*/Release: $RELEASE.$PLATFORM/" $i \
                    || error "No 'Release:" found in spec file
            done
          TAR_FILE=$( rpmspec -P /build-tar/*spec | awk '/Source0:/ { print $2; }' )
          PKG_NAME=$( rpmspec -P /build-tar/*spec | awk '/Name:/ { print $2; }' )
          PKG_VERSION=$( rpmspec -P /build-tar/*spec | awk '/Version:/ { print $2; }' )
          log Creating tar file $TAR_FILE
          tar -czf $TAR_FILE \
            --transform "s/^/$PKG_NAME-$PKG_VERSION\\//" \
            $( git ls-tree -r --name-only HEAD )
        fi
        popd
    fi
elif [ "$family" == "suse" ]; then
    zypper install -y rpm-build gawk
    zypper install -y $( rpmbuild -td *gz 2>&1 | awk '/is needed/ { print $1; }' )
elif [ "$family" == "debian" ]; then
    apt update
    apt install -y dh-make devscripts
fi

TAR_FILE=$( ls -1 /source/*tar.gz /build-tar/*tar.gz 2>/dev/null | head -1 ; true )

log Build RPM
TMP_TPM_DIR=/tmp/rmps
mkdir -pv /tmp/rmps
rpmbuild -tb $TAR_FILE --define "_rpmdir $TMP_TPM_DIR"

log "Find key \"$SIGN_FULL_NAME\" in $GNUPGHOME"
KEY_ID=$( gpg --list-key "$SIGN_FULL_NAME" | grep -Ev "^[a-z]{3} " )
echo "Found key with ID: $KEY_ID"

log "Signing rpms"
for rpm in $( find $TMP_TPM_DIR -name "*rpm" ) ; do
    echo "  Signing $rpm..."
    rpmsign \
        --addsign \
        --define "_gpg_name $KEY_ID" \
        --define "_gpg_sign_cmd_extra_args --batch --passphrase=$SIGN_PASSPHRASE --pinentry-mode=loopback" \
        $rpm
done

log "Copy RPMs to $RPM_DIR"
rsync -av $TMP_TPM_DIR/ $RPM_DIR

log Updating repo $RPM_DIR
createrepo $RPM_DIR

log "Signing $RPM_DIR/repodata/repomd.xml"
gpg --detach-sign --batch --yes --passphrase $SIGN_PASSPHRASE --armor $RPM_DIR/repodata/repomd.xml

KEY_FILE="$RPM_DIR/RPM-GPG-KEY-${SIGN_FULL_NAME//[ _]/-}"
log "Export public key to $KEY_FILE"
gpg --export -a $KEY_ID > $KEY_FILE
