## Updating an installed app

Choose **Update Installed App** on a downloaded or imported IPA, or after **Download Latest** finishes. Use **Install via OTA** for new installs. If iOS reports that an app with the same bundle ID already exists, keep that app on your device.

- **Update with This IPA** uses the paired device’s Upgrade service on iOS 17.4 or later. Select this device’s remote pairing file and connect LocalDevVPN with its default settings. The file stays in memory until forgotten or the app exits. Never share it.
- Asspp checks the installed version before and after transferring the original IPA, skips downgrades and confirms the installed build after the update. iOS still enforces signature, license and compatibility checks.
- You can also open the app’s App Store listing or share the IPA to a Mac for Apple Configurator. [LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN#download) is no longer listed for new App Store users.

Both IPA packages are unsigned. The AltStore source is https://xuniv.github.io/alt/source.json.
