<div align="center">

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/holidays-dark.svg"><img src="docs/images/holidays-light.svg" width="440" alt="Happy holidays"></picture><br>
Here's my little Christmas gift for the n8n&nbsp;community.<br>
– [kenneth-leander](https://github.com/kenneth-leander)

# n8n Windows Community Installer

**Install n8n on Windows 10 or Windows 11 in a few clicks.**

A free, open-source community installer for running [n8n](https://n8n.io), the workflow automation platform, on your own PC.<br>
No command line, automatic backups, and a standard Windows uninstaller.

<a href="https://github.com/kenneth-leander/n8n-windows-community-installer/raw/main/n8n-Windows-Community-Installer.exe"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/download-dark.svg"><img src="docs/images/download-light.svg" width="283" height="52" alt="Download for Windows"></picture></a>

[![Version 0.3.2](https://img.shields.io/badge/version-0.3.2-1d4e5f)](CHANGELOG.md)
![Windows 10 | 11](https://img.shields.io/badge/Windows-10%20%7C%2011-1d4e5f)
[![License: MIT](https://img.shields.io/badge/license-MIT-1d4e5f)](LICENSE)

[Install](#install-n8n-on-windows) · [n8n versions](#supported-n8n-versions) · [Update](#update-n8n) · [Move to Docker](#move-to-docker) · [Backup](#backup-and-restore) · [Configuration](#configuration) · [Troubleshooting](#troubleshooting) · [FAQ](#frequently-asked-questions) · [Uninstall](#uninstall-n8n)

This is an **unofficial** community project. It is not affiliated with or endorsed by n8n GmbH.

</div>

## Overview

[n8n](https://n8n.io) is a workflow automation platform and a free alternative to Zapier and Make that you can self-host. It connects apps, APIs and AI models in workflows that are built with drag and drop in the web browser.

A manual installation of n8n on Windows requires the command line, custom start scripts and manual backups. This installer automates the setup, the updates and the backups:

- **Local n8n instance** at `http://localhost:5678`
- **Required software installed automatically:** Docker Desktop, WSL2 and Node.js, if they are missing
- **Start menu shortcuts:** Start n8n, n8n settings, n8n files, Update n8n and Uninstall n8n
- **Standard Windows uninstaller** under Settings > Apps
- **Automatic backup** before every update, with restore in the installer
- **Workflows and credentials preserved** during updates and reinstallation

## Coming in the next version

**Migration of existing n8n installations:** the installer will detect an n8n installation that it did not create, for example one installed with npm, and migrate it to Docker, including workflows and credentials.

## Install n8n on Windows

1. **[Download n8n-Windows-Community-Installer.exe](https://github.com/kenneth-leander/n8n-windows-community-installer/raw/main/n8n-Windows-Community-Installer.exe)** (2.7 MB).
2. **Run the installer.** Microsoft Defender SmartScreen may show the message **Windows protected your PC**, because the installer is not code-signed yet. Click **More info**, then **Run anyway**.
3. **Select an Express install**, then click **Next** and **Install**.
   - **Express install: Docker** (recommended) installs n8n v3 (version 3.7.6 or later) and [Docker Desktop](https://www.docker.com/products/docker-desktop/) if it is missing.
   - **Express install: npm folder install** installs n8n v2 (version 2.50.20 or later) and has no prerequisites. It can be [migrated to Docker](#move-to-docker) later.
4. **Click Finish.** n8n starts and opens in the default web browser when it is ready. Then create the owner account in n8n.

To start n8n, select **Start n8n** in the Start menu or on the desktop. Docker Desktop is started automatically if required. To stop n8n, select **Stop n8n** in the Start menu (Docker and WSL2) or press **Ctrl+C** in the n8n window (npm folder install and npm global install). n8n waits up to 30 seconds for running workflows before it stops. If Windows shows "Terminate batch job (Y/N)?", press **Y**, then **Enter**.

**System requirements:** 64-bit Windows 10 (version 1809 or later) or Windows 11, 4 GB of free disk space, and an internet connection during installation. Docker Desktop has [additional requirements](https://docs.docker.com/desktop/setup/install/windows-install/), including 8 GB of RAM, virtualization enabled in the BIOS/UEFI settings, and at least Windows 10 version 22H2 or Windows 11 version 23H2. WSL2 requires virtualization and at least Windows 10 version 2004.

<table>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Microsoft Defender Antivirus warning</b></summary>

<br>

On October 26, 2026, Microsoft Defender Antivirus (Windows Defender) detected version 0.3.0 of the installer as "Trojan:Win32/Ulthar.A!ml". This was a false positive: on October 27, 2026, it no longer detected a threat in the same file. If the warning still appears, update Microsoft Defender Antivirus (**Windows Security > Virus & threat protection > Protection updates**) and download the installer again. To check the file, see **Verify the download** below.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Verify the download</b></summary>

<br>

Open a terminal in the Downloads folder and run:

`certutil -hashfile n8n-Windows-Community-Installer.exe SHA256`

The checksum must match the value in [SHA256SUMS.txt](SHA256SUMS.txt).

</details>

</td></tr>
</table>

### Install options

An Express install uses the default settings. **Custom install** lets you select the install option, folder, port and other settings.

| Install option | Best for | Requirements | n8n version |
| :--- | :--- | :--- | :--- |
| **Docker** (recommended) | New installations, n8n v3, Python in Code nodes | [Docker Desktop](https://www.docker.com/products/docker-desktop/) (installed if missing) | v3&nbsp;(3.7.6&nbsp;or&nbsp;later)<br>Optional:<br>v2&nbsp;(2.50.20&nbsp;or&nbsp;later) |
| **npm folder install** | Computers without Docker | None (Node.js v24 is included) | v2&nbsp;(2.50.20&nbsp;or&nbsp;later) |
| **npm global install** | Computers with Node.js, `n8n` command in every terminal | Node.js v24 (installed if missing) | v2&nbsp;(2.50.20&nbsp;or&nbsp;later) |
| **WSL2** | Existing WSL2 environments | WSL2 with a Linux distribution (installed if missing) | v2&nbsp;(2.50.20&nbsp;or&nbsp;later) |

The installer installs the latest version of n8n v3 or n8n v2. The **Ready to Install** page shows the full version number before the installation starts.

The installer preselects Docker if the PC supports Docker Desktop, otherwise the npm folder install. If an option is not available, the reason and the required action are shown below it.

The installer downloads and installs missing software. Docker Desktop displays its license agreement at the first start. Installing WSL2, which Docker Desktop also uses, requires administrator rights and a restart of Windows. The installation then continues automatically.

Multiple n8n installations are possible on the same computer, each with its own folder and port.

## Supported n8n versions

| Version | Latest version on December 24, 2026 | Install options | Status |
| :--- | :--- | :--- | :--- |
| **n8n v3** (recommended) | 3.7.6 | Docker | Stable release since November 26, 2026 (version 3.4.1) |
| **n8n v2** | 2.50.20 | Docker, npm folder install, npm global install, WSL2 | Security and critical fixes until at least December 1, 2027 |

For details, see [n8n's announcement](https://blog.n8n.io/n8n-v3-is-here/).

- **Docker:** new installations use n8n v3. n8n v2 is available in **Custom install** on the **Docker Settings** page.
- **npm folder install, npm global install and WSL2:** n8n v2 only, because n8n v3 requires Docker. n8n shows a deprecation notice at every start. To use n8n v3, see [Move to Docker](#move-to-docker).

Updates do not change the major version. To upgrade from n8n v2 to n8n v3, see [Upgrade to n8n v3](#upgrade-to-n8n-v3).

<table>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Breaking changes in n8n v3</b></summary>

<br>

The most important breaking changes are listed below. For the complete list, see [Breaking changes](https://docs.n8n.io/changelog/v30-breaking-changes) in the n8n documentation.

- **Community nodes:** by default, n8n v3 only allows community nodes that are verified by n8n. To allow unverified nodes, select **Allow unverified community nodes** in **Custom install**, or change the setting later in [n8n settings](#configuration).
- **Code node:** the default time limit is 1 minute (5 minutes in n8n v2). It can be changed in [n8n settings](#configuration).
- **Removed nodes:** for example Function, Cron and Read PDF. The **Migration Report** in n8n v2 lists the affected workflows.

When the installer upgrades n8n v2 to n8n v3, the previous settings for community nodes and the time limit are preserved.

</details>

</td></tr>
</table>

## Update n8n

**Start n8n** and the installer show a notification when a new version of n8n or of the installer is available. **Start n8n** checks for updates at most once a day.

1. **Open the installer:** select **Update n8n** in the Start menu. If a newer version of the installer is available, it updates itself first. If the entry is missing (installer version 0.3.1 or earlier) or does not open the installer, download and run the latest [n8n-Windows-Community-Installer.exe](https://github.com/kenneth-leander/n8n-windows-community-installer/releases/latest/download/n8n-Windows-Community-Installer.exe).
2. **Select Update n8n** and follow the steps. The installer creates a backup first.

Workflows, credentials, settings, install option, folder and port are preserved. If the new version does not start, the installer automatically rolls back to the previous version. **Update n8n** in the Start menu also opens the installer for all other tasks, for example **Restore a backup**.

Since installer version 0.3.2, the install options without Docker use Node.js v24 instead of Node.js v22. The installer updates Node.js automatically. For the **npm global install**, it replaces the Node.js installation on the PC, which requires administrator rights and affects all programs that use it. With nvm for Windows, Node.js v24 is installed as an additional version.

<table>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>n8n v3 is not offered as an update</b></summary>

<br>

Updates keep the installed major version, because the upgrade to n8n v3 makes permanent changes to your data. With Docker, see [Upgrade to n8n v3](#upgrade-to-n8n-v3). Without Docker, see [Move to Docker](#move-to-docker) first. n8n v2 is supported until at least December 1, 2027.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Turn off update notifications</b></summary>

<br>

For a new installation, clear the check box **Check for updates when n8n starts** in **Custom install**. For an existing installation, open **n8n settings** in the Start menu and set `N8N_CHECK_UPDATES` to `0`. If the line is missing, add `N8N_CHECK_UPDATES=0` (Docker) or `set "N8N_CHECK_UPDATES=0"` (other install options).

</details>

</td></tr>
</table>

## Move to Docker

The installer can migrate an existing npm or WSL2 installation to Docker, including all workflows and data.

1. **Open the installer:** select **Update n8n** in the Start menu, or download and run the latest [n8n-Windows-Community-Installer.exe](https://github.com/kenneth-leander/n8n-windows-community-installer/releases/latest/download/n8n-Windows-Community-Installer.exe).
2. **Select Move to Docker** and follow the steps. The installer installs [Docker Desktop](https://www.docker.com/products/docker-desktop/) if it is missing, then creates a backup.

Workflows, credentials, executions, settings, folder, address and shortcuts are preserved. The previous installation is removed only after n8n runs in Docker, and its data folder is kept. If the migration fails, the previous installation remains unchanged.

After the migration, n8n remains on v2. You can then [upgrade to n8n v3](#upgrade-to-n8n-v3), or revert the migration with [Restore a backup](#backup-and-restore).

<table>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>After the migration</b></summary>

<br>

Inside a Docker container, local services and folders have different addresses. The page **Migration to Docker Complete** lists the affected workflows. The list is also saved as `moved-to-docker.txt` in the installation folder.

- **Local addresses in workflows**, for example Ollama at `http://localhost:11434`: click **Update addresses**. In the selected addresses, the installer replaces `localhost` with `host.docker.internal` (or with `n8n` for addresses of n8n itself). It then restarts n8n.
- **Files:** move them to the **n8n files** folder and change the path in the workflow, see [Configuration](#configuration).
- **Execute Command nodes:** commands run in the container. Programs on the PC are not available there.
- **Credentials with `localhost`**, for example for a database: change the address there as well. The installer does not read credentials, so they are not in the list.
- **Settings with `localhost` or a folder path:** the installer disables these lines in **n8n settings** with a `#` and lists them on the page **Migration to Docker Complete**. Enter the new address or path, then remove the `#`.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Existing n8n installations (npm or Docker)</b></summary>

<br>

For n8n installations that were not created by this installer:

- **npm:** select **Custom install**, then **npm global install**. It uses the existing data folder, so your workflows are preserved. Then run the installer again and select **Move to Docker**.
- **Docker:** select **Custom install**, then **Docker**, and enter the name of the existing container. After confirmation, the installer migrates the container to Docker Compose. Workflows, credentials and settings are preserved, and a backup is created first. If the data is stored only inside the container, it is copied to a Docker volume.

</details>

</td></tr>
</table>

## Upgrade to n8n v3

This upgrade requires n8n v2 in Docker. For the other install options, see [Move to Docker](#move-to-docker) first. For n8n v1, the installer offers the update to n8n v2 first.

1. **Update to the latest version of n8n v2** with [Update n8n](#update-n8n).
2. **Open Settings > Migration Report** in n8n. It lists the workflows that require changes.
3. **Run the installer again and select Upgrade to n8n v3.** The installer creates a backup first.

> [!WARNING]
> The upgrade makes permanent changes to your data and cannot be undone. To return to n8n v2, [restore a backup](#backup-and-restore). Changes made in n8n v3 are not included in that backup.

## Backup and restore

> [!IMPORTANT]
> At the first start, n8n creates an **encryption key** for your credentials (passwords and API keys). **Back up the entire n8n data folder (or Docker volume)**, not only exported workflows. Without the original key, credentials cannot be recovered.

**Automatic backups:** the installer creates a backup before every update, repair, upgrade, migration and restore. The last three backups are kept in the `backups` folder in the installation folder (**Installation folder** in the Start menu). Scheduled backups are not supported. For manual backups, see **Manual backup** below.

**Restore:** run the installer, select **Restore a backup**, then select a backup from the list. This restores the workflows, credentials, executions, settings, n8n version and install option of that backup. The current installation is backed up first.

**External backup:** store a copy of the backups on another drive, especially before reinstalling Windows, changing PCs or deleting data. Backups contain your credentials and the encryption key. Do not share them.

<table>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Manual backup</b></summary>

<br>

Stop n8n, then copy the data and the settings file (**n8n settings** in the Start menu) to another drive. The data location depends on the install option:

- **Docker:** Docker volume (default name: `n8n_data`), see below
- **npm folder install:** `.n8n` folder in the installation folder
- **npm global install:** `%USERPROFILE%\.n8n`, or the `.n8n` folder in `N8N_USER_FOLDER` if this environment variable is set in Windows
- **WSL2:** `.n8n` folder in the Linux home folder (File Explorer: `\\wsl$\<distribution>\home\<user>\.n8n`)

For Docker, select **Stop n8n** in the Start menu, then run the following command in a terminal. If the container has a different name, replace the first `n8n`.

`docker cp n8n:/home/node/.n8n n8n-backup`

This creates the folder `n8n-backup` in the current folder. Use a new name for each backup. Then run **Start n8n**.

To restore a manual backup, see [Back up and restore](https://docs.n8n.io/deploy/host-n8n/keep-n8n-running/backup-and-restore) in the n8n documentation.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Move n8n to another PC</b></summary>

<br>

1. On the old PC, run the latest installer and select **Update n8n** or **Repair n8n**. This creates a new backup.
2. Copy the latest folder in `backups` to the new PC. Copy the files in **n8n files** as well, because they are not included in the backup.
3. On the new PC, install n8n with the same install option.
4. Copy the backup to the `backups` folder in the new installation folder. Create this folder if it does not exist.
5. Run the installer again, select **Restore a backup**, then select the backup.

The installation on the new PC keeps its own port, container name and volume name. Stop n8n on the old PC, otherwise scheduled workflows run on both PCs. After reinstalling Windows, start with step 3 and use a backup from another drive.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Not included in a backup</b></summary>

<br>

- Files in the **n8n files** folder
- External PostgreSQL databases
- Folders outside the n8n data folder that are defined in the settings, for example with `N8N_CUSTOM_EXTENSIONS`

</details>

</td></tr>
</table>

## Configuration

- **n8n settings** in the Start menu opens the settings file. To apply changes, save the file, stop n8n, then run **Start n8n**. Settings are preserved during updates.
- **n8n files** in the Start menu opens the folder for files that workflows read and write. The file nodes in n8n only have access to this folder.
- **Python** in Code nodes requires Docker. With the other install options, Code nodes only support JavaScript.

<table>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Common settings</b></summary>

<br>

- **Time zone** for schedules: `GENERIC_TIMEZONE=<time zone>`. The default is the time zone of the PC. For valid values, see the [list of time zones](https://en.wikipedia.org/wiki/List_of_tz_database_time_zones).
- **Unverified community nodes:** <code>N8N_UNVERIFIED_PACKAGES_ENABLED=<wbr>true</code>. These nodes are not reviewed by n8n and have full access to the system that runs n8n.
- **Time limit for Code nodes** in seconds: `N8N_RUNNERS_TASK_TIMEOUT=300`
- **Allowed Python modules** from the standard library: `N8N_RUNNERS_STDLIB_ALLOW=json,re`
- **Retention period for executions** in hours: `EXECUTIONS_DATA_MAX_AGE=336`
- **Public URL for webhooks**, for example behind a reverse proxy: <code>N8N_WEBHOOK_URL=<wbr>https:<wbr>//n8n.example.com/</code>

The examples use the format for Docker. Lines that begin with `#` are disabled. To enable a setting, remove the `#`. The other install options use a different format, which is shown in the settings file. For the complete list, see [environment variables](https://docs.n8n.io/deploy/host-n8n/configure-n8n/basic-configuration/use-environment-variables) in the n8n documentation.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>File paths in workflows</b></summary>

<br>

Save the file in the **n8n files** folder and use its full path in the workflow. Example for a file named `report.csv`:

- **Docker:** `/home/node/.n8n-files/report.csv`
- **npm folder install** and **npm global install:** `C:/Users/<user>/.n8n-files/report.csv`
- **WSL2:** `/home/<user>/.n8n-files/report.csv`

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>n8n Assistant</b></summary>

<br>

The n8n Assistant creates workflows from text prompts. It requires a sandbox for the code that it generates. With Docker, the installer can install this sandbox:

1. Run the installer and select **Custom install**, then **Docker**. For an existing installation, select its installation folder.
2. On the **Docker Settings** page, select **Install the n8n Assistant sandbox**.
3. After the installation, add an AI model in n8n under **Settings > Assistant**. This requires a local model or an API key from a provider such as Anthropic or OpenAI. The provider bills the usage of the API key.

- **Requirements:** n8n version 2.35.0 or later, at least 4 GB of RAM and 2 CPU cores, an additional download of 620 MB, and 3 GB of additional disk space.
- **Security warning:** the sandbox provides weak isolation. Code that escapes the sandbox can access your PC. n8n recommends a dedicated computer or virtual machine.
- **Removal:** clear the same check box. Workflows and conversations with the Assistant are preserved.

For other setups, see [Set up n8n Assistant](https://docs.n8n.io/deploy/host-n8n/configure-n8n/set-up-n8n-assistant) in the n8n documentation.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Docker Compose files</b></summary>

<br>

A Docker installation is a standard Docker Compose project, see [Docker Compose](https://docs.n8n.io/deploy/host-n8n/install-options/install-using-docker-compose) in the n8n documentation. `compose.yml` and the settings file `.env` are in the installation folder. n8n and its task runner for Code nodes run in separate containers. The n8n Assistant sandbox uses additional containers.

For additional folders, ports or containers, create a `compose.override.yml` file in the same folder. Updates do not change this file. Docker installations that were created with installer version 0.3.1 or earlier are migrated to Docker Compose during the next update, and custom settings of the container are transferred to `compose.override.yml`.

</details>

</td></tr>
</table>

## Network access and security

By default, n8n is only accessible from the local computer. To allow access from other devices on the same network, select **Allow access from other devices on the network** in **Custom install**. For an existing installation, select its installation folder. The installer then adds a Windows Firewall rule and, for WSL2, a port forwarding rule. This requires administrator rights. The uninstaller removes both rules.

- For personal use, keep the default setting.
- If network access is enabled, the sign-in page of n8n is accessible to all devices on the network. Use a strong password.
- For business use or multiple users, add HTTPS, user accounts, regular backups and automatic restarts. For shared environments, see n8n's [guide to hardening task runners](https://docs.n8n.io/deploy/host-n8n/configure-n8n/security/harden-task-runners).

## Troubleshooting

<table>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>The Docker option is greyed out</b></summary>

<br>

The PC does not support Docker Desktop, or the Docker status could not be determined. The reason and the required action are shown below the option, for example:

- **Virtualization is disabled:** enable virtualization in the BIOS/UEFI settings, see the [instructions from Microsoft](https://support.microsoft.com/windows/experience/enable-virtualization-on-windows). Then run the installer again.
- **Docker Desktop requires Windows 10 version 22H2 or Windows 11 version 23H2 or later:** install the latest Windows updates. Then run the installer again.

Alternatively, select the **npm folder install**, which does not require Docker.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>n8n starts, but the browser cannot connect</b></summary>

<br>

The web browser opens when n8n is ready. If it does not open, enter `http://localhost:5678` (or the selected port) in the address bar. Without Docker, the n8n window must remain open. To check whether another program uses the port, run the following command in a terminal:

`netstat -ano | findstr :5678`

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>n8n does not start</b></summary>

<br>

If n8n stopped working after a change in the settings file, open **n8n settings** and undo the change. Otherwise, run the latest installer and select **Repair n8n**. This reinstalls n8n and preserves your data and settings. If an update is available, the option is named **Update n8n**.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>An update failed</b></summary>

<br>

If the new version does not start, the installer automatically rolls back to the previous version and its data, and shows the error from n8n. If an update was interrupted, for example by a power failure, run the installer again. Select **Update n8n** or **Repair n8n** to complete the update, or **Restore a backup** to roll back.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Schedules run at the wrong time</b></summary>

<br>

If no time zone is set, n8n uses the time zone `America/New_York`. This affects installations without Docker that were created with installer version 0.3.1 or earlier, including those that were migrated to Docker.

Open **n8n settings** and enter your time zone in the line with `GENERIC_TIMEZONE`. For valid values, see the [list of time zones](https://en.wikipedia.org/wiki/List_of_tz_database_time_zones). If the line begins with `rem` or `#`, remove this prefix. Then stop n8n and start it again. The new time zone applies to all schedules. If the line is missing (only without Docker), add it in this format:

`set "GENERIC_TIMEZONE=<time zone>"`

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Error: "Access to the file is not allowed"</b></summary>

<br>

The file nodes in n8n only have access to the **n8n files** folder. Move the file to this folder, see [Configuration](#configuration).

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Notice: "The n8n npm package is deprecated since v3"</b></summary>

<br>

This is a deprecation notice from n8n, not an error. Installations without Docker remain on n8n v2, see [Supported n8n versions](#supported-n8n-versions). The Docker installation that the notice suggests creates a new, empty n8n instance. To keep your workflows, use [Move to Docker](#move-to-docker).

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Locked files (EPERM, EBUSY)</b></summary>

<br>

If another program is using files in the installation folder, the installer shows its name and offers to close it. Otherwise, stop n8n, close all terminals and editors that use the folder, then try again.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Report an issue</b></summary>

<br>

The installer saves a log of every installation in `%LOCALAPPDATA%\n8n-installer\logs`. [Open an issue](https://github.com/kenneth-leander/n8n-windows-community-installer/issues) and attach the latest log.

</details>

</td></tr>
</table>

For questions about n8n itself, see the [n8n documentation](https://docs.n8n.io) or the [n8n community forum](https://community.n8n.io).

## Frequently asked questions

<table>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>How do I install n8n on Windows?</b></summary>

<br>

Download and run [n8n-Windows-Community-Installer.exe](https://github.com/kenneth-leander/n8n-windows-community-installer/raw/main/n8n-Windows-Community-Installer.exe), then select an Express install. See [Install n8n on Windows](#install-n8n-on-windows).

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Is n8n free to run on my own PC?</b></summary>

<br>

Yes. The n8n Community Edition is free to self-host, and this installer is free and open source (MIT license). Docker Desktop is [free for personal use and small businesses](https://docs.docker.com/subscription-billing/desktop-license/).

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Do I need Docker to run n8n on Windows?</b></summary>

<br>

Not for n8n v2. The **npm folder install** has no prerequisites. n8n v3 requires Docker. The installer installs Docker Desktop if it is missing. An existing installation can be [migrated to Docker](#move-to-docker) later.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Do I need to know the command line, Node.js or npm?</b></summary>

<br>

No. The installer downloads and configures all required software, including Docker Desktop, WSL2 and Node.js.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Do I need administrator rights?</b></summary>

<br>

n8n and Docker Desktop are installed for the current Windows user without administrator rights. Windows prompts for permission if one of these steps is required:

- Installing or updating WSL2, which Docker Desktop also uses
- Installing Node.js v24 for the **npm global install**, except with nvm for Windows
- Allowing access from other devices on the network
- Stopping n8n, if it was started as administrator

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Does it work on Windows 11?</b></summary>

<br>

Yes, on Windows 11 and on 64-bit Windows 10 version 1809 or later. Docker Desktop requires at least Windows 11 version 23H2 or Windows 10 version 22H2.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Can I run n8n locally without the cloud?</b></summary>

<br>

Yes. n8n runs on your own PC, and your workflows and data are stored locally.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Do my workflows run when the PC is off?</b></summary>

<br>

No. Workflows only run while the PC is on and n8n is running. To catch up on a missed schedule when n8n runs again, open the Schedule Trigger, go to **Settings** and set **If Execution Is Missed** to **Run the Most Recent Missed Execution**. Workflows created before n8n version 2.36.0 require a new Schedule Trigger for this option.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Does n8n start automatically with Windows?</b></summary>

<br>

With Docker, yes. In the settings of Docker Desktop, under **General**, turn on **Start Docker Desktop when you sign in to your computer**. n8n then starts with Docker Desktop, unless it was stopped with **Stop n8n**. With the other install options, select **Start n8n** in the Start menu.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>How do I connect n8n in Docker to a local service such as Ollama?</b></summary>

<br>

Use `host.docker.internal` instead of `localhost`, for example `http://host.docker.internal:11434`. Inside a container, `localhost` refers to the container itself.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Can I use Python in the Code node?</b></summary>

<br>

Yes, with Docker. To import Python modules, allow them in the settings file first, see [Configuration](#configuration). Exception: if your settings already allow additional JavaScript modules (for example with `NODE_FUNCTION_ALLOW_EXTERNAL`), Code nodes run in the n8n container, where Python is not available. The settings file describes how to change this.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Will I lose my workflows when I update or uninstall?</b></summary>

<br>

No. Updates create a backup first and preserve your data. The uninstaller asks whether to keep or delete your data. The default is to keep it.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Can I move the installation folder?</b></summary>

<br>

Yes. Stop n8n, move the folder, then run the installer. Click **Browse** and select the new location, then select **Update n8n** or **Repair n8n**. The installer corrects the shortcuts, the entry in Windows Settings and the settings files.

</details>

</td></tr>
<tr></tr>
<tr><td width="2000">

<details>
<summary><b>Can I install n8n on several PCs automatically?</b></summary>

<br>

Yes, with a silent installation, for example:

`n8n-Windows-Community-Installer.exe /VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /METHOD=folder /PORT=5678`

For all options, exit codes and logs, see [installer/README.md](installer/README.md).

</details>

</td></tr>
</table>

## Uninstall n8n

In Windows, open **Settings > Apps**, select **n8n Windows Community Installer** and click **Uninstall**, or select **Uninstall n8n** in the Start menu. The uninstaller asks whether to keep or delete your data. The default is to keep it. Deleting the data also deletes the backups in the installation folder. Files in **n8n files** are not deleted. Each installation has its own entry, which shows the install option, port and folder, and can be uninstalled separately. Additional software such as Docker Desktop or WSL2 is not removed, because other programs can use it.

## Contributing

The installer is built with [Inno Setup](https://jrsoftware.org/isinfo.php). For the source code, build instructions and tests, see [installer/README.md](installer/README.md). Contributions are welcome. For larger changes, open an issue before you submit a pull request.

The previous version of this project, the batch file `n8n-Installer.bat`, is no longer maintained. It is available with its manual in the [legacy](legacy/) folder.

## Roadmap

- **Migration of existing n8n installations** to Docker, see [Coming in the next version](#coming-in-the-next-version).
- **Code signing** through the [SignPath Foundation](https://signpath.org/), to reduce Microsoft Defender SmartScreen warnings.

## License and credits

- MIT License, see [LICENSE](LICENSE).
- Created by [Kenneth Leander Meyer](https://github.com/kenneth-leander).
- **n8n** is developed by [n8n GmbH](https://n8n.io). This installer is a community contribution to make n8n easier to use on Windows.

---

<div align="center">

Made with ❤️ for the n8n community. If it helped you, a ⭐ on this repository helps other people find it.

</div>
