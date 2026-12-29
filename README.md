# Asspp

**The Ultimate Multi-Region App Store Manager.**

Asspp is a powerful client designed for users who need to manage **multiple Apple IDs** across **different countries and regions**. Switch stores instantly, download apps from anywhere, and manage your IPA library—all without logging out of your device.

[简体中文 🇨🇳](./Resources/i18n/zh-Hans/README.md)

![Preview](./Resources/Screenshots/Apptisan_Asspp.png)

## ✨ Why Asspp?

- **🌍 Multi-Region Access**: Browse and search the US, Japan, China, or any other App Store region seamlessly. No more switching system accounts just to check an app.
- **👥 Multi-Account Support**: Add unlimited Apple IDs. Asspp automatically uses the correct account for the store you are browsing.
- **📦 IPA Management**: Download official, signed IPAs directly from Apple's servers for backup or sideloading.
- **⏪ History Versions**: Need an older version of an app? Asspp makes it easy to find and download previous releases.
- **📱 Cross-Platform**: Native experience on both **iOS** and **macOS**.

## 📥 Installation

### iOS

#### Option 1: Auto-Build & Sign (Recommended)

Fork this repository to automatically build and sign the app with your own developer certificate. This gives you a permanent **OTA installation link** that stays up-to-date with the latest changes.

👉 **[Setup Guide](./Resources/Document/FORK_AUTOBUILD_GUIDE.md)**

#### Option 2: Manual Install

1.  Download the latest `.ipa` from [Releases](https://github.com/Lakr233/Asspp/releases).
2.  Sign and install using your preferred tool (e.g., SideStore, AltStore, TrollStore, or other signing service).

### macOS

1.  Download the latest `.zip` from [Releases](https://github.com/Lakr233/Asspp/releases).
2.  Unzip and move `Asspp.app` to your Applications folder.
3.  **First Run and Trusting the App (Recommended)**:
    1.  Try double-clicking to open the app. If you see "App can’t be opened because the developer cannot be verified" or a similar message:
        - In Finder, locate `Asspp.app`, **Control-click** (or right-click) the app and choose **Open**, then click **Open** again in the dialog. This will create a one-time trust exception for the app.
    2.  If Control-clicking does not work or the app is still blocked:
        - Open **System Settings** -> **Privacy & Security** (or System Preferences -> Security & Privacy on older macOS). In the General/Security section, look for the blocked app and click **Open Anyway** or **Allow**. You may need to enter an administrator password.
    3.  Recommendation: Download from this repository's Releases and verify the release details to ensure the source is trusted before trusting and opening the app.

    > These steps follow macOS Gatekeeper practices and help minimize security risks while allowing you to run unsigned or self-signed apps.

## 🛠 Requirements

- **iOS**: iOS 17.0 or later.
- **macOS**: macOS 15.0 or later.
- **Apple ID**: Required to communicate with App Store APIs.

## 🚨 Special Notice

Asspp utilizes the same underlying communication protocol as `ipatool`. According to community speculation (unverified), previous outages of this protocol were likely caused by:
1. Widespread usage triggering Apple's risk control mechanisms.
2. Protocol modifications following the patching of an iCloud security vulnerability.
3. Adjustments to Apple's front-end gateways, which now enforce stricter traffic allocation and request validation.

Given the increasingly strict management of these APIs, **if the protocol becomes invalid again in the future, this project may not be able to provide further fixes.**

**⚠️ Important Security Warnings:**
1. **Protect your GUID:** Please treat your device GUID as a highly sensitive password. Never share or leak it to anyone.
2. **Do NOT use your primary Apple ID:** We strongly advise using a secondary or burner account with this tool. If your account is banned by Apple, it could potentially result in an unremovable Activation Lock on your device (while there are no confirmed cases of this happening yet, we cannot make any guarantees).

## ⚠️ Disclaimer

This project is for educational and research purposes only. It is not affiliated with Apple Inc. Use at your own risk.

## 🥰 Acknowledgments

- [ipatool](https://github.com/majd/ipatool)
- [ipatool-ios](https://github.com/dlevi309/ipatool-ios)
- [localhost.direct](https://get.localhost.direct/)

_`ipatool-ios` and `localhost.direct` are no longer used in the project._

## 📄 License

MIT License. See [LICENSE](./LICENSE) for details.

## Sponsor

[LookInside](https://lookinside-app.com/) helps you inspect a running iOS or macOS app UI from your Mac.

---

Copyright © 2025 Lakr Aream. All Rights Reserved.

<img src="./Artworks/fable5.jpg" alt="Fable 5 Verified" width="240">

## Fork fixes: authentication, certificates, and IPA import

For a new install via OTA, installing the CA profile and enabling **full trust** are separate iOS steps. Asspp checks system trust before launching OTA installation and never disables TLS verification.

The fork keeps only build, protocol/installer checks, and unsigned release workflows. Unsigned artifacts contain no personal signing team or provisioning profile. The bundled local TLS leaf key is required for the on-device HTTPS server; no CA private key is included.


### Client-side Store runtime (fork)

This fork runs the pinned modern ipatool implementation as a native library with an ARM64 interpreter. Authentication, machine provisioning and Store downloads execute on the device, on a background queue. No hosted authentication server, jailbreak or native JIT entitlement is required. Account state stays in Keychain, and packaged public Apple images are hash-verified before use. Sign in to existing accounts again after upgrading from the legacy protocol.

Builds require `bash Resources/Scripts/prepare.store.runtime.sh` before Xcode. For iOS, also run `bash Resources/Scripts/prepare.device.runtime.sh` to verify and prepare the static [idevice](https://github.com/jkcoxson/idevice/releases/tag/v0.1.68) libraries. The unsigned iOS release script runs this second step automatically. The Store preparation script pins the shared runtime's exact source revision and prepares `NativeRuntime/AssppStoreRuntime.xcframework` plus the public images in `StoreRuntime.bundle/assets`. CI runs actual guests through the native C ABI on macOS and the iOS simulator before packaging the unsigned app.

The normal IPA includes the app's localizations. `Asspp-AltStore.ipa` is an English-only variant for https://xuniv.github.io/alt/source.json and passes that source's existing publication gate. Installing App Store IPAs through the local OTA installer requires installing its CA profile and enabling full certificate trust in iOS Settings.

## Installing and updating apps on iPhone and iPad

Select **OTA** or **iDevice** in **Tools → Installation Settings** or on a downloaded or imported IPA. The button at the top of Downloads switches the same saved preference. OTA uses the selected local domain and trusted CA. If iOS reports a duplicate bundle ID, keep the existing app and choose **Update Installed App**.

1. On iOS 17.4 or later, choose **iDevice** and import the [remote pairing file for this device](https://github.com/claration/Impactor#pairing-file). Import it once after upgrading from 4.6. Asspp validates the file before replacing its saved copy at `Library/Application Support/Asspp/Pairing/pairingFile.plist`. This file uses complete file protection and is excluded from backup. **Forget Pairing File** removes the saved copy. Protect your original like a password.
2. Use [LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN#download) with its default settings. Asspp can open the VPN app and check the local connection when you return. The callback carries no pairing or account data. LocalDevVPN is no longer available to new App Store users.
3. Choose **Install via iDevice → Install or Update**. Keep Asspp open and leave space for a staging copy. Asspp checks the installed version, sends the IPA in 1 MiB chunks and checks again before requesting a new installation or an in-place upgrade. It then verifies the installed build. **Update Installed App** only updates apps already on the device.

iOS verifies signatures, licenses and compatibility. Back up important data before updating. You can also use **Open in App Store** for eligible updates or share the original IPA to a Mac for Apple Configurator.

### App Store updates after installation

For an IPA downloaded in Asspp, **Install via iDevice** supplies the original download’s purchase information to the device installation service. The approach follows [iPadn’s installation and record checks](https://github.com/mengangs/ipadn/tree/4df8790ab3a3f4217b14637580f59dc459c349b3/iPadn-iOS). Asspp builds an in-memory `iTunesMetadata` installation option from the matching private download, including its numeric Store item and account IDs, storefront and `com.apple.iTunesStore.downloadInfo`. This leaves the saved IPA and its copy in Files unchanged. Imported files use their own embedded information. Asspp never assigns the current account to an import.

- **Check App Store Record** reads the installed version, build and purchase record for this app only. **Purchase Record Found** indicates that iOS returned a matching Store item and download record. iOS may omit this metadata, in which case Asspp cannot verify recognition.
- For an existing OTA installation, open the same downloaded IPA, check its record and choose **Restore App Store Record** if offered. Confirm the in-place reinstall after backing up important data. The version and build must match exactly. A conflicting Store item or account stops the operation. Use **Install or Update** with a newer IPA instead if the installed version is older.
- Enable **App Updates** in the device’s App Store settings. Apple decides which updates are eligible and when to install them. An app purchased in a different country or with another Media & Purchases account may still require that account. OTA installation links cannot supply this iDevice option.

## Files on iOS

Open Asspp immediately after upgrading so it can move the old library and download history out of Documents. Until that first launch, avoid sharing the old Asspp folder. In **Files → On My iPhone/iPad → Asspp**, open **Downloads**, **Imports** or **Processed**. Copies use bundle IDs and versions. IPAs may include account information. Only share files with trusted recipients.

Changes made in Files leave the private installation sources intact. Use **Tools → Refresh IPA Files** to recreate missing copies. To remove a managed IPA, delete it in Asspp. Files that you edited or renamed remain yours to manage. Imported IPAs expire after 24 hours or at the next app launch. The system may need additional storage to create copies.
