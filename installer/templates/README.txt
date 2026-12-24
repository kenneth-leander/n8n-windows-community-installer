================================================================
 n8n
 Installed with the n8n Windows Community Installer version @@VERSION@@
================================================================

This is an unofficial community installer. It is not affiliated with n8n GmbH.

   n8n documentation     https://docs.n8n.io
   n8n community         https://community.n8n.io
   n8n website           https://n8n.io
   Installer issues      @@PROJECT_URL@@/issues


INSTALLATION
----------------------------------------------------------------
   Install option        @@METHOD@@
   n8n version           @@N8N_VERSION@@
   Address               @@URL@@
   Installation folder   @@APP_DIR@@
   Data location         @@DATA_TABLE@@
   Installed on          @@DATE@@


@@METHOD_TEXT@@

DATA AND BACKUPS
----------------------------------------------------------------
Workflows, credentials, executions and settings are stored in:

   @@DATA_LIST@@

The encryption key is created when n8n starts for the first time and is stored
in the same location. Credentials cannot be decrypted without this key.

A backup is created before every update. It includes the n8n data, the
encryption key and the settings file. The last three backups are kept in:

   @@APP_DIR@@\backups

To restore a backup, run the installer and select "Restore a backup". Restoring
a backup from before "Move to Docker" also reverts the migration.
To create a backup, run the installer and select "Update n8n" or "Repair n8n".

Store a copy of the latest backup on a different drive. Backups contain the
credentials and the encryption key. Do not share them.

Not included in backups: files in "n8n files", PostgreSQL databases and folders
specified in the settings.

Manual backup: stop n8n, then copy the complete data location. Exported
workflows are not sufficient. A copy created while n8n is running can be
damaged.@@COPY_TEXT@@


UPDATES
----------------------------------------------------------------
Start n8n checks for new versions of n8n and of the installer at most once a
day. To update:

@@HOW_TO_UPDATE@@

The install option, folder, port, settings, workflows and credentials are
preserved. If the new version does not start, the installer restores the
previous version and its data.@@NEXT_VERSION@@

To disable the update check, set N8N_CHECK_UPDATES to 0 in the settings file.
If the line is missing, add it:

   @@SETTINGS_FILE@@
   @@CHECK_OFF@@


UNINSTALL
----------------------------------------------------------------
Open Windows Settings > Apps, select n8n Windows Community Installer, then
select Uninstall. Workflows, credentials and settings are kept by default. If
they are deleted, the backups in the installation folder are deleted as well.@@FIREWALL@@


SECURITY
----------------------------------------------------------------
By default, n8n is accessible from this computer only. "Allow access from other
devices on the network" makes the sign-in page accessible to all devices on the
network. Use a strong password.

Unverified community nodes have full access to the system that runs n8n.
N8N_UNVERIFIED_PACKAGES_ENABLED in the settings file specifies whether they can
be installed (true) or not (false).


LOG FILES
----------------------------------------------------------------
Installation logs are stored in:

   %LOCALAPPDATA%\n8n-installer\logs
