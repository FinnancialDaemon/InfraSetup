# Moved

The cross-component integration suite now lives in its own repository:
https://github.com/FinnancialDaemon/Integration (branch `v2.1-suite`).

Clone it next to the component repositories (or set `FINND_REPOS`) and run `python -m pytest tests -m "not slow"` there. See its README.
