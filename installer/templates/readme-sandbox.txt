n8n ASSISTANT SANDBOX
----------------------------------------------------------------
The n8n Assistant creates workflows from text prompts. The code that it
generates runs in the sandbox: separate containers that start and stop with n8n.
They are not accessible from this computer or from the network.

The n8n Assistant also requires an AI model. To add it, open n8n and select
Settings > Assistant.

Security note from the n8n documentation: "That's weak isolation: code that
escapes the sandbox reaches the host. Run this setup on a dedicated host or VM
with nothing else on it." The host is this computer.

To remove the sandbox, run the installer, select "Custom install" and this
folder, then clear "Install the n8n Assistant sandbox". Workflows and
conversations with the n8n Assistant are preserved.
