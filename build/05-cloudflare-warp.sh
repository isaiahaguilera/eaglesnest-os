#!/usr/bin/bash

set -eoux pipefail

###############################################################################
# Cloudflare WARP Install + Gateway Cert Trust
###############################################################################
# Installs the Cloudflare One Client (WARP) for network-level filtering via
# Cloudflare Zero Trust Gateway, and installs the org's Gateway root CA
# certificate into the system trust store so TLS decryption works without
# browser warnings.
#
# Enrollment is interactive (post-install, per-laptop):
#   sudo warp-cli teams-enroll <team-name>
#   warp-cli connect
# Switch lock, auto-connect, and service mode are managed via Cloudflare
# Zero Trust Device Settings Profiles (dashboard), not via MDM. No mdm.xml
# is shipped so the team name never gets baked into a public image.
###############################################################################

echo "::group:: Install Cloudflare WARP"

# Import Cloudflare's package signing key (refreshed 2025-09-12)
rpm --import https://pkg.cloudflareclient.com/pubkey.gpg

# Add Cloudflare WARP RPM repository
# The repo's baseurl uses $releasever, so it serves native Fedora builds
# (e.g. cloudflare-warp-*.fc44) that depend on webkit2gtk4.1 and resolve
# cleanly with dnf. (Older CentOS 8 builds needed a download + rpm --nodeps
# workaround for webkit2gtk3; that is no longer required.)
curl -fsSL https://pkg.cloudflareclient.com/cloudflare-warp-ascii.repo \
    -o /etc/yum.repos.d/cloudflare-warp.repo

# Cloudflare adds a new Fedora version months after its release. Until it does,
# use the Fedora 44 package: it installs and its programs start on Fedora 45
# (tried 2027-01-02), though Cloudflare doesn't list that as supported. Only a
# 404 means "not published yet"; any other error stops the build, so a server
# problem can't quietly pick the older package. Once Cloudflare publishes this
# image's version, the build switches to it by itself.
WARP_FALLBACK_RELEASE=44
FEDORA_RELEASE="$(rpm -E %fedora)"
REPOMD_URL="https://pkg.cloudflareclient.com/rpm/${FEDORA_RELEASE}/repodata/repomd.xml"
REPOMD_STATUS="$(curl -sSL --retry 3 -o /dev/null -w '%{http_code}' "${REPOMD_URL}")"
case "${REPOMD_STATUS}" in
    200) ;;
    404)
        echo "No WARP package for Fedora ${FEDORA_RELEASE} yet, using Fedora ${WARP_FALLBACK_RELEASE}'s"
        sed -i "s/\$releasever/${WARP_FALLBACK_RELEASE}/g" /etc/yum.repos.d/cloudflare-warp.repo
        grep -q "/rpm/${WARP_FALLBACK_RELEASE}\$" /etc/yum.repos.d/cloudflare-warp.repo
        ;;
    *)
        echo "Unexpected answer from Cloudflare's package server: HTTP ${REPOMD_STATUS}" >&2
        exit 1
        ;;
esac

# -y is required: the repo has repo_gpgcheck=1, and dnf5 prompts to import the
# repo metadata key. Without -y the prompt is declined in CI and the repo
# fails to load ("Signing key not found").
# Use dnf5 install rather than rpm -i: the package's scriptlets call
# systemctl daemon-reload/restart, which fail in a container build. dnf5
# reports those as warnings; rpm -i exits non-zero and aborts the build.
dnf5 install -y cloudflare-warp

# Repos don't work at runtime in bootc images — remove after install
rm -f /etc/yum.repos.d/cloudflare-warp.repo

# Disable the GUI tray applet's XDG autostart — we manage WARP via
# warp-cli + dashboard policies, not the tray applet.
rm -f /etc/xdg/autostart/cloudflare-warp*.desktop \
    /etc/xdg/autostart/warp-taskbar*.desktop

echo "::endgroup::"

###############################################################################
# Install Cloudflare Gateway CA into system trust store
###############################################################################
echo "::group:: Install Cloudflare Gateway CA"

# Both .crt and .pem are copied — Cloudflare ships both formats for compatibility
install -D -m 0644 /ctx/custom/cloudflare/certificate.crt \
    /etc/pki/ca-trust/source/anchors/cloudflare-gateway.crt
install -D -m 0644 /ctx/custom/cloudflare/certificate.pem \
    /etc/pki/ca-trust/source/anchors/cloudflare-gateway.pem

update-ca-trust

echo "::endgroup::"

###############################################################################
# Enable WARP system service at boot
###############################################################################
echo "::group:: Enable warp-svc.service"

systemctl enable warp-svc.service

echo "::endgroup::"

echo "Cloudflare WARP install complete!"
