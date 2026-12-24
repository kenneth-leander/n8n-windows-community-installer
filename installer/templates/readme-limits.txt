KNOWN LIMITATIONS
----------------------------------------------------------------
This installation uses n8n v2, because n8n v3 is available for Docker only. n8n
v2 receives security fixes and critical bug fixes until at least December 1,
2027, but no new features.

Code nodes support JavaScript only. Python requires a Docker container provided
by n8n.

n8n displays two related messages when it starts: "The n8n npm package is
deprecated since v3" and "Failed to start Python task runner". Both messages can
be ignored.

To use n8n v3 and Python, run the installer and select "Move to Docker".
Workflows, credentials and settings are migrated.
