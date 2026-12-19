## iDevice installs and Files access

- Tap **OTA** or **iDevice** at the top of Downloads to switch installation methods. The same choice appears in **Tools → Installation Settings** and on downloaded and imported IPAs.
- On iOS 17.4 or later, iDevice installs new apps and updates existing apps in place. Asspp checks the installed version before and after transfer, skips downgrades and verifies the installed build. iOS still checks signatures, licenses and compatibility.
- Import this device’s [remote pairing file](https://github.com/claration/Impactor#pairing-file) once after upgrading from 4.6. Asspp saves the file privately on this device, outside backups. You can replace or forget it in Installation Settings. [LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN#download) can now return directly to Asspp.
- **Open Asspp once immediately after upgrading** to move the old download history into private storage. Then open **Files → On My iPhone/iPad → Asspp** to browse Downloads, Imports and Processed. IPAs may include account information. Share them carefully.
- Editing a copy in Files leaves the original intact. Delete the original in Asspp to remove its managed copy. Temporary imports expire after 24 hours or on restart.

Both IPA packages are unsigned. The AltStore source is https://xuniv.github.io/alt/source.json.
