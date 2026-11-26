# Prompt for a coding agent on WSL

The instructions live in [`../WSL_SETUP.md`](../WSL_SETUP.md), written for Claude Code, `agy` or any other agent.

First get this repository inside Linux (the repositories are private):

```sh
mkdir -p ~/FinnancialDaemon && cd ~/FinnancialDaemon
gh auth login && gh auth setup-git
git clone https://github.com/FinnancialDaemon/InfraSetup.git
cd InfraSetup
```

Then start your agent there (`claude`, `agy`, ...) and paste:

---
Read WSL_SETUP.md and follow it: install the whole system on this machine, check it and report. I am the owner. Stop at every GATE.
---
