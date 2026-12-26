# Security policy

## Reporting a vulnerability

Use **Security > Report a vulnerability** on
[this repository](https://github.com/dj-pearson/Loci/security/advisories/new), or email
hello@lociate.app with "Security" in the subject. Please don't open a public issue.

Say what you did, what happened, and which app version or commit you used. Test only
with accounts and recordings of your own. We aim to answer within three working days
and to agree a disclosure date with you once the problem is confirmed.

In scope: the iOS and Android apps, `api.lociate.app`, `edge.lociate.app`,
`lociate.app`, and the build pipeline in this repository. Out of scope: denial of
service, social engineering, and findings in third-party services we use.

## Supported versions

Fixes go into the newest release of each app and into whatever is deployed on the
server. Older app versions are not patched.

## Repository settings the pipeline depends on

The repository is public and has a self-hosted Mac. `ios-ci.yml` is the only workflow
that uses the Mac, and only for pushes to `master`; branches and pull requests run on
GitHub's hosted Macs. `.github/scripts/check-workflows.py` fails CI if that changes. A pull request can edit the workflow files it runs, though, so
a check in the repository is only a guard against our own mistakes. These settings are
the boundary, and only the owner can set them:

- [ ] Settings > Actions > General > Approval for running fork pull request workflows:
      **Require approval for all external contributors**. Read any change under
      `.github/` before approving a run.
- [ ] Settings > Actions > General > Workflow permissions: **Read repository contents**,
      and leave "Allow GitHub Actions to create and approve pull requests" off.
- [ ] Settings > Actions > Runners: register the Mac as **ephemeral**
      (`./config.sh --ephemeral`) so each job starts clean, under a macOS user that has
      no personal files, keychain items or SSH keys. Remove the runner when it isn't
      needed, and clear the `RUNNER_MACOS` variable with it.
- [ ] Settings > Branches: protect `master` as described in
      [LAUNCH_CHECKLIST.md section 7b](LAUNCH_CHECKLIST.md#7b-branch-protection-and-required-checks-manual).
- [ ] Settings > Environments: create `production` with a required reviewer and
      deployment limited to `master`, and `play-testing` without one. Put the store and
      signing secrets in those environments if you want them unreadable elsewhere.
- [ ] Settings > Code security: turn on private vulnerability reporting, Dependabot
      alerts and security updates, secret scanning and push protection.

### Building a fork's pull request on the Mac

The iOS checks don't run for a fork. Read the whole diff, then push the commit to a
branch here:

```bash
gh pr checkout 123
git push origin HEAD:feature/pr-123
```
