# n8n Windows Community Installer: source and documentation

This folder contains the source of the Windows installer (`.exe`). It is built with [Inno
Setup](https://jrsoftware.org/isinfo.php) by GitHub Actions (see `.github/workflows/installer.yml`) and replaces the
previous batch installer, which is available in the folder `legacy` of the repository.

The installer has four install options (the same as the `.bat`):

| Install option | Description | n8n version |
|---|---|---|
| **Docker** | Runs n8n in a Docker container. The only install option for n8n v3, because n8n publishes n8n v3 for Docker only. Requires Docker Desktop, which is installed if required. | n8n v3 or n8n v2 |
| **npm folder install** | Downloads Node.js v24 to the installation folder and installs n8n in the same folder. No prerequisites. | n8n v2 |
| **npm global install** | Installs n8n as a global npm package (`npm install -g`). Requires Node.js v24, which is installed if required. | n8n v2 |
| **WSL2** | Installs n8n in a WSL2 distribution. WSL2 and Ubuntu are installed if required. | n8n v2 |

The first page offers two express installs. *Express install: Docker* installs n8n v3 and is recommended. *Express
install: npm folder install* installs n8n v2. The first one is selected by default. If the computer does not support
Docker Desktop, or has less than 8 GB of memory and Docker Desktop is not installed, the second one is selected. An
express install always uses the default settings. *Custom install* provides the install option, the folder, the port,
access from other devices on the network, unverified community nodes and the Docker settings. If an installation of this
installer exists on the computer, the first page offers *Update n8n* or *Repair n8n* instead of the express installs,
*Upgrade to n8n v3* for n8n v2 in Docker, *Move to Docker* for the other install options, and *Restore a backup*. See
[Updates](#updates).

### Install options that are not available

An install option is only disabled if Setup cannot provide what it requires, for example if virtualization is disabled
in the BIOS/UEFI settings. A highlighted line below it shows the reason, followed by the required action. The reason is
the detected state, for example "Virtualization is disabled." or "Docker Desktop does not support Windows Server." The
original error message of the program is shown in the tooltip. If an error has no known state, its message is shown on
the page.
If a check fails (PowerShell cannot be started, a program returns unexpected output, or does not respond within 15
seconds), this is shown as well. No check is skipped silently: if the port check fails, the page shows the error instead
of reporting the port as available. *Check again* repeats the checks. If a page requires more space for these texts, the
window height is increased. A silent install returns the same texts as error message and in the log.

### Required components

If the selected install option requires a component that is missing, outdated or not running, the page *Required
Components* follows (`code\components.iss`). It shows the state of each component:

* **Docker Desktop** (`code\desktop.iss`): Setup downloads the latest version from Docker, verifies its digital
  signature and installs it for the current user. It starts Docker Desktop and waits until Docker responds, switches it
  from Windows containers to Linux containers, and updates a version that does not include Docker Compose. Docker
  Desktop shows its license agreement when it is started for the first time. Setup does not accept it on behalf of the
  user.
* **WSL2:** Setup installs it with `wsl --install --no-distribution`, or updates it if Docker Desktop or a Linux
  distribution requires a later version.
* **Linux distribution** (`code\wsl.iss`): if WSL2 has none, Setup installs Ubuntu with `wsl --install Ubuntu
  --no-launch`, or the distribution of `/WSLDISTRO=`. It then creates a Linux user without a password and makes it the
  default user. The name is derived from the Windows user name. If the distribution of a backup is missing, Setup
  installs it under the same name and with the same user name. If this distribution is not available for download, Setup
  installs Ubuntu under its name. Requires WSL version 2.4.4 or later.

Installations start after a click on *Install*. Docker Desktop is started without a click. Setup asks for confirmation
before it switches Docker Desktop to Linux containers, or updates it, which stops running containers. If a step fails,
the page shows the reason and *Try again*. Nothing is changed in an existing installation of n8n before all components
are available.

**Administrator rights** are only required for some of these steps. Windows prompts for them when the step starts. Steps
that follow each other are combined in one prompt (`RunAsAdmin` in `code\run.iss`).

**Restart of Windows** (`code\restart.iss`): WSL2 requires a restart after it was installed. Setup saves the selected
options in `%LOCALAPPDATA%\n8n-installer\continue.ini`, and Windows starts it again when the user signs in. It then
continues with the same options. Setup uses the registry key `Run` for this and deletes the value when it starts.
(Windows ignores `RunOnce` for standard user accounts.)

**Downloads** are repeated if they fail. If the last attempt fails as well, Setup shows the reason and asks whether to
try again.

A silent installation starts Docker Desktop if it has been started before, and installs a missing Linux distribution. It
installs or updates WSL2 only if Setup was started as administrator. It does not install, switch or update Docker
Desktop, because this requires a license agreement or confirmation. In this case, it ends with an error message that
contains the required action.

## Installed files

All files are installed in one folder (default `%LOCALAPPDATA%\Programs\n8n`, `n8n-docker`, `n8n-global` or `n8n-wsl`,
depending on the install option). Setup runs without administrator rights. Windows prompts for them if a component
requires them, for example WSL2, or Node.js for an npm global install.

```
start-n8n.cmd          starts n8n and opens it in the web browser (used by the Start menu shortcut)
stop-n8n.cmd           Docker and WSL2 only
n8n-env.cmd            settings (port, network access, time zone, community nodes, update check). "n8n settings" in the
                       Start menu opens it in Notepad. Docker uses .env instead
support\               scripts used by Start n8n: two wait until n8n and the sandbox are ready, two check for
                       updates, and one starts Docker Desktop. The uninstaller uses that one too, and three
                       others: two for the state of Docker and the data location in it, and one for Windows
                       Firewall
backups\               the last three backups, see "Updates"
n8n-installer.ini      information about this installation for the installer and the uninstaller
README.txt             the Read me for the user
unins000.exe           the uninstaller (also available in Windows Settings > Apps)
```

Additional files with Docker:

```
.env                   settings and n8n version
compose.yml            Docker Compose configuration
compose.override.yml   only if created by the user, or required by a container from a previous installation
n8n-task-runners.json  configuration of the task runner container: modules that are available in Code nodes
searxng-settings.yml   settings of the web search in the n8n Assistant sandbox, only with the sandbox
local-files\           folder for files that workflows read and write ("n8n files" in the Start menu)
moved-to-docker.txt    only after "Move to Docker": local addresses in workflows, and what requires a review
```

Each installation folder is a separate installation. The entry in *Apps & features* is derived from the folder, so
several installations can exist side by side (for example with different ports) and can be uninstalled separately.
Installing to an existing folder updates the installation and preserves the data and the settings.

By default, n8n listens on `127.0.0.1` only. *Allow access from other devices on the network* changes this to `0.0.0.0`
and adds the rule `n8n (port 5678)` to Windows Firewall, which requires administrator rights. The rule allows incoming
connections to the port of n8n: from the local network on private networks, and from all addresses on domain networks.
It applies to public networks only if the computer is connected to one during the installation. Setup adds the rule
before n8n starts. Otherwise, Windows prompts for permission, and canceling this prompt creates rules that block n8n.
Setup removes these rules, but does not change other rules that it did not create. `n8n-installer.ini` contains the name
of the rule, or `declined` if administrator rights were not granted. In this case, an update does not prompt again.
*Repair n8n* and changed network settings do. The uninstaller removes the rule.

Default location of the data (workflows, credentials, encryption key):

| Install option | Data |
|---|---|
| Docker | the Docker volume (default `n8n_data`) |
| npm folder install | `<installation folder>\.n8n` |
| npm global install | `%USERPROFILE%\.n8n` (or `%USERPROFILE%\.n8n\.n8n` if an installation of the previous `.bat` is found, or the folder `.n8n` in `N8N_USER_FOLDER` if this environment variable is set in Windows) |
| WSL2 | in the Linux distribution |

The location can be changed with `N8N_USER_FOLDER`, with the settings for the database, for the files of workflows and
for custom nodes, and in Docker with a folder of the computer instead of the volume. `DataOf` in `code\backup.iss`
determines all actual locations. It evaluates the settings in the same way as Start n8n, and queries Docker with
`scripts\docker-data.ps1`. The summary, the backup, the Read me and the uninstaller use its result.

The uninstaller asks whether to keep the data. The default is to keep it. The settings files (`.env` and
`compose.override.yml`, or `n8n-env.cmd`) and the backups are kept or deleted together with the data, because they can
contain the encryption key for the credentials. Files in `local-files` are always kept. The uninstaller deletes data in
the default location only. A custom data folder can contain other files, so it is not deleted, and the last window shows
its location. If the data location cannot be determined, the uninstaller shows the reason. In this case, it does not
delete the `.n8n` folder of the user account or of Linux, because another installation can use it. If the data is to be
kept, it removes nothing from Docker, because the data can be stored in the container.

The uninstaller deletes the n8n files itself, to show the current file and the progress, and runs npm for the remaining
steps: npm does not print any output until it has finished. If items could not be removed, the uninstaller lists them
with the reason, and n8n stays in the list of installed apps. The installation folder is removed if it is empty.

## Updates

**Update check.** `scripts\check-updates.ps1` checks for updates. It is used in two places. The Start n8n window runs it
when n8n is ready, at most once every 24 hours, and shows a message if an update is available. The installer runs it for
the first page. It queries the source that the installer uses for downloads: npm for installations without Docker,
Docker Hub for Docker, and GitHub for the installer. It only reports versions that the installation supports. If a check
fails, it shows the reason. `N8N_CHECK_UPDATES=0` in the settings file disables it in Start n8n. The installer also
receives the latest versions of n8n v2 and n8n v3 for all install options from it. The pages *Docker Settings* and
*Ready to Install* show these versions, and Setup installs them. Start n8n does not show that n8n v3 is available for
n8n v2.

**Installer updates.** If a new version of the installer is available, the first page shows it, with the button *Update
installer* (`code\update-setup.iss`). Setup downloads the new version from GitHub, verifies its checksum (SHA-256),
closes, and starts it with the same switches. If GitHub does not provide a checksum, the button opens the download in
the web browser instead.

**Update n8n in the Start menu.** After an installation, Setup keeps a copy of itself in
`%LOCALAPPDATA%\n8n-installer\n8n-Windows-Community-Installer.exe`, which all installations of the user account share.
The Start menu entry *Update n8n* starts this copy with `/UPDATE=<installation folder>`. If a new version of the
installer is available, Setup updates itself first. The first page then shows this installation with *Update n8n*
selected. The uninstaller deletes the copy together with the last installation.

**Update and Repair.** The first page detects all installations of this installer by their entries in *Apps & features*,
and offers *Update n8n*, or *Repair n8n* if the latest version is already installed. Both preserve the install option,
the folder, the port, the settings, the data and the major version (n8n v2 stays n8n v2). `n8n-env.cmd` belongs to the
user and is not replaced. Changes in a *Custom install* only update the corresponding lines. Up to version 0.3.1, WSL2
had these settings at the top of `start-n8n.cmd`. An update moves them to `n8n-env.cmd`. Installing an older version of
n8n requires confirmation. A silent install stops in this case.

**Backup.** Before every change to an existing installation, Setup stops n8n and creates a backup, for all install
options:

* **Contents:** the entire data folder of n8n, in its actual location, with the encryption key, and the settings files.
  Not included: a PostgreSQL database (Setup asks for confirmation before it continues without it), the files of
  workflows, and folders that the settings place in other locations. The summary lists what is not included.
* **Location:** `backups\n8n-<version>-<date>_<time>\`, with `data.tar`, `settings\` and `backup.ini`. The data is one
  tar file that contains the folder `.n8n` for all install options, so that a backup can be restored with a different
  install option. It is created by `tar.exe` of Windows, by Docker with `docker cp`, or by tar in Linux.
* **Verification:** Setup reads the finished file and compares the number of files and their size with the source.
  `backup.ini` is written last. A backup without this file is not offered. The last three complete backups are kept.
* **Failure:** Setup shows the reason and asks whether to continue without a backup. The default answer is No.

**Start check and rollback.** Setup starts the new version of n8n and waits up to 240 seconds until it responds. (After
a new installation without Docker, Setup does not start n8n. After a change, an n8n without Docker is stopped again.) In
Docker, a start counts as failed if Docker restarted the container three times. The same applies to the task runner
container. If the new version does not start, Setup rolls back: the program, the settings files and the data are
restored, the previous version is started, and the message shows the error message of n8n. If n8n is running but does
not respond in time, Setup asks how to continue. If another program uses the port, Setup shows which one and offers to
close it.

**Interrupted changes** (for example by a power failure) are recorded in `n8n-installer.ini`, with the name of the
backup. The first page shows them. *Update n8n* or *Repair n8n* completes the change, *Restore a backup* rolls it back.

**Items that could not be deleted.** If an item of a previous version is in use, or Docker is not running, Setup records
it in the section `[leftovers]` of `n8n-installer.ini`: containers and images with their ID, folders and files with
their creation time. The next update or repair deletes them, and so does the uninstaller. The last page lists items that
could still not be deleted. An item that was replaced in the meantime has a different ID or time and is not deleted.

**Moved installation folders.** If the folder of an installation does not exist, the first page shows *Browse*. After
the new location is selected, all options are available. The next change corrects the entry in Windows Settings, the
shortcuts, PATH, `n8n-installer.ini` and the paths in the settings files (`code\relocate.iss`). Docker volumes and
backups still contain the previous folder, so `n8n-installer.ini` keeps it (`earlier_folders`).

**Upgrade to n8n v3.** *Upgrade to n8n v3* upgrades n8n v2 in Docker. It is not available for the other install options,
because n8n v3 is published for Docker only. n8n specifies this order: the latest version of n8n v2, its Migration
Report, then n8n v3. The option is therefore disabled until the latest version of n8n v2 is installed. Setup asks for
confirmation. The backup, the start check and the rollback are the same as for an update. Two defaults of n8n v2 differ
in n8n v3 and are written to `.env`, unless they are already set: unverified community nodes are allowed
(`N8N_UNVERIFIED_PACKAGES_ENABLED=true`), and the time limit for Code nodes is 300 seconds
(`N8N_RUNNERS_TASK_TIMEOUT=300`, the default of n8n v3 is 60). This also applies if n8n v2 is upgraded to n8n v3 with a
*Custom install*. New installations of n8n v2 in Docker have both lines, because the task runner container has a time
limit of 60 seconds regardless of the n8n version. n8n does not support a direct upgrade from n8n v1 to n8n v3. If n8n
v3 is selected for data of n8n v1, Setup offers to install the latest version of n8n v2. After that, the first page
offers *Upgrade to n8n v3*. A silent install stops with an error.

**Move to Docker.** Migrates an installation without Docker to Docker, which is required for n8n v3 and for Python in
Code nodes. The folder, the port, the network access and the shortcuts are preserved. Setup downloads the latest version
of n8n v2 for Docker while the current installation is running, stops it, creates the backup, copies the data from the
backup to a new Docker volume, and migrates the settings (`scripts\read-settings.ps1` runs the settings file in the same
way as Start n8n and compares the variables before and after). Settings that refer to a folder of the computer or to
`localhost` are disabled with a `#`, because they have a different meaning in Docker. Scheduled workflows run at the
same times as before. The previous installation is removed after the new one has responded. Its data is not deleted. If
an error occurs before that, all new items are removed and the existing installation is started again. The page at the
end lists the settings and workflows that require a review: disabled settings, and workflows that use paths of the
computer, or the nodes *Execute Command* and *Local File Trigger*. A PostgreSQL database cannot be migrated. The first
page shows this.

In Docker, `localhost` refers to the container. The page at the end also lists these addresses in the workflows with the
new ones: `host.docker.internal` for other programs on the computer, and `n8n:5678` for n8n itself (the name of the
service in `compose.yml`, which also works in the task runner container). Addresses that a node opens are selected,
addresses in other texts are not. *Update addresses* changes the selected addresses with the commands of n8n in the
container (`scripts\moved-workflows.js`), publishes the workflows again that were published before, and restarts n8n. If
n8n cannot publish a workflow again, for example because a credential no longer exists, the workflow is not changed and
the reason is shown. If the container stops during this, the next update or repair completes the workflow that was being
changed. Of the credentials, only the IDs are read. A silent installation does not change workflows. The addresses and
the results are also in `moved-to-docker.txt`.

If Windows forwards the port of a WSL2 installation (`netsh interface portproxy`), Docker cannot use this port. Setup
removes the forwarding before it stops n8n, which requires administrator rights. If the forwarding made n8n accessible
from other devices, n8n in Docker is accessible from them as well. A rollback restores the forwarding. Until the
migration is complete, `n8n-installer.ini` contains it (`change_forwarding`, as
`<listen address> <listen port> <target address> <target port>`, separated by `;`). Forwardings of other ports are not
changed.

**Restore a backup.** Available for installations with backups. The list shows the complete backups, sorted by date
(latest first), with the information from their `backup.ini`. Setup installs the n8n version of the backup while the
current version is running. (For npm global install and WSL2, npm can only replace the installed version, so this step
runs after the backup.) It then stops n8n, creates a backup of the current installation, and restores the settings files
and the data. Settings that are specific to this computer are not replaced: the data location, the port, the network
access and the Docker names. A backup from another computer can therefore be copied to the folder `backups` and
restored. If the n8n version of the backup does not start, Setup rolls back, as after an update. An interrupted restore
is completed by the next *Update n8n* or *Repair n8n*. *Restore a backup* starts a new restore from any backup.

A backup can have a different install option than the current installation, for example if it was created before *Move
to Docker*. In this case, the install option of the backup is restored as well. The current settings files are renamed
to `.old`, and the current program or containers are removed after the restored version has responded. The current data
is not deleted, and the last page shows its location, for example the Docker volume. If an error occurs before that, all
new items are removed and the current installation is started again.

npm global install and WSL2 support one n8n per user account or Linux distribution. If a backup would replace another
n8n there, Setup asks for confirmation, stops that n8n and backs it up to the same folder `backups`
(`code\replace.iss`). This backup is not deleted by later updates. If the restore fails, the other n8n and its data are
restored. A silent install stops with an error.

**Custom install next to an existing installation** suggests a folder, a port and Docker names that are not in use. npm
global install and WSL2 support one installation per user account or Linux distribution, so the folder of the existing
installation is suggested. Each install option has its own data location. If the selected folder contains n8n with a
different install option, Setup asks for confirmation (except for Docker, which migrates the data as described above):
the new installation does not contain the existing workflows, and the message shows where they are stored. The existing
n8n is then stopped, and its settings files are renamed to `.old`. Its program files are removed after the new
installation has started. If the new installation does not start, the existing one is restored.

**Stopping n8n.** A running n8n is stopped before its files are replaced or deleted. Setup sends Ctrl+C, as a user
would, because n8n interprets other methods as a crash at the next start. The time limit is 40 seconds: n8n allows 30
seconds for running workflows and requires up to 2 more to close. Processes that are still running after that are
terminated, and the Start n8n window is closed. In Linux, n8n receives the signal TERM, with the same time limit. If n8n
was started as administrator, Windows PowerShell stops it in the same way with administrator rights.

**Closing other programs.** If another program uses the port or the files of n8n, Setup shows its name and asks whether
to close it. The default answer is No. A program with a window can prompt to save changes, a console program receives
Ctrl+C, and a Docker container is stopped with `docker stop` (`scripts\port-user.ps1` gets its name from Docker). Other
programs without a window are terminated. If a program is still running after 30 seconds, *End task* terminates it.
Setup does not close Windows services, File Explorer, Docker Desktop and programs in WSL2. For these, the message shows
what to do. A silent installation does not close other programs.

**npm folder install** updates n8n in place with npm. Node.js and n8n are reinstalled completely for a repair (npm does
not check files with the correct version), if n8n is damaged, and if the Node.js in the folder is too old for the new
version of n8n or has a different major version than the installer uses (Node.js v22 up to version 0.3.1), because parts
of n8n are compiled for one major version of Node.js. The previous files are renamed to `.old` (`node.old`,
`node_modules.old`, `package-lock.json.old` and others) during the installation. They are deleted when it is complete
and restored if it fails. If Windows does not allow a file to be renamed, Setup retries for up to 60 seconds, as npm
does, because antivirus software can lock new files for this time. After that, it shows which program uses the file.

## Docker

n8n runs with [Docker Compose](https://docs.docker.com/compose/). `compose.yml` contains the services `n8n` and
`runners`, the n8n task runner container for Code nodes in JavaScript and Python. Four more services belong to the [n8n
Assistant sandbox](#n8n-assistant-sandbox) and run only if it is installed. The project name is the name of the n8n
container.

* **Settings** are stored in `.env`, one per line. Start n8n runs `docker compose up -d`, which applies changes. An
  update only changes the line `N8N_VERSION`, and `N8N_SANDBOX_VERSION` if the sandbox is installed. Windows environment
  variables with the same name would take precedence in Docker Compose, so the installer and the start scripts remove
  them before every `docker compose` command.
* **`compose.yml`** is replaced by every update, unless it was modified: its SHA-256 is recorded in `n8n-installer.ini`.
  A modified file is kept, the new one is saved as `compose.new.yml`, and the last page shows this. Custom folders,
  ports and containers belong in
  [`compose.override.yml`](https://docs.docker.com/compose/how-tos/multiple-compose-files/merge/), which updates do not
  change.
* **Files:** workflows can read and write `/home/node/.n8n-files`, which is `local-files` in the installation folder.
  Programs on the computer are available to n8n as `host.docker.internal`.
* **Code nodes in the n8n container:** the task runner container includes only a few additional modules. If the settings
  allow other modules (for example with `NODE_FUNCTION_ALLOW_EXTERNAL`), Code nodes continue to run in the n8n
  container, without Python. `.env` contains a comment about this and how to change it.
* **n8n v2 or n8n v3:** if a volume contains data, the data determines the version. n8n records each version that used
  the data in its database (`scripts\data-version.js` reads it). n8n does not support downgrades, and n8n v1 must be
  updated to n8n v2 first (see [Updates](#updates)).
* **Other Docker projects:** if the selected folder contains a Compose file or a `.env` that Setup did not create, Setup
  suggests a different folder. A silent install stops with an error if this folder was set with `/DIR=`.

**Containers of previous installer versions and manually created containers.** Up to version 0.3.1, the installer
started a single container with `docker run`. The first update migrates it to Docker Compose with its settings, folders,
volumes, ports, networks, restart policy and other options (`scripts\docker-settings.ps1` queries Docker,
`scripts\compose-files.ps1` writes the files). Options that the default `compose.yml` does not contain are written to
`compose.override.yml`. The previous container is renamed to `<name>-before-update` until the new one has started. A
container with the same name that was not created by the installer is migrated only after confirmation. The same applies
to a container with data that would be lost.

**Containers without a volume for the data.** If the n8n data is stored inside the container, an update would delete it.
The installer therefore copies it to a new Docker volume, together with the database file if that is in a different
folder, and compares the number of files and their total size before it replaces the container. A container that was
created with `--rm` is deleted when it stops, so it is paused (`docker pause`) while the data is copied, and stopped
only when the copy is complete. If an error occurs before that, the container is resumed. While it is paused,
`n8n-installer.ini` contains its ID (`change_paused`). After an interruption, the first page shows that the container is
paused, and the installer asks whether to resume it when it is closed without an installation.

## n8n Assistant sandbox

The n8n Assistant is available since n8n version 2.35.0. It creates workflows from text input, and n8n requires a
sandbox for the code that it generates. *Install the n8n Assistant sandbox* on the page *Docker Settings* installs the
sandbox that the [n8n documentation](https://docs.n8n.io/deploy/host-n8n/install-options/install-using-docker-compose)
describes for Docker Compose. The option is off by default, an express install never installs the sandbox, and the
security warning of n8n is shown below the option. The sandbox can be added to new installations, to existing
installations and with *Move to Docker*. If it is not available, the option is disabled and the reason is shown: the n8n
version does not include the Assistant, `compose.yml` was modified and does not contain the sandbox, or `.env` specifies
a different sandbox.

`compose.yml` is identical with and without the sandbox. The four services are in a Docker Compose profile and run only
if `.env` contains the line `COMPOSE_PROFILES=sandbox`. None of them publishes a port on the computer.

| Service | Function |
|---|---|
| `sandbox-certs` | creates the certificates for the connection between the next two services, then exits |
| `sandbox-api` | the API that n8n connects to |
| `sandbox-runner-1` | runs the code in its own Docker instance and is therefore `privileged`. It downloads the required image itself. |
| `sandbox-searxng` | web search, with the settings in `searxng-settings.yml` |

The settings that Setup adds to `.env` are in `templates\sandbox.env`: the profile, the version, the addresses for n8n,
and four secrets that are unique to each installation.

**Installation order.** Setup installs and checks n8n first, in the same way as without a sandbox. It then starts the
sandbox, and `scripts\wait-sandbox.ps1` waits until it can run code and search the web. The progress of the image
download of the runner is shown. If the sandbox does not start, n8n stays installed, and the last page shows the error
message of Docker or of the service that failed. Start n8n starts the services in the same order. If a download is
required, it starts after n8n is ready.

**Updates.** An update or repair of n8n also installs the latest version of the sandbox (tag `stable` on Docker Hub).
The two volumes of the sandbox do not contain user data, so the previous containers and volumes are deleted and created
again. *Restore a backup* restores the version that is recorded in the backup. Clearing the option or uninstalling n8n
removes the sandbox from Docker, even if the n8n data is kept.

## npm global install

n8n requires Node.js v24 (any v24 release that the n8n version supports). The page shows which version is installed, and
what Setup will do. Nothing is installed before *Install* is clicked:

* **A suitable Node.js v24** is used as it is: the one on `PATH`, one that nvm for Windows has installed, or one from
  the Node.js installer that is not on `PATH`.
* **nvm for Windows:** Setup runs `nvm install 24`. Administrator rights are not required, and the selected Node.js
  version (`nvm use`) does not change.
* **No Node.js, or another version:** Setup downloads the Windows Installer package of the latest Node.js v24 release
  from nodejs.org, verifies it with its published SHA-256, and runs it with `msiexec.exe`. Windows prompts for
  administrator rights. An older version of the Node.js installer is replaced. The Node.js installer does not replace a
  later version, so Setup removes that one first, and Windows prompts twice. A Node.js from another source (for example
  a folder with the extracted files) is not changed.

Programs that use the Node.js to be replaced are listed and must be closed. Setup can end them after confirmation. If
Node.js cannot be installed, the message shows the error from the log of Windows Installer, which is stored in the same
folder as the log files of Setup. n8n is changed only after Node.js v24 is ready. If the new version of n8n does not
start, the previous version is restored and runs with Node.js v24.

Setup records the folder of this Node.js (`node_dir`) and of the global npm packages (`npm_root`) in
`n8n-installer.ini`. If this Node.js is not the first one on `PATH`, or if it belongs to nvm for Windows,
`start-n8n.cmd` puts its folder first. With nvm for Windows, each Node.js version has its own global packages. Setup
therefore removes the n8n that it installed with a previous version, unless another installation uses it. Uninstalling
n8n does not remove Node.js.

## WSL2

The installer uses an existing Linux distribution. If there is none, it installs Ubuntu (see [Required
components](#required-components)). In the distribution, the installer:

* detects the default user, its home folder, the Linux distribution and the installed Node.js version
* creates the default user if the distribution was installed but never opened
* installs Node.js v24 if required: from the system packages as root (Debian and Ubuntu, Fedora and Red Hat, Arch,
  openSUSE, Alpine on ARM), replacing an older version, or with nvm, next to the older version, if Node.js belongs to a
  user and is managed by nvm
* installs its own Node.js v24 in all other cases, and if the packages or nvm fail: Alpine, distributions that the
  installer does not know, a Node.js without npm, nvm without bash. The official file is downloaded from nodejs.org,
  verified with its published SHA-256 and extracted to a folder in `/opt/n8n-installer`, for example
  `node-v24.24.0-linux-x64`. n8n is installed in the same folder. There are no links to this Node.js and it is not added
  to the PATH, so other programs are not affected. Updates and repairs replace it as in an npm folder install, and
  uninstalling n8n deletes the folder
* tests the internet connection in Linux if a step fails that requires it. If Windows has a connection and Linux does
  not, the installer offers to restart WSL2 (`wsl --shutdown`) and runs the step again. This closes all running Linux
  programs, so it is never done without confirmation. n8n is stopped properly first
* waits on the page *Required Components* if WSL2 does not respond within 15 seconds, and asks it again until it
  responds. The button *Restart WSL2* restarts it. If WSL2 cannot be shut down, the installer offers a forced shutdown
  and then a restart of Windows, and continues after it. A silent install ends with an error message instead
* installs n8n v2 (the latest version that supports the installed Node.js) with `npm install -g`: as root if Node.js is
  installed system-wide, as the user if Node.js is installed in the home folder of the user
* creates `start-n8n.cmd`, `stop-n8n.cmd` and the settings file in the installation folder. `stop-n8n.cmd` is required
  because closing the window of n8n does not always stop it in Linux
* removes the n8n that an earlier installation in the same folder installed with a different Node.js version (with nvm,
  each Node.js version has its own global packages), unless another installation uses it

The names of the distribution, the user and the folders can contain spaces and special characters. `wsl.exe` reads a
name after `-d` only up to the first space. A distribution whose name contains other characters than letters, digits,
`.`, `_` and `-` is therefore called with `--distribution-id`, which requires WSL version 2.6.1 or later. The installer
offers to update WSL2 in this case.

In a custom install, the installer offers to convert a distribution that uses WSL1 to WSL2, because the file locking of
the n8n database is not reliable with WSL1 (`ConvertDistribution` in `code\wsl.iss`). This is the first step after a
click on *Install*. It stops n8n, creates a backup of the distribution with `wsl --export` in
`%LOCALAPPDATA%\n8n-installer` and runs `wsl --set-version`. The backup and the new virtual disk each require as much
disk space as the distribution. The result is verified with the list of the distributions and a command in Linux:

* The distribution uses WSL2: the backup is deleted.
* The distribution still uses WSL1: the backup is deleted, and the installer asks whether to try again or to continue
  with WSL1.
* The distribution cannot be started: the installer offers to restore the backup as a new distribution, for example
  `Ubuntu-restored`, and installs n8n in it. The previous distribution and the backup are kept.

If WSL2 is not installed, the installer first offers to install it, which requires a restart of Windows. Updates,
repairs and silent installations do not convert distributions. `wsl --set-version` cannot convert a distribution whose
name contains spaces or special characters.

n8n stores its data in the Linux file system, in `.n8n` in the home folder of the default user (in File Explorer:
`\\wsl$\<distribution>\home\<user>\.n8n`). Uninstalling removes n8n from the distribution and keeps the data by default.
If the data is to be deleted, a copy on the desktop is offered first. Node.js and the distribution are not changed.

WSL2 runs Linux in a virtual machine and makes its ports accessible from this computer only. For *Allow access from
other devices on the network*, the installer therefore adds a port forwarding in addition to the rule in Windows
Firewall: `netsh interface portproxy` from `0.0.0.0` to `[::1]`, where Windows provides a port that n8n listens on at
`::` in Linux. Both addresses stay the same when WSL2 restarts. Before n8n is installed, the installer tests the
connection with a small web server in Linux. If the connection fails, the port forwarding is removed, and n8n is
accessible from this computer only. The network modes `mirrored`, `consomme` and `virtioproxy` and distributions with
WSL1 do not require a port forwarding. An address that was set in `N8N_LISTEN` manually is not changed. In this case, no
port forwarding is added.

## Silent installation

```
n8n-Windows-Community-Installer.exe /VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /METHOD=folder /PORT=5678
```

`/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR= /LOG=` are switches of Inno Setup
([documentation](https://jrsoftware.org/ishelp/index.php?topic=setupcmdline)). Switches of this installer:

| Switch | Description |
|---|---|
| `/METHOD=docker\|folder\|global\|wsl` | Install option. Default: Docker if Docker is running, npm folder install if it is not. `/METHOD=docker` with the folder of an installation without Docker migrates it to Docker. |
| `/PORT=5678` | Port of n8n. The next port is used as well. |
| `/LAN=1` | Allows access from other devices on the network. Adds a rule to Windows Firewall, and for WSL2 a port forwarding, if the installer runs as administrator. |
| `/DESKTOP=1` | Creates a desktop shortcut for Start n8n (default for silent installations: no shortcut). |
| `/ADDPATH=1` | npm folder install only: adds `n8n` to PATH. |
| `/TZ=<time zone>` | Time zone for scheduled workflows, as a [tz database name](https://en.wikipedia.org/wiki/List_of_tz_database_time_zones). Default: the time zone of Windows for new installations, the current setting for existing installations. |
| `/CHECKUPDATES=0` | Disables the update check of Start n8n. |
| `/UNVERIFIEDNODES=1` or `0` | Allows or blocks unverified community nodes. Default for new installations: the default of n8n (allowed in n8n v2, blocked in n8n v3). Existing installations keep the current setting. |
| `/DOCKERNAME=` `/DOCKERVOLUME=` | Names of the Docker container and the data volume. |
| `/DOCKERVERSION=2` | Installs the latest version of n8n v2 in Docker. Default for new installations: the latest version of n8n v3. |
| `/DOCKERTAG=2.50.17` | Installs a specific version of n8n in Docker. |
| `/SANDBOX=1` or `0` | Installs or removes the n8n Assistant sandbox. Installing it also requires `/METHOD=docker`. Default: not installed in new installations, unchanged in existing installations. |
| `/WSLDISTRO=Ubuntu` | WSL2 distribution. |
| `/BACKUP=0` | Changes an existing installation without a backup. Rollback is not available in this case. |
| `/UPDATE=<folder>` | Not for silent installations: selects *Update n8n* for the installation in this folder on the first page, and updates the installer first if a new version is available. Used by *Update n8n* in the Start menu. |

With the folder of an existing installation, a silent installation updates it and preserves its settings. Switches only
change the corresponding settings. If a new version of the installer is available, this is recorded in the log.

Setup adds `/WAITFOREXIT` when it starts its new version (it waits until the previous one has closed), and `/CONTINUE`
when it continues after a restart of Windows.

A silent installation checks all requirements first and does not wait for input. If an error occurs, it ends with a
non-zero exit code and an entry in the log:

* `1`: the settings or the computer must be changed first. This includes questions that require confirmation, for
  example to replace a Docker container, to install an older version of n8n, or to use a folder that contains other
  files or n8n with a different install option. It also includes an npm global install that requires Node.js v24 to be
  installed, unless it is run as administrator or nvm for Windows is installed: a silent installation does not prompt
  for administrator rights. For Docker, it includes a missing Docker Desktop, Windows containers and missing Docker
  Compose (see [Required components](#required-components)).
* `3`: the installation has started and failed, or the backup failed (in this case, nothing was changed).

The uninstaller supports `/DELETEDATA=1` to delete the data as well. It ends with a non-zero exit code if items could
not be removed. The log contains the items and the reasons, and the uninstaller can be run again.

Log files are stored in `%LOCALAPPDATA%\n8n-installer\logs`.

## Build

Requires Inno Setup version 6.7 or later:

```
ISCC.exe installer\n8n-installer.iss
```

The installer is written to `installer\dist\n8n-Windows-Community-Installer.exe`. GitHub Actions runs the same build
with a pinned copy of the compiler that is verified by checksum. The workflow is started manually: open the **Actions**
tab, select **Installer** and **Run workflow**, and select the options.

* No option: build only (about one minute). The installer is available as a download on the page of the run.
* **publish**: builds the release version of the installer and commits it to the selected branch as
  `n8n-Windows-Community-Installer.exe`, with its checksum in `SHA256SUMS.txt`. The `.exe` in the repository is created
  in this way.
* **tests**: also runs the tests described below on Windows (about 20 minutes).

```
n8n-installer.iss   main script: settings, files, shortcuts
code\               wizard and installation logic, one file per component (Inno Setup Pascal Script)
scripts\            helper scripts included in the installer: PowerShell, and JavaScript for the n8n container
templates\          start scripts, settings files and Read me files that are created in the installation folder
assets\             icon and wizard images
tests\              Test-Install.ps1 (end-to-end test), Test-DryRun.ps1 (all install options in test mode),
                    Test-Helpers.ps1 (PowerShell scripts with simulated Docker and WSL programs),
                    Test-Updates.ps1 (update check with a simulated web server),
                    Test-Docker.ps1 (compose.yml, .env and the Docker scripts with a real Docker)
```

## Tests

* **GitHub Actions** with the option *tests* builds the installer and runs `tests\Test-Install.ps1` on Windows for npm
  folder install and npm global install: install, start n8n, wait until it responds, stop it, reinstall (data and
  settings must be preserved), reinstall while n8n is running, uninstall (keep the data), install, uninstall and delete
  the data. It also runs the PowerShell scripts with Windows PowerShell version 5.1 and queries Docker Hub for the n8n
  versions. `tests\Test-Helpers.ps1` runs the scripts that query Docker and WSL with simulated versions of `docker.exe`
  and `wsl.exe` that work, return errors or unexpected output, fail without a message, or do not respond, and checks
  that each case returns the correct state. The test uses drive D: for the installation and the npm cache: drive C: of
  the GitHub runners is too slow for the thousands of small files of npm. An installation of n8n takes more than 20
  minutes on it (with or without this installer), compared with about 6 minutes on D:. While the installer is running,
  the test logs the started programs and the log of the installer every minute, and stops an installer that takes longer
  than 25 minutes, so that a blocked run also ends with logs.
* **Docker and WSL2 are not available on the GitHub runners.** `tests\Test-DryRun.ps1` runs the installer and the
  uninstaller in test mode for all install options and checks the commands that they would run (the Docker command line,
  names, ports, removed items). `-Only "^docker"` runs only the cases with matching names. It also runs the uninstaller
  while a file is in use, which must end with an error code. To test Docker and WSL2 with an actual installation, use a
  computer that has them: `powershell -File installer\tests\Test-Install.ps1 -Installer
  .\n8n-Windows-Community-Installer.exe -Method docker -Dir C:\n8n-test-docker` (or `-Method wsl -WslDistro Ubuntu`),
  and run the wizard once manually. With `-UpdateFrom <an older n8n-Windows-Community-Installer.exe>`, the same test
  checks the update from that version.
* **Update check:** `powershell -NoProfile -ExecutionPolicy Bypass -File installer\tests\Test-Updates.ps1` is run
  manually. It uses a simulated web server for npm, Docker Hub and GitHub that returns a later, the same or an earlier
  version, an error, an invalid response, or no response.
* **Docker files and scripts:** `powershell -NoProfile -ExecutionPolicy Bypass -File installer\tests\Test-Docker.ps1`
  requires a running Docker and downloads two versions of n8n (about 1 GB each). It starts n8n from `compose.yml` and
  `.env`, runs Code nodes in both languages, migrates containers that were created with different options, copies data
  to a volume for the migration, and starts the n8n Assistant sandbox. All items that it creates in Docker are named
  `n8n-test-...` and are removed at the end. `-Only made` runs one part.

### Test mode

`/DRYRUN` runs an installation without changes. Only the uninstaller and `n8n-installer.ini` are written to the
installation folder, so that the uninstaller can be tested. The uninstaller supports `/DRYRUN` as well: it logs the
programs that it would start (for example `docker rm`) and does not start them. The following switches are only
available together with `/DRYRUN`.

General:

| Switch | Description |
|---|---|
| `/DRYRUN=fail` | All programs that the installer would start return an error. `/FAKETOOLSAID="text"` is their output, with `\|` between the lines. With `/FAKEFAIL="text"`, only programs with this text in the command line fail. |
| `/SLOW=3` | Each step takes 3 seconds. |
| `/SHOWFILES` | Logs the start script, the settings file and the Read me with all values. |
| `/SHOWMESSAGES` | Logs the text of message boxes and of the last page, with the line breaks in long paths. |
| `/FAKECHOICE=express` | Selection on the first page: `express`, `express-with-docker`, `express-without-docker`, `update`, `upgrade`, `move`, `restore` or `custom`. |
| `/FAKEROW=2` | Selects the second backup in the list. |
| `/FAKEBROWSE="D:\n8n"` | The new location of an installation folder that was moved, selected with **Browse...** (empty: canceled). |
| `/FAKEANSWER=yes` | Answers all questions with `yes` or `no` (default: the default button). `yes;no` answers them in order. |
| `/FAKEBUTTONS="Try again;Roll back to n8n version 2.46.6"` | Buttons that are clicked, in order. |
| `/FAKECLICK="Try again\|Install\|"` | Buttons that are clicked each time the page "Required Components" has stopped, in order. Without this switch, the installation is canceled. `Update installer` clicks this button on the first page. |
| `/FAKEDOWNLOAD="<error>\|canceled\|"` | Results of the downloads, in order: an error, or a click on **Cancel**. Empty: successful. |
| `/FAKEHELD="node_modules;n8n-update"` | Files and folders that are in use by another program and cannot be renamed or deleted. `/FAKEHELDFOR=1`: only until Setup has checked once which program uses them. |
| `/FAKEUSER="<name>\|<path>\|<kind>;..."` | Programs that use the port or these files. Kinds: `window`, `console`, `background`, `child` (started by the previous one), `service`, `protected` (a service that Windows protects), `explorer`, `system` or `critical`. `\|admin` at the end: the program runs as administrator. |
| `/FAKECLOSE="no\|"` | Whether the programs are closed, for each time that Setup waits for them (`no`, or empty for yes). |
| `/FAKEPROCESSES="<ID>\|<parent ID>\|<name>\|<command line>;..."` | Running programs. `!` before the ID: the program runs as administrator. `+` before the ID: it was started after Setup stopped those. |
| `/FAKEADMIN="no\|5\|"` | Results of the prompts of Windows for administrator rights, in order: `no` (not granted), the exit code of the command, or empty for success. `1@3`: exit code 1, and only the first two parts of the command had an effect. `/FAKEADMINMSG="<message>"` is the output. |
| `/FAKEZONE="Greenland Standard Time"` | Time zone of Windows. |
| `/FAKEPATH="C:\bin;D:\tools"` | `PATH` with which the installer was started. |

Detected programs and versions:

| Switch | Description |
|---|---|
| `/FAKEDOCKER=ready` | State of Docker: `ready`, `windows` (Windows containers), `stopped`, `timeout`, `failed`, `missing`, `error` or `nocompose`. |
| `/FAKEDOCKERMSG="<message>"` | Error message of Docker, or `installed` if Docker Desktop is installed and `docker.exe` is not found. |
| `/FAKEDOCKERLATER="stopped\|"` | State of Docker when it is checked again, in order. Empty: unchanged. |
| `/FAKEDOCKERHAS="8160437862;8"` | Memory (bytes) and number of CPU cores available to Docker. |
| `/FAKEDESKTOP=none` | `docker.exe` without Docker Desktop. `new`: Docker Desktop has not been started yet. `user`: it is installed for the current user (default: for all users). |
| `/FAKESYSTEM="build=19044;server=yes"` | Properties of the computer: `build` and `server` (Windows), `memory` (GB), `wsl` (a version, `inbox` or `missing`), `platform` (Virtual Machine Platform), `virtualization` and `slat` (`yes` or `no`). |
| `/FAKENODE=24.11.0` | Node.js version on `PATH` (empty: not installed). `/FAKENODEMSG="<message>"` is the error of the check. `/FAKENPM=`: without npm. |
| `/FAKENODEMSI=24.10.0` | Node.js version of the Node.js installer, if it is not the one on `PATH` (empty: not installed). `!` at the end: it does not start. |
| `/FAKENVM="C:\nvm\|22.22.2;24.10.0"` | Folder of nvm for Windows and the Node.js versions in it. |
| `/FAKESILENT=user` or `admin` | A silent installation without or with administrator rights. Without this switch, the test mode acts as if a user could answer the questions of Setup and the prompt of Windows. |
| `/FAKEMSI="1602;0"` | Exit codes of `msiexec.exe`, in order. `1603:22.20.0` specifies the Node.js version that is installed after that (`1603:` for none, `!` as above). `/FAKEMSILOG=<file>` is the log of Windows Installer. |
| `/FAKEFOLDERNODE=22.24.0` | Node.js version in the installation folder. |
| `/FAKEWSL="Ubuntu\|2\|Running;Debian\|1\|Stopped"` | Distributions (empty: none). A fourth field is the ID of the distribution. Letters outside ASCII are written as `%u00F6`. `/FAKEWSLEXE=missing`: `wsl.exe` does not exist. |
| `/FAKEWSLMSG="<state>\|<message>"` | State of WSL2 (`none`, `missing`, `timeout`, `failed` or `error`) and its error message. With `timeout`, WSL2 responds after Setup has waited or has restarted it. |
| `/FAKEWSLWAIT="restart\|canceled\|"` | Results of waiting for WSL2, in order: `restart` (a click on **Restart WSL2**) or `canceled` (a click on **Cancel**). Empty: WSL2 responds. |
| `/FAKEUPDATES=<file>` | Result of `check-updates.ps1`: the latest versions for existing installations, the latest versions of n8n for all install options (`npm`, `docker2` and `docker3`), and the latest version of the installer with `address`, `sha256` and `size`. |
| `/FAKEHUB=3.6.8` | Versions on Docker Hub (or two, `2.50.18;3.6.8`). A version that starts with `1.` is the latest sandbox. `/FAKEHUBMSG="<reason>"` is the error. |
| `/FAKENUMBER=2.50.18` | Version of the downloaded image. |
| `/FAKEUSEDPORTS="5678;5690:1234"` | Ports that are in use, with the process ID after the colon. `/FAKEPORTTAKEN=2`: the port is in use for the first two checks. `/FAKEPORTSMSG="<message>"` is the error of the check. |
| `/FAKEPORTUSER=web` | Result of `port-user.ps1`: the Docker container or the Linux distribution that uses the port. `/FAKEPORTUSERMSG="<message>"` is its error. |
| `/FAKEFIREWALL="blocked\|<rule>\|{<ID>}"` | Result of `firewall.ps1`: `closed` (default), `allowed`, `allowed\|<rule>`, `blocked\|<rule>\|<IDs of the rules from a canceled prompt>\|<rule of the user>`, `off`, `off\|<product>`, `all-blocked`, `policy` or `error\|<message>`. |
| `/FAKERULES="n8n (port 5678)\|public"` | Existing rules of this installer in Windows Firewall, separated by `;`. `\|public`: the rule applies to public networks as well. `\|off`: it is disabled. |
| `/FAKENETWORKS="private public"` | Types of the connected networks: `private` (default), `public` or `domain`. |

Data, backup and start:

| Switch | Description |
|---|---|
| `/FAKEMOUNT="volume\|/home/node/.n8n\|n8n_data;bind\|/files\|D:\files"` | Volumes and folders of the container (empty: none). `\|readonly` or `\|file` at the end: Docker cannot copy files to this item. |
| `/FAKEMOUNTBACKUP=` `/FAKEMOUNTFILE=` | The same for the files of a backup, and for its `compose.yml` with the current `compose.override.yml`. |
| `/FAKEPROBLEM="<reason>"` | Error if the data location cannot be determined. |
| `/FAKEPLACE=<folder>` | Data folder in the settings of a backup. `/FAKEINPLACE=<number>` is the number of existing files in the restore location. |
| `/FAKEDATASIZE=300` | Size of the data in MB. |
| `/FAKEVOLUME=gone` | The Docker volume of the installation does not exist. With WSL2, the distribution contains neither n8n nor its data. |
| `/FAKEBACKUP="<reason>"` | The backup fails with this error. |
| `/FAKENODATABASE` | The n8n database is not part of the data. |
| `/FAKESETTINGS="NAME=value\|NAME=value"` | Settings of the container. The other install options read their settings file. |
| `/FAKESTART=ready` | Result of the start: `ready`, `runners` (only the task runner container fails), `failed` or `late`. `failed;ready` is for consecutive starts. `/FAKESTARTMSG="<message>"` is the error message of n8n. |

Docker Desktop:

| Switch | Description |
|---|---|
| `/FAKESIGNATURE="<message>\|"` | Results of the signature check, in order. Empty: signed by Docker. |
| `/FAKEDESKTOPSETUP="5\|listed\|"` | Results of the installer of Docker Desktop for installations and updates, in order: the exit code of an error, or `listed` if Docker Desktop is only listed as installed. Empty: successful. |
| `/FAKEDESKTOPSTART="closed\|failed:<message>\|"` | Results of starting Docker Desktop, in order: `closed`, `missing`, `failed`, `unknown` (this version does not have the command), `canceled` (a click on **Cancel**) or `restart` (a click on **Restart Docker Desktop**). Empty: successful. |

Docker Compose, migration and sandbox:

| Switch | Description |
|---|---|
| `/FAKECONTAINERS="n8n;n8n-2"` | Docker containers. |
| `/FAKEDATA=2.50.17` | Latest version that used the data (`2`, `none` or `"error: <reason>"`). |
| `/FAKEPULL=norunner` | The task runner image cannot be downloaded. |
| `/FAKERUNNERS=0` | No task runner container. |
| `/FAKENAMES=<file>` `/FAKEMADE=<file>` | Results of `docker-names.ps1` and `docker-settings.ps1`. |
| `/FAKEPARTS=<file>` | Containers, networks and volumes that the uninstaller finds. |
| `/FAKEOLD=<file>` `/FAKEFOUND=<file>` | Results of `read-settings.ps1` and `moved-workflows.js`. |
| `/FAKEROWS=` | Clicks *Update addresses* in a silent test. `/FAKEROWS="1;3"` selects these addresses. `/FAKECHANGED=<file>`: result of the update. |
| `/FAKENETSH="0.0.0.0 5678 172.20.1.2 5678"` | Port forwardings of Windows, separated by `;`. The simulated `netsh` commands change them. |
| `/FAKESANDBOX=failed` | The sandbox does not start, with the error in `/FAKESANDBOXMSG="<reason>"`. |

WSL2:

| Switch | Description |
|---|---|
| `/FAKEWSLUSER=user` | Default user (or `root`). `none`: commands cannot be run in Linux. `/FAKEWSLHOME="/home/my name"`: home folder of this user. |
| `/FAKEWSLOS=ubuntu` | Linux distribution (`fedora`, `alpine` and others). |
| `/FAKEWSLNODE=24.11.0` | Installed Node.js version (`none`, `22.11.0`). `/FAKEWSLNVM`: Node.js is installed in the nvm folder of the user. `/FAKEWSLNODEDIR="/opt/my node/bin"`: folder of Node.js. |
| `/FAKEWSLPREFIX=/home/user/.npm-global` | Global npm folder. |
| `/FAKEWSLN8N=2.40.0` | Installed n8n version. `/FAKEWSLRUNS=<path of this n8n>`: it is running. |
| `/FAKEWSLNONPM` | npm is not installed. `/FAKEWSLNOBASH`: bash is not installed. |
| `/FAKEWSLMACHINE=x86_64` | Processor (`aarch64` and others). `/FAKEWSLLIBC=musl`: C library (Alpine has it without this switch). |
| `/FAKEWSLNET="none\|ok\|"` | Results of the internet connection tests in Linux, in this order (`ok` or `none`). `/FAKENET=none`: Windows has no internet connection. |
| `/FAKEWSLSHUTDOWN="stuck\|ok\|"` | Results of the WSL2 shutdowns, in this order. `stuck`: WSL2 does not shut down within 15 seconds. |
| `/FAKEWSLNETMODE=mirrored` | Network mode of WSL2 (`nat` without this switch; empty: `wslinfo` does not exist). `/FAKEWSLNOIPV6`: IPv6 is disabled in Linux. |
| `/FAKEFORWARDTEST="loopback:<error>\|lan:<error>\|"` | Results of the connection tests for access from other devices, in order: no connection to `[::1]`, or to the address of this computer in the network. Empty: successful. |
| `/FAKEIPHELPER=stopped` | The Windows service IP Helper is not running. `disabled`: it cannot be started. |
| `/FAKEWSLNOTAR` | tar is not installed in Linux. |
| `/FAKEWSLUPDATED=2.5.10` | WSL version after Setup has updated it (`3.1.0` without this switch). |
| `/FAKEWSLINSTALL="failed:<message>\|ok\|"` | Results of `wsl --install <distribution>`, in this order: `ok`, `ok1` (installed as WSL1), `failed:<message>`, `notfound` (not available for download), `store` (not listed after the installation) or `canceled`. |
| `/FAKEUSERNAME="Ken Doe"` | Windows user name. The name of the new Linux user is derived from it. |
| `/FAKEWSLOOBE` | The distribution was installed but never opened. |
| `/FAKEWSLSIZE="90000000\|800"` | Size of the distribution in MB before each conversion to WSL2 (`1024` without this switch; `unknown`: Linux does not return it). |
| `/FAKEWSLCONVERT="ok\|failed:<message>\|broken:<message>"` | Results of the conversions to WSL2, in this order. `broken`: the distribution cannot be started afterwards. |
| `/FAKEWSLIMPORT="failed:<message>"` | The backup of the distribution cannot be restored. |

## Code signing

The `.exe` is not signed, so Windows SmartScreen shows a warning at the first start ("Windows protected your PC": **More
info**, **Run anyway**). An application for free code signing for open source projects from the [SignPath
Foundation](https://signpath.org/) is planned. All tools and services used by this project are free of charge.
