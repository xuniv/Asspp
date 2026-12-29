#!/bin/bash
set -euo pipefail
check_repo_dir=$(cd "$(dirname "$0")/../.." && pwd)
check_dir=$(mktemp -d)
trap 'rm -rf "$check_dir"' EXIT
cd "$check_repo_dir"
swiftc Asspp/Backend/AppStore/StoreProtocol.swift \
    Asspp/Backend/AppStore/StoreAuthenticationProtocol.swift \
    Asspp/Backend/Installer/InstallationProtocol.swift \
    Asspp/Backend/Installer/LocalCertificate.swift \
    Asspp/Backend/Installer/OfflineInstallationIdentity.swift \
    Asspp/Backend/Downloader/DownloadVersion.swift \
    Asspp/Backend/Installer/StorePurchase.swift \
    Asspp/Backend/Installer/IPAUpdate.swift \
    Asspp/Backend/Installer/PairingFile.swift \
    Resources/Tests/PairingFileChecks.swift \
    Resources/Tests/IPAUpdateChecks.swift \
    Resources/Tests/AuthenticationInstallerChecks.swift -o "$check_dir/checks"
"$check_dir/checks" "$check_dir"
# Check the actual bundled chain, hostname, expiry, EKU and leaf/private-key pair.
cert_dir=Certificates/localhost.qaq.wiki
openssl verify -purpose sslserver -verify_hostname app.localhost.qaq.wiki \
    -CAfile "$cert_dir/rootCA.pem" "$cert_dir/localhost.qaq.wiki.pem"
openssl x509 -checkend 2592000 -noout -in "$cert_dir/localhost.qaq.wiki.pem"
openssl x509 -in "$cert_dir/localhost.qaq.wiki.pem" -pubkey -noout > "$check_dir/certificate.pub"
openssl pkey -in "$cert_dir/localhost.qaq.wiki-key.pem" -pubout > "$check_dir/server.pub"
cmp "$check_dir/certificate.pub" "$check_dir/server.pub"
if [ "$(uname -s)" = Darwin ]; then
    /usr/bin/python3 Resources/Tests/LocalizationChecks.py \
        Asspp/Backend/AppStore/StoreAuthenticationProtocol.swift \
        Asspp/Backend/AppStore/StoreAuthenticator.swift \
        Asspp/Backend/StoreRuntime/StoreRuntime.swift \
        Asspp/Backend/Installer/InstallationProtocol.swift \
        Asspp/Backend/Installer/LocalCertificate.swift \
        Asspp/Backend/Installer/OfflineInstallationIdentity.swift \
        Asspp/Backend/Installer/IPAUpdate.swift \
        Asspp/Interface/Download/InstallationMethod.swift \
        Asspp/Interface/Download/IPAUpdateView.swift \
        Asspp/Interface/Download/ImportIPAView.swift \
        Asspp/Interface/Download/InstallerView.swift \
        Asspp/Backend/UnfairPlay/UnfairPlayRuntime.swift \
        Asspp/Interface/Download/UnfairPlayModelsView.swift \
        Asspp/Interface/Download/UnfairPlayResultView.swift \
        Asspp/Interface/Download/UnfairPlaySection.swift
fi
