<p align="center"><img src="assets/q4os-logo.webp" width="96" height="96" alt="Q4OS logo"></p>
<h1 align="center">XPQ4+</h1>

XPQ4+ is an opinionated setup for Q4OS Trinity. I built it around the Windows XP Luna desktop and the apps, shortcuts, and defaults I use. Start with the Q4OS Pure profile, then pick the parts you want.

![XPQ4+ setup wizard showing the feature tree and the selected feature's details](assets/screenshots/setup.png)

## Install

1. Install Q4OS 6 Trinity on a 64-bit PC and choose the **Pure** desktop profile.
2. Download the `winq4_*_amd64.deb` package. [GitHub releases](https://github.com/RisPNG/xpq4-plus/releases/latest)
3. Open a terminal in the download folder and install the package. Replace `VERSION` with the version in the downloaded filename.

   ```sh
   sudo apt install ./winq4_VERSION_amd64.deb
   ```

4. Open **XPQ4+** from the Start menu. Use the menu beside each feature or group to choose an action, then select **Next** to review your changes. Choose **Apply changes** when you are ready. XPQ4+ asks for administrator approval once when the plan needs it.

![XPQ4+ review page showing the changes and files for one selected feature](assets/screenshots/review.png)

## What you can set up

- **Desktop.** Apply Windows XP Luna, pick fonts and a screen saver, and set shortcuts such as Super+D to show the desktop on the monitor under your pointer. Sign out and back in after applying the Luna preset to load the scaling and splash settings.
- **Apps and defaults.** Choose the apps you want and set defaults for browsing, files, media, and the terminal. The Vivaldi option changes the **Web Browser** entry in the Start menu, and **StatusNotifierItem support in the system tray** shows tray icons from Electron apps and other StatusNotifierItem clients.
- **Files and terminal.** Use Nautilus with image and video thumbnails. With **Actions for Nautilus** applied, press Ctrl+L and enter `$ ls` to run `ls` in the current folder through Black Box. The Bash setup shows Fastfetch when you open an interactive terminal.
- **Development and recovery.** Set up shell and development tools, or configure Btrfs snapshots on a compatible installation.

## Extra

The full-size Linus image was fetched directly from the Linus Tech Tips video and upscaled with waifu2x. [linus.png](assets/linus.png), [source video](https://youtu.be/mfv0V1SxbNA)

## Development and licence

Build and test instructions are in the [development guide](dev/README.md). The XPQ4+ code uses the [BSD Zero Clause licence](LICENSE). Third-party assets and bundled components retain their original terms.
