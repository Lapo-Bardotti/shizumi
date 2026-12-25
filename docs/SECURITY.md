# Security

Please do not open a public issue for a vulnerability. Report it through
[private vulnerability reporting](https://github.com/Lapo-Bardotti/shizumi/security/advisories/new), with the version or
commit, the steps to reproduce it and what an attacker gains.

Fixes go to the newest version of the app and to `main` for the portal.

Of special interest:

- one client reading data of another client in the portal;
- content leaving the Mac without the person having published it;
- an update accepted without a valid signature;
- secrets or personal data written to a log, an export or a backup in the clear.

Test only against your own copy, with invented data.
