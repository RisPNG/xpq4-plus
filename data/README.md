# Setup data

The catalogue defines the choices, their prerequisites, and the operations used to check and apply them. The upstream manifest records the downloads WinQ4 verifies before applying a choice. Configuration payloads contain the settings to merge into the user's existing files.

## Desktop

The Windows XP Luna preset installs XPQ4 through the Q4OS installer when needed and selects the Luna style by its native identifier. WinQ4 then sets the Q4OS panel menu icon, Euphoria with Random setup, automatic start after 30 minutes, the selected lock preferences, 1.00 scaling, and the Redmond splash. Reapplying the preset after Luna is selected repairs the requested preferences without reapplying the whole theme.

The shortcut choices register native Trinity Input Actions. Super+B and Super+T follow the chosen browser and terminal. Super+E opens the Trinity system view. CopyQ, Smile, and the DDC/CI controls have their own shortcuts. Monitor controls require a monitor with accessible DDC/CI and a new login after account access changes. The two actions zero or restore the supported controls, with contrast set to 75% on restore.

The account file association choices update both the desktop's native preferences and XDG associations for applications that read them. qView opens images by default when selected, while nomacs can be used for basic photo editing. The mpv choices apply the existing ModernZ and thumbfast preferences and set mpv as the video and audio handler when selected.

## Software and system

Flatpak applications install from Flathub for the current account. Removal is limited to per-user Flatpak apps and fixed Debian app groups explicitly marked `removable` in the catalogue. Flatpak removal keeps app data and runtimes. Debian removal uses dpkg's dependency checks for the listed packages and keeps package configuration files. The font choice uses the available APT packages matching the fonts-* prefix and skips Recommends and Suggests. Vivaldi and Visual Studio Code use their upstream signed APT sources. Account installations and the stored shortcut and history helpers continue to work after a temporary WinQ4 session ends.

The Firefox and Vivaldi preferences change the managed parts of the existing profiles. Close a browser before applying its preferences when requested. Existing personal profile data and unrelated application settings are retained.

Passwordless administration is a separate system choice for members of the sudo group. The Git credential choice uses Git's local plaintext credential store. The review screen identifies these effects before applying them.

Timeshift in Btrfs mode requires root and home subvolumes on the same filesystem. The GRUB snapshot preview also requires /boot inside the root subvolume and an existing GRUB installation. The snapshot preview covers the root filesystem. Files on separately mounted filesystems remain writable. Timeshift handles permanent restoration.
