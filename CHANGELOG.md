# Changelog

<!-- markdownlint-disable MD024 -->

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.3.2] - 2026-12-24

### Added

- **Update notifications.** Start n8n shows a message when a new version of n8n or of the installer is available, at most once a day. Updates are not installed automatically. If the check fails, the reason is shown. To disable the check, clear "Check for updates when n8n starts" in the installer, or set `N8N_CHECK_UPDATES` to `0` in the settings file.
- **Update and repair.** The installer detects existing installations and offers "Update n8n", or "Repair n8n" if the latest version is already installed. The install option, folder, port, settings, workflows and credentials are preserved. If there are several installations, the first page lists them for selection.
- **Automatic backups.** Before every change to an existing installation, the installer stops n8n and creates a backup, for all install options. A backup contains the n8n data with the encryption key and the settings file, and is stored in the folder `backups` in the installation folder. Each backup is verified, and the last three are kept.
- **Automatic rollback.** The installer verifies that the new version of n8n starts. If it does not, the installer restores the previous version and its data, and shows the error message of n8n.
- **Move to Docker.** Migrates an installation without Docker to Docker, including workflows, credentials, executions and settings. Scheduled workflows run at the same times as before. The previous installation is removed after n8n has started in Docker. Its data is not deleted. If Windows forwards the port of n8n to WSL2, the installer removes the port forwarding, and n8n remains accessible from other devices. In Docker, `localhost` refers to the container. After the migration, the installer lists such addresses in the workflows and updates the selected ones. It also lists workflows that may require changes, for example because they use files on the computer.
- **Upgrade to n8n v3.** Upgrades n8n v2 in Docker to n8n v3. The latest version of n8n v2 is required first, because its Migration Report lists the workflows that must be changed. The installer asks for confirmation, creates a backup, and rolls back to n8n v2 if n8n v3 does not start. Two defaults of n8n v2 are preserved: unverified community nodes are allowed, and the time limit for Code nodes is 5 minutes. Custom values for these settings are preserved as well. n8n does not support a direct upgrade from n8n v1 to n8n v3. For n8n v1, the installer offers to install n8n v2 first. The upgrade to n8n v3 is available after that.
- **Restore a backup.** Restores the workflows, credentials, executions, settings and n8n version of a selected backup, for all install options. The current installation is backed up first, and is restored if the n8n version of the backup does not start. A backup created before "Move to Docker" also restores the previous install option. The data in Docker is not deleted. If the backup would replace another npm global install or another n8n in WSL2, the installer asks for confirmation and backs up that n8n first.
- **Python in Code nodes.** With Docker, Code nodes support Python. They run in a second container, the task runner that n8n provides for this purpose.
- **n8n settings.** A new Start menu entry opens the settings file of n8n in Notepad, for all install options. Changes take effect when n8n is started again. For Docker, the settings file is new. It is named `.env`.
- **n8n files.** A new Start menu entry opens a folder that workflows can read and write, for all install options.
- **n8n Assistant sandbox.** A new option on the page "Docker Settings" of a custom install. The n8n Assistant creates workflows from text input, and n8n requires a sandbox for the code that it generates. The option is off by default. The page shows the security warning of n8n and the resource requirements, including the download size. n8n is installed first and is not affected if the sandbox does not start. In this case, the last page shows the reason. Updates include the sandbox, and clearing the option removes it. An AI model is also required, which is added in n8n under Settings > Assistant.
- **Required components.** The installer installs and configures the software that n8n requires. Previously, it only showed what was missing. A new page shows the status of each component:
  - **Docker Desktop:** the installer downloads the latest version, verifies its digital signature and installs it. It also starts Docker Desktop, switches it to Linux containers, and updates a version that does not include Docker Compose.
  - **WSL2:** the installer installs or updates WSL2 if Docker Desktop or the install option WSL2 requires it. After the restart of Windows, the installation continues automatically.
  - **Linux distribution:** if no Linux distribution is installed in WSL2, the installer installs Ubuntu and creates a Linux user with the name of the Windows user. If the distribution of a backup no longer exists, the installer installs it again when the backup is restored.
- **Docker Desktop is started automatically.** "Start n8n" and the uninstaller start Docker Desktop if it is not running, and wait until it is ready. Previously, they showed an error message.
- **Failed downloads are repeated.** If a download fails, the installer repeats it. If it still fails, the installer shows the reason and offers "Try again". The installation then continues with the same step. Previously, it had to be started again.
- **Installer updates.** If a new version of the installer is available, "Update installer" on the first page downloads it, verifies its checksum (SHA-256) and starts it.
- **Missing installations.** If an existing installation is not found, for example because its drive is not connected, the first page names it and shows what to do. If the folder was moved, select the new location with "Browse". The installer then corrects the shortcuts, the entry in Windows Settings, PATH and the settings files.
- **Items of previous versions.** If containers, images, folders or files of a previous version could not be deleted, for example because they were in use, the installer deletes them at the next update or repair.
- **Update n8n.** A new Start menu entry opens the installer with this installation selected. If a new version of the installer is available, the installer updates itself first.
- **Node.js for WSL2.** If a Linux distribution does not provide a suitable Node.js, for example Alpine Linux, the installer downloads Node.js v24 from nodejs.org to a separate folder in Linux. Only n8n uses it, and the uninstaller removes it. Previously, Node.js had to be installed manually.
- **Internet connection of WSL2.** If an installation fails because Linux has no internet connection, the installer shows this and offers to restart WSL2.
- **WSL2 that does not respond.** The installer waits until WSL2 responds and offers to restart it. Previously, WSL2 could not be selected.
- **Conversion from WSL1 to WSL2.** If the selected Linux distribution uses WSL1, which is slow and unreliable with n8n, the installer offers to convert it to WSL2 in a custom install. A backup of the distribution is created first and deleted after the conversion. If the distribution cannot be started after a failed conversion, the installer offers to restore the backup as a new distribution and to install n8n in it. Previously, the distribution had to be converted manually.
- **Access from other devices with WSL2.** "Allow access from other devices on the network" is now available for WSL2. The installer adds the port forwarding and the Windows Firewall rule and tests the connection. The uninstaller removes both. Previously, the port forwarding had to be set up manually.
- **Settings file for WSL2.** WSL2 installations now have the settings file `n8n-env.cmd`. An update moves custom settings from the top of `start-n8n.cmd` to this file.
- **Read me.** The Read me in the Start menu describes how to update n8n, and that n8n must be stopped before its data is copied. For installations without Docker, it lists the known limitations: n8n v3 and Python in Code nodes are not available.
- **Unverified community nodes.** A new option "Allow unverified community nodes", for all install options. These nodes are not reviewed by n8n. The default corresponds to the default of n8n: on for n8n v2, off for n8n v3. Updates preserve the current setting.
- **Programs in use.** Setup names the program that uses a port or a file and can close it.
- **Windows Firewall.** Setup adds the Windows Firewall rule that access from other devices requires, and the uninstaller removes it.
- **n8n started as administrator.** Setup can stop n8n if it was started as administrator.
- **Tooltips.** Options, settings and status messages have tooltips with further details, including options that are not available.
- **Silent install switches.** `/CHECKUPDATES=0` disables the update check, `/UNVERIFIEDNODES=1` or `0` sets the option for community nodes, `/SANDBOX=1` or `0` installs or removes the n8n Assistant sandbox, `/BACKUP=0` skips the backup, and `/TZ=` sets the time zone for all install options.

### Changed

- **Names of the install options.** The install options are now called Docker, npm folder install (previously "Windows, in a folder of its own"), npm global install (previously "Windows, for this user account") and WSL2 (previously "Linux inside Windows (WSL2)").
- **Texts.** All texts of the installer, the uninstaller, the start and stop windows and the Read me were revised. In the Start menu, "Open n8n in my web browser" is now "Open n8n", and "The n8n folder" is now "Installation folder". The title bar of the installer and the entry in the list of installed apps now show its name, n8n Windows Community Installer.
- **Version numbers.** The installer shows the version number of n8n before the installation, for example "n8n version 3.7.6", for all install options. If it cannot be determined, for example without an internet connection, the pages show the major version, for example "n8n v3".
- **File name.** The installer is now named `n8n-Windows-Community-Installer.exe` (previously `n8n-Installer.exe`). Download links with the previous name only work for the files of earlier releases.
- **Docker is recommended,** because n8n v3 is available for Docker only. The first page offers two express installs: Docker installs n8n v3, and npm folder install installs n8n v2 without prerequisites. If the computer does not support Docker Desktop, the page shows the reason and what to do.
- **Docker Compose.** n8n in Docker now runs with Docker Compose. The installation folder contains `compose.yml`. Custom folders, ports and containers can be added in `compose.override.yml`, which updates do not change. Docker installations of earlier installer versions are migrated to Docker Compose by the first update. Workflows, credentials, settings, folders, ports and networks are preserved. Containers that were created manually can be migrated in the same way, after confirmation. If the workflows are stored only inside the container, the installer copies them to a Docker volume.
- **Download progress.** The installer shows the progress of Docker downloads. Previously, it only showed that the download takes a few minutes.
- **n8n v3 by default.** New Docker installations install n8n v3 instead of n8n v2. n8n v2 is available in a custom install or with `/DOCKERVERSION=2`, and is supported until at least December 1, 2027.
- The page "Select Install Option" states that n8n v3 requires Docker and that the other install options install n8n v2.
- **Node.js v24.** npm folder install, npm global install and WSL2 use Node.js v24 instead of Node.js v22 and install the latest version of n8n v2 (version 2.50.20 as of this release). The latest version that supports Node.js v22 is n8n version 2.35.7, which does not include the security fixes of later versions. Workflows, credentials and settings are preserved when an existing installation is updated:
  - **npm folder install:** includes Node.js v24. Node.js and n8n are reinstalled. The previous files are deleted when the installation is complete, and are restored if it fails.
  - **npm global install:** the installer installs Node.js v24 if it is missing, and replaces any other version. The page shows this before the installation, and Windows prompts for administrator rights. With nvm for Windows, Node.js v24 is installed next to the other versions, and the n8n that the installer previously installed there is removed. Node.js v24 remains installed if n8n is uninstalled.
  - **WSL2:** the installer installs Node.js v24. Without nvm, it replaces an older version of Node.js in Linux. With nvm, it is installed next to the older version, and the n8n that the installer previously installed there is removed.
- If Node.js cannot be installed in WSL2, the message shows how to resolve the problem in addition to the error.
- For installations without Docker, the installer shows a warning if less than 4 GB of disk space is available (previously 2 GB). This amount is required during the installation.
- New installations without Docker use the time zone of the computer for scheduled workflows. Previously, they used the n8n default (America/New_York). Existing installations keep this time zone, so that the times of scheduled workflows do not change. The Read me shows which line of the settings file to change.
- "Stop n8n", the installer and the uninstaller wait up to 40 seconds for running workflows. Previously, Docker stopped n8n after 10 seconds, and the installer and the uninstaller terminated it immediately.
- n8n v3 in Docker is now the stable version instead of a beta version.
- A custom install next to an existing installation suggests a folder, a port and Docker names that are not in use. If the selected folder contains files of another Docker project, the installer suggests a different folder.
- New settings files use `N8N_WEBHOOK_URL`, the new name of `WEBHOOK_URL` in n8n. An existing `WEBHOOK_URL` is preserved, and n8n still supports it.
- In questions where No is the safe answer, No is the default button.
- The installation log contains the free disk space before and after the installation.

### Fixed

- Docker Desktop was not detected if it was installed for the current user only, which is its default since version 4.97.
- Docker Desktop and Node.js were not detected if they were installed while the installer was open. Signing out of Windows is no longer required.
- The uninstaller did not show any progress. It now shows the current file, a progress bar and the completed steps, for all install options. Docker does not report individual files, so the uninstaller shows the container, the image and the volume that are being removed.
- The uninstaller window of an npm folder install did not respond while about 300,000 files were deleted.
- The uninstaller reported that n8n was removed even if this was not complete. It now lists the remaining items with the reason, as reported by Docker, npm, Linux or Windows. n8n stays in the list of installed apps, so that the uninstaller can be run again.
- Uninstalling an npm global install did not stop n8n if it was running.
- The uninstaller did not remove the installation folder if it was empty.
- The installer window did not respond while the files of a failed installation were deleted. It now shows the current file and the progress, and lists files that could not be deleted with the reason.
- The installer window did not respond while Docker, npm, Linux or PowerShell was running and while Node.js was downloaded and extracted, and the log could not be scrolled. The window now responds during the entire installation and shows the elapsed time. The log keeps its scroll position when new lines are added.
- If a file could not be downloaded, for example without an internet connection, the message showed an internal error. It now shows the file and the reason.
- If npm could not install n8n because a package could not be downloaded, the message only showed the last lines of the npm output. It now shows the package and the reason.
- If an update fails, the message shows whether the previous version is still installed, or why it does not start.
- An npm global install ignored the environment variable `N8N_USER_FOLDER` if it was set in Windows. n8n then started without the existing workflows, which were not deleted. New installations now use the data folder from this variable.
- If the n8n data was moved to another folder, the Read me and the uninstaller still showed the default folder. They now show the actual data location, for all install options, and other locations that n8n uses, such as a database or the files of workflows.
- The uninstaller deleted the default data folder of the user account or of Linux even if the installation used a different folder. The default folder can belong to another installation, so it is no longer deleted in this case. Custom data folders are never deleted. The uninstaller shows their location.
- If the data was stored only in the Docker container and not in its volume, uninstalling deleted it even if the data was to be kept. The container is now kept in this case.
- If Windows did not allow the installer or the uninstaller to stop n8n, for example because n8n was started as administrator, they continued while n8n was running. They now show a message and make no changes.
- If another program, such as antivirus software, was using files in the installation folder, the installation failed immediately. The installer now retries for up to one minute. If the files are still in use, the message shows the file or folder and the error message of Windows.
- For an npm global install, npm can leave part of the previous n8n in its folder if another program is using a file in it. The installer and the uninstaller now delete these files, or show what was not deleted and why. Previously, this was only in the log.
- Reinstalling n8n preserved the workflows but not the settings. Changes in `n8n-env.cmd` (WSL2: at the top of `start-n8n.cmd`), such as the port or a web address, were replaced by the default values. The settings file is now preserved.
- An express install did not detect existing installations of this installer with WSL2, npm global install or a custom folder, and installed a second instance.
- An express install replaced n8n v3 in Docker with n8n v2, using the same workflows. An installed n8n v3 is no longer replaced with n8n v2.
- If Docker Hub was not available, the installer could replace n8n with an older version. This now requires confirmation.
- With WSL2, "Start n8n" on the last page of the installer failed with exit code 9009, because the 32-bit Command Prompt cannot find `wsl.exe`. "Start n8n" in the Start menu was not affected.
- With WSL2, "Stop n8n", the installer and the uninstaller did not stop recent versions of n8n.
- With WSL2, n8n could not be installed if the name of the Linux distribution or the home folder contained spaces or special characters.
- With mirrored networking in WSL2, n8n listened on all addresses of the computer even if access from other devices was not allowed. New installations now listen on `127.0.0.1` in this case.
- Reinstalling the same version of an npm folder install did not repair damaged files. "Repair n8n" now reinstalls Node.js and n8n.
- If the folder from which the installer was started, for example Downloads, contained a file named `docker.exe`, the installer ran this file instead of Docker. The installer no longer runs any program from this folder.
- The installer did not recognize some Windows time zones and used UTC for new Docker installations. It now supports all of them.
- If the selected folder contained n8n with a different install option, the installer stated that workflows and settings are preserved. They were not deleted, but the new installation started without them, because each install option uses its own data location. The installer now states this and shows the location of the existing data before it continues. After confirmation, it stops the existing n8n and removes it when the new installation has started. With Docker, "Move to Docker" migrates the data.
- An express install used values that had been entered in a custom install before returning to the first page. It now uses the default settings.
- The summary stated that Node.js will be downloaded even if it was already in the folder.
- The text on the page for the installation folder was cut off.
- In dark mode, long paths and web addresses were cut off in messages. They now continue on the next line.
- The list of installation steps showed control codes such as `[38;5;79m` in the output of other programs.
- In dark mode, the logo had a white background.

## [0.3.1] - 2026-11-05

### Fixed

- Uninstalling one "Windows, for this user account" install no longer removes n8n, or offers to delete the workflows and settings, while another install of that kind still uses them. All such installs share one n8n and one data folder.
- The Linux (WSL2) screens no longer promise "the newest n8n 2.x". They now say what is installed: the newest n8n 2.x that runs on the Node.js there (on Node.js 22 that is 2.35.7).
- The README now says that n8n 3.0 is out as an early test version only; the stable n8n is still 2.x.

### Changed

- The "Windows, for this user account" and Linux (WSL2) ways now need Node.js 22. Node.js 20 is no longer accepted: it is end of life, and on it npm installs n8n 2.8.4 from February 2026. In Linux (WSL2) the installer adds Node.js 22 itself; on Windows, the "in a folder of its own" way brings its own Node.js 22.
- When Docker Hub cannot be reached, the Docker way now falls back to n8n 2.46.6 (was 2.42.5).

## [0.3.0] - 2026-10-09

### Added

- **A real Windows installer, `n8n-Installer.exe`**, in place of the batch file. One window with an **Express** install (Docker when Docker is running, otherwise Windows in a folder of its own) and a **Custom** install, and four ways to run n8n: Docker, Windows in a folder of its own, Windows for this user account, and Linux inside Windows (WSL2). It needs no administrator rights.
- Start menu entries (Start n8n, Open n8n in my web browser, Stop n8n for Docker and Linux, the n8n folder, Read me, Uninstall n8n), an entry in Windows Settings under Apps, and an uninstaller that asks whether to keep your workflows and passwords (it keeps them by default).
- Installing again into the same folder updates n8n and keeps your data. Several installs can live side by side, each in its own folder.
- A silent install for scripts (`/VERYSILENT` with `/METHOD`, `/PORT` and other switches), with exit codes and a log in `%LOCALAPPDATA%\n8n-installer\logs`. Everything is described in `installer/README.md`.
- A way that cannot be used is greyed out, and a highlighted line says why and what to do about it (for example, Docker is not running), using the program's own words. **Check again** asks again.
- When Node.js 22 cannot be added inside Linux (WSL2), the error now shows the real reason (for example, that Linux cannot reach nodejs.org) instead of only "Version '22' not found".
- A checksum of the download in `SHA256SUMS.txt`.

### Changed

- **The old batch installer moved to the `legacy` folder**, together with its README. It is no longer maintained.
- The ways that use npm (Windows in a folder, Windows for this user account, Linux inside Windows) stay on n8n 2.x, because n8n 3.0 stops supporting npm installs. Docker installs the newest n8n 2.x, or the n8n 3 preview if you choose it.
- The installer is built and tested by GitHub Actions, which now starts only when it is run by hand.

## [0.2] - 2026-08-06

### Changed

- **Task Broker port is now derived from the UI port** (`N8N_RUNNERS_BROKER_PORT` = UI port + 1) for global, folder and WSL installs. n8n 2.x runs a second service on port `5679` by default, so two instances could not run at the same time. A WSL install was the worst case: WSL forwards every listener to Windows loopback, so it occupied Windows `5679` and stopped any native install from starting at all. Docker is unaffected, as its broker stays inside the container.
- Generated native start scripts now end with `pause`, so if n8n exits the error stays on screen instead of the window closing instantly.

### Added

- **WSL2 (Windows Subsystem for Linux) Guided Installation (Option 4)**:
  - Guided setup for installing n8n inside a WSL2 Linux distribution, added alongside the existing options 1-3, which are unchanged
  - Multi-distro enumeration via `wsl -l -q` with UTF-16LE decoding, and automatic filtering of system utility distros (`docker-desktop`, `rancher-desktop`)
  - Detection of the distro family and package manager (`apt-get`, `apk`, `dnf`, `pacman`, `zypper`)
  - Applies the same Node.js rule as native installs (`20.19+` or `22.x LTS`); when the distro's Node.js does not match, the installer explains what it found and offers to install Node.js 22 LTS, continue anyway, switch distro, or go back
  - Installs as `root` only when npm's prefix is a system path. If Node.js is managed inside the user's home directory (for example nvm), installation runs as that user so the Node.js tree is never left root-owned
  - npm is reported but never modified, matching the existing npm handling on Windows
  - Native Linux filesystem data storage via `N8N_USER_FOLDER=/home/<user>`, so n8n creates `/home/<user>/.n8n`
  - Generated `start_n8n_wsl.bat` launcher under `%USERPROFILE%\n8n`, with an optional update check
  - Generated `uninstall_n8n_wsl.bat`, tailored to the installation, offering "remove n8n but keep my workflows" or a full removal with an optional Desktop backup and a `DELETE` confirmation. It removes only what the installer created and never touches Node.js, the Linux distribution, or anything else
  - Sets `N8N_LISTEN_ADDRESS=0.0.0.0` inside the WSL virtual machine so the port is published on IPv4 loopback. n8n otherwise binds the IPv6 wildcard, which WSL publishes as `[::1]` only and makes `http://127.0.0.1` fail. The instance stays unreachable from the LAN, since the WSL VM is behind NAT and WSL forwards to Windows loopback only
  - Detection of existing n8n installations inside the selected distribution, with the same `DELETE` overwrite confirmation used by options 1 and 2

## [0.1.7] - 2026-08-02

### Changed

- Capped npm at `10.x`, the version bundled with Node.js 22 LTS. The update prompt now offers the highest supported npm instead of `npm@latest`
- Kept Node.js at `20.19+` or `22.x LTS`. Node.js and npm ship as one package, so allowing a newer Node.js also pulls in a newer npm
- Raised the disk space requirement from 1.2 GB to 2 GB for native installs and added a 3 GB check for Docker installs (reflecting the ~2.5 GB Docker image size)
- Quietened npm output during install and update with `--loglevel=error --no-fund --no-audit`. Deprecation warnings from n8n's dependency tree are no longer shown; errors still are
- Added `N8N_UNVERIFIED_PACKAGES_ENABLED=true` to generated start scripts to allow UI installation of community packages without deprecation warnings
- Added optional execution data pruning variables (`REM set EXECUTIONS_DATA_PRUNE=true`, `REM set EXECUTIONS_DATA_MAX_AGE=168`) commented out in generated start scripts so users can enable pruning if desired
- Added `--restart unless-stopped` flag to Docker container creation for automatic restart on reboot
- Documented `WEBHOOK_URL` and added explicit encryption key backup reminders in generated `README.txt`
- Updated environment variables documentation in `README.md` to reflect all variables configured in `start_n8n.bat`
- Added Security & Task Runner section to `README.md` and generated `README.txt` clarifying single-container/native features and external task runner isolation
- Refined `README.md` layout with a quick navigation bar, installation options comparison table, clean text formatting, step-by-step Docker update instructions, collapsible Troubleshooting & FAQ accordions, and removed outdated roadmap section
- Added n8n 3.0 notice in `README.md` detailing upcoming Docker-only requirement for 3.0 while maintaining 2.x support for native npm installs

### Fixed

- Native installs no longer produce an n8n that cannot start. npm 12 blocks dependency install scripts by default, which left `sqlite3` without its native binary and caused `SQLite package has not been found installed` on startup. The npm cap prevents this, and both install commands also pass `--allow-scripts=sqlite3` for anyone who already upgraded npm independently
- Warning markers now render as `[!]` instead of `[]`. Delayed expansion was consuming the unescaped exclamation mark in all 12 warning messages
- Fixed evaluation of `N8N_INSTALL_TYPE` in batch script so Docker installations properly prompt for custom container name, volume name, and port

## [0.1.6] - 2026-05-01

### Changed

- Updated native installation requirements for n8n 2.x to Node.js 20.19+ or 22.x LTS
- Removed Docker environment flags that conflict with n8n 2.x single-container installs
- Disabled strict settings file permission enforcement in generated native Windows start scripts

### Fixed

- Prevented unsupported Node.js current releases, such as Node.js 25, from reaching native npm installs and triggering `node-gyp` native module builds

## [0.1.5] - 2025-11-28

### Changed

- **Docker timezone auto-detection**: Removed manual timezone prompt, now automatically detects system timezone from Windows and converts to IANA format for Docker
  - Supports 18 common timezone mappings (US, Europe, Asia, Australia, NZ)
  - Falls back to UTC for unmapped timezones
  - One less prompt during Docker installation

### Fixed

- **Global installation path fix**: Start scripts now correctly saved to `%USERPROFILE%\n8n` folder instead of invalid path
- **Docker disk space check**: Skipped for Docker installations (not applicable since data stored in Docker volume)
- **Docker data path display**: Now shows "n8n data will be stored in Docker volume" instead of invalid path message

## [0.1.4] - 2025-11-28

### Added

- **Auto-update check option** for start scripts:
  - Optional prompt during installation to enable update checking
  - start_n8n.bat checks for newer n8n versions on each launch
  - Prompts user before installing updates (Y/N confirmation)
  - Supports both global (`npm update -g n8n`) and folder (`npm update n8n`) installations
  - Docker excluded (uses its own update mechanism)
- **Desktop shortcut creation**:
  - Optional prompt to create desktop shortcut for start_n8n.bat
  - Choice between current user only or all users (Public Desktop)
  - Uses PowerShell to create proper Windows .lnk shortcut

### Fixed

- Fixed encoding issue with checkmark characters in generated start scripts
  - Replaced UTF-8 `✓` with ASCII-safe `[OK]` for batch file compatibility
- Fixed missing closing parenthesis in auto-update version display

### Changed

- Version display in auto-update now uses square brackets `[v1.x.x]` for reliable escaping

## [0.1.3] - 2025-11-28

### Added

- **Pre-installation checks** for better user experience:
  - Port 5678 availability check during prerequisites
  - Disk space check on target drive after path selection (requires 1.2GB+)
  - Existing folder installation detection with overwrite confirmation
  - Existing Docker container detection with option to remove or rename
- Warning reminder during network configuration if port 5678 is in use

### Fixed

- **Critical**: Fixed Docker configuration prompts appearing during folder installations
  - Batch script labels inside `if` blocks were breaking conditional flow
  - Restructured Docker configuration section with proper `goto` skip logic
- Disk space check now correctly checks the target drive (not just C:)

### Changed

- Disk space check moved from prerequisites to after installation path selection
- Folder installation now requires typing "DELETE" to confirm overwrite of existing n8n installation

## [0.1.2] - 2025-11-17

### Added

- **Docker installation support** - Run n8n in Docker containers
  - Docker Desktop detection in prerequisites check
  - Docker as installation option #3 (alongside Global and Folder)
  - Docker configuration prompts: container name (default: n8n), volume name (default: n8n_data), timezone (default: UTC), port (default: 5678)
  - Automatic Docker volume creation for persistent data storage
  - Automatic Docker image pull: `docker.n8n.io/n8nio/n8n`
  - Container startup with proper environment variables and port mapping
  - Complete Docker documentation in generated README.txt
- Simplified network configuration for Docker installations (port-only, localhost assumed)

### Changed

- Prerequisites check now includes Docker status (optional)
- Installation flow supports three installation types: Global, Folder, Docker
- Network configuration adapts based on installation type
- Generated README.txt includes Docker-specific commands and management instructions
- Documentation updated with Docker installation option and usage
- FAQ updated to reflect Docker support availability

### Fixed

- Fixed ERRORLEVEL checking in prerequisites to use delayed expansion (`!ERRORLEVEL!` instead of `%ERRORLEVEL%`)
- Fixed duplicate port prompts in Docker installation flow

### Technical Details

- Docker image: `docker.n8n.io/n8nio/n8n` (official n8n image)
- Environment variables: `GENERIC_TIMEZONE`, `TZ`, `N8N_ENFORCE_SETTINGS_FILE_PERMISSIONS`, `N8N_RUNNERS_ENABLED`
- Port mapping: User-specified host port to container port 5678
- Data persistence: Docker volume mounted to `/home/node/.n8n` in container
- Container verification after startup with 5-second initialization wait

## [0.1.1] - 2025-11-16

### Added

- Informative message showing where n8n will create the `.n8n` data folder
- Clear documentation in README.txt about n8n's automatic `.n8n` folder creation

### Changed

- **BREAKING**: Removed "Quick Install" mode - all installations now use the streamlined installer
- Simplified installation flow from 5 steps to 4 steps
- Data directory is now automatically set based on installation location (no separate prompt)
- For folder installs: data stored in same folder as installation
- For global installs: data stored in `%USERPROFILE%\.n8n`
- Reduced installer size from 888 lines to 739 lines
- Updated README.md to reflect simplified installation process

### Fixed

- **CRITICAL**: Fixed nested `.n8n\.n8n` folder
- Installer now correctly accounts for n8n's behavior of automatically appending `.n8n` to paths
- Users no longer need to manually specify `.n8n` in data paths
- Updated all prompts and documentation to clarify automatic folder creation

## [0.1.0] - 2025-11-16

### Initial Release

#### Added

- Interactive installation wizard with step-by-step guidance
- Two installation modes: Quick Install and Custom Install
- Global npm installation support
- Folder-specific (portable) installation support
- Custom data directory selection
- Network configuration (custom host/IP and port)
- Automatic Node.js and npm prerequisite checking
- Installation verification with proper error handling
- Automatic PATH configuration for folder installations
- Start script generation with configured settings
- Comprehensive README.txt generation in installation folder
- Credits and disclaimer throughout installer and documentation
- Support for Windows 10 and Windows 11

#### Features

- **Quick Install Mode**
  - Fast, one-click installation with sensible defaults
  - Global npm installation
  - Configurable network settings

- **Custom Install Mode**
  - Full control over installation location
  - Choice between global and folder installations
  - Custom data directory
  - Configurable network host and port
  - Automatic PATH setup

#### Documentation

- Complete README.md for GitHub repository
- Installation guide and troubleshooting tips
- FAQ section with common questions
- Security considerations for network configurations
- Links to official n8n resources

#### Known Limitations

- Windows only (PowerShell required)
- No Docker installation support (planned for future release)
- No automatic update checking (planned for future release)
- Manual uninstallation process

---

## [Unreleased]

### Planned Features

- Automatic update manager
- Backup and restore tools
- Uninstaller script
- Process manager integration (PM2/NSSM)

---

**Note:** This is an unofficial community installer and is not affiliated with n8n.io or n8n GmbH.
