START AND STOP
----------------------------------------------------------------
n8n runs in the Linux distribution "@@DISTRO@@" in WSL2 (Windows Subsystem for
Linux). Only the start and stop scripts are stored in Windows.

   Start   "Start n8n" in the Start menu or on the desktop, or start-n8n.cmd in
           the installation folder. The web browser opens when n8n is ready (the
           window displays "Editor is now accessible"). The first start can take
           a minute. An n8n account must be created at the first start.
   Stop    Press Ctrl+C in the n8n window, or select "Stop n8n" in the Start
           menu (stop-n8n.cmd in the installation folder). "Stop n8n" also works
           if the window is closed. n8n completes running workflows first, which
           can take 30 seconds. If "Terminate batch job (Y/N)?" is displayed,
           press Y, then Enter.

If the web browser does not open, go to @@URL@@


INSTALLATION IN WSL2
----------------------------------------------------------------
   Linux distribution   @@DISTRO@@
   Linux user           @@WSL_USER@@ (runs n8n)
   Node.js version      @@WSL_NODE@@
   n8n                  Installed @@WSL_RUNAS@@
   Listen address       @@WSL_LISTEN@@, port @@PORT@@ (task runner: port @@BROKER_PORT@@)


SETTINGS
----------------------------------------------------------------
"n8n settings" in the Start menu opens this file in Notepad:

   @@APP_DIR@@\n8n-env.cmd

The file contains the port, time zone and optional settings. Start n8n again
after changing the file. Updates preserve all changes.

GENERIC_TIMEZONE specifies the time zone for scheduled workflows. If the line is
missing or starts with "rem", n8n uses its default, America/New_York. Line for
the time zone of this computer:

   set "GENERIC_TIMEZONE=@@TZ@@"


FILES
----------------------------------------------------------------
Workflows can read and write files in this folder ("n8n files" in the Start
menu):

   @@FILES_FOLDER@@


DATA LOCATION
----------------------------------------------------------------
Workflows, credentials and settings are stored in this folder in @@DISTRO@@:

   @@WSL_DATA@@

Path in File Explorer:

   @@WSL_DATA_WIN@@

N8N_USER_FOLDER is set to @@WSL_USER_FOLDER@@. n8n creates the folder .n8n in it.
Do not add .n8n to the setting. Store the data in the Linux file system. On a
Windows drive (/mnt/c), the n8n database is very slow, and file locking errors
can occur.

The encryption key for the credentials is stored in the file "config" in this
folder. To display it, run this command in a Command Prompt:

   wsl @@WSL_ARG@@ --exec cat "@@WSL_DATA_ARG@@/config"

To copy the folder to the desktop, stop n8n, then run this command in a Command
Prompt:

   robocopy "@@WSL_DATA_WIN@@" "%USERPROFILE%\Desktop\n8n-backup" /E


NETWORK ACCESS
----------------------------------------------------------------
@@WSL_NETWORK@@

COMMANDS (Command Prompt)
----------------------------------------------------------------
Open a Linux shell:       wsl @@WSL_ARG@@
Shut down WSL:            wsl --shutdown@@WSL_PASSWORD@@

Start n8n without the start script (one line):

   wsl @@WSL_ARG@@ --exec sh -c "PATH=@@WSL_PATH@@; export PATH; export N8N_USER_FOLDER=@@WSL_USER_FOLDER_WORD@@; export N8N_PORT=@@PORT@@; export N8N_RUNNERS_BROKER_PORT=@@BROKER_PORT@@; export N8N_LISTEN_ADDRESS=@@WSL_LISTEN@@; exec n8n start"

Start n8n in a Linux shell:

   PATH=@@WSL_PATH@@; export PATH
   export N8N_USER_FOLDER=@@WSL_USER_FOLDER_WORD@@
   export N8N_PORT=@@PORT@@
   export N8N_RUNNERS_BROKER_PORT=@@BROKER_PORT@@
   export N8N_LISTEN_ADDRESS=@@WSL_LISTEN@@
   n8n start

The PATH line is required, because the shell can use a different version of
Node.js than this installation.

Stop all instances of n8n that run as @@WSL_USER@@ in @@DISTRO@@ ("Stop n8n" in the
Start menu stops only the n8n of this installation):

   wsl @@WSL_ARG@@ --exec pkill -f "n8n start"

Check whether n8n is listening:

   wsl @@WSL_ARG@@ --exec sh -c "ss -tln | grep @@PORT@@"

Update n8n manually. Stop n8n and copy the data first. ("Update n8n" in the
installer includes these steps. In both cases, n8n remains on v2.)

   wsl @@WSL_ARG@@@@WSL_SU@@ --exec sh -c "PATH=@@WSL_PATH@@; export PATH; @@WSL_PREFIX@@npm install -g @@NPM_SPEC@@ --allow-scripts=sqlite3"


MANUAL UNINSTALL
----------------------------------------------------------------
Only required if n8n cannot be uninstalled in Windows Settings > Apps. These
steps remove n8n from @@DISTRO@@ and the files in the installation folder.
@@WSL_STAYS@@

   1. Stop n8n.
   2. Uninstall n8n:
         wsl @@WSL_ARG@@@@WSL_SU@@ --exec @@WSL_REMOVE@@
@@WSL_UNFORWARD@@   @@WSL_LAST_STEP@@. Optional: delete the installation folder @@APP_DIR@@

Workflows, credentials and settings remain in @@WSL_DATA@@ until this folder is
deleted. If n8n is installed again, it uses this data.


TROUBLESHOOTING
----------------------------------------------------------------
n8n does not start:
   - Check whether port @@PORT@@ is available:
        netstat -ano | findstr :@@PORT@@
   - Check whether n8n runs in @@DISTRO@@:
        wsl @@WSL_ARG@@ --exec sh -c "PATH=@@WSL_PATH@@; export PATH; n8n --version"

The message "n8n: not found" is displayed:
   - The start script sets PATH. If Node.js in @@DISTRO@@ was changed after the
     installation, run the installer again.

The web page does not open:
   - Check whether the n8n window is open.
   - Try http://127.0.0.1:@@PORT@@ and http://localhost:@@PORT@@
   - Check N8N_LISTEN in n8n-env.cmd. Value of this installation:
        set "N8N_LISTEN=@@WSL_LISTEN@@"
   - Restart WSL:
        wsl --shutdown
   - If %USERPROFILE%\.wslconfig contains localhostForwarding=false, remove this
     line. It disables access through localhost.

Database or permission errors:
   - Check the owner of the data:
        wsl @@WSL_ARG@@ --exec ls -la "@@WSL_DATA_ARG@@"
   - The files must belong to @@WSL_USER@@, not to root.
