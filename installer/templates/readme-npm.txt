START AND STOP
----------------------------------------------------------------
   Start   "Start n8n" in the Start menu or on the desktop, or start-n8n.cmd in
           the installation folder. The web browser opens when n8n is ready. The
           first start can take a minute.
   Stop    Press Ctrl+C in the n8n window. n8n completes running workflows
           first, which can take 30 seconds. If "Terminate batch job (Y/N)?" is
           displayed, press Y, then Enter.

If the web browser does not open, go to @@URL@@


SETTINGS
----------------------------------------------------------------
"n8n settings" in the Start menu opens this file in Notepad:

   @@APP_DIR@@\n8n-env.cmd

The file contains the port, network access, time zone and optional settings.
Start n8n again after changing the file. Updates preserve all changes. n8n uses
the specified port and the next one (task runner).

GENERIC_TIMEZONE specifies the time zone for scheduled workflows. If the line is
missing or starts with "rem", n8n uses its default, America/New_York. Line for
the time zone of this computer:

   set "GENERIC_TIMEZONE=@@TZ@@"


FILES
----------------------------------------------------------------
Workflows can read and write files in this folder ("n8n files" in the Start
menu):

   @@FILES_FOLDER@@
