# WinQ4

WinQ4 applies selectable settings and installs applications after a Q4OS Trinity installation with the Pure profile. Choose the changes you want, review what they will do, then apply them from your Trinity account. The setup wizard uses the active GTK theme for buttons, menus, dialogs, and text, and the active Trinity style for window decorations, scrollbars, and the progress bar. Q4OS palette changes also update the GTK controls while the setup wizard is open.

The Windows XP Luna preset uses the official XPQ4 installer and applies the Q4OS panel icon, Euphoria screen saver, 1.00 scaling, and Redmond splash. It removes the bundled Desktop Access and Konqueror buttons when applying Luna. Other choices cover applications and their defaults, shortcuts, development tools, and system recovery.

Expand a branch in the feature tree and use the menu beside a feature to choose its action. The whole-feature install option selects eligible choices in that branch. The unavailable option clears pending branch choices, and can remove a supported installed app when used on its own row. App removals keep settings and data. The wizard shows live operation output while it applies your choices.

## Installation

Install the WinQ4 Debian package and open WinQ4 from the application menu. Select **Windows XP Luna desktop preset** under Appearance to configure XPQ4. WinQ4 asks for administrator approval once per run when system changes need it. Sign out and back in to see the scaling and splash changes.

See [development and package building](dev/README.md), [configuration maintenance](data/README.md), and [test coverage](tests/README.md).

WinQ4 is available under the [BSD Zero Clause licence](LICENSE). External projects and bundled recovery components retain their own licences.
