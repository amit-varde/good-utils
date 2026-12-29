# Changelog

## v0.4.0

### Features
- feat: /gu-wtf-implement, build a plan with parallel sessions #44 https://github.com/amit-varde/good-utils/pull/44 2026-12-22

### Other
- ci: run CI on Linux only and require macOS at release time #49 https://github.com/amit-varde/good-utils/pull/49 2026-12-26
- release-gate #47 https://github.com/amit-varde/good-utils/pull/47 2026-12-25
- speed-up-release-gate #46 https://github.com/amit-varde/good-utils/pull/46 2026-12-24


## v0.3.0

### Breaking
- feat!: name every skill gu-<category>-<function> #41 https://github.com/amit-varde/good-utils/pull/41 2026-12-20

### Features
- feat: gu spend and /my-claude-spend, estimated cost per session as a tree #42 https://github.com/amit-varde/good-utils/pull/42 2026-12-21

### Other
- gu-worktree-no-track #40 https://github.com/amit-varde/good-utils/pull/40 2026-12-19


## v0.2.1

### Fixes
- fix: stop the scan when a blocklist term is not a valid regex #38 https://github.com/amit-varde/good-utils/pull/38 2026-12-19

### Other
- docs: show how to install and upgrade gu and the plugin #37 https://github.com/amit-varde/good-utils/pull/37 2026-12-19


## v0.2.0

### Features
- feat: add the gu-wtf plugin #32 https://github.com/amit-varde/good-utils/pull/32 2026-12-18

### Fixes
- fix: the release waits for every required check #30 https://github.com/amit-varde/good-utils/pull/30 2026-12-17

### Other
- docs: name the session hooks, wtf-conf and the new tests #35 https://github.com/amit-varde/good-utils/pull/35 2026-12-18
- refactor: merge gu-wtf into gu, and add bootstrap.sh #34 https://github.com/amit-varde/good-utils/pull/34 2026-12-18
- ci: run the three slow release tests as parallel jobs #33 https://github.com/amit-varde/good-utils/pull/33 2026-12-18
- test: port env's gu br, push, update --to, worktree and update plan tests #31 https://github.com/amit-varde/good-utils/pull/31 2026-12-16


## v0.1.0

### Features
- feat: changelog entries can list pull request titles only #26 https://github.com/amit-varde/good-utils/pull/26 2026-12-16
- feat: release.yml publishes a pushed tag #25 https://github.com/amit-varde/good-utils/pull/25 2026-12-16
- feat: install.sh, the command-line installer #20 https://github.com/amit-varde/good-utils/pull/20 2026-12-16
- feat: Homebrew formula for gu, with a local formula test #19 https://github.com/amit-varde/good-utils/pull/19 2026-12-16
- feat: build the gu command-line tarball from a package manifest #17 https://github.com/amit-varde/good-utils/pull/17 2026-12-16
- Add gu dev and gu pins: product release workflow across submodules #15 https://github.com/amit-varde/good-utils/pull/15 2026-12-16
- Add the wizard and surface-for-decisions skills #3 https://github.com/amit-varde/good-utils/pull/3 2026-12-15

### Fixes
- fix(test): start the release fixture with an empty changelog #28 https://github.com/amit-varde/good-utils/pull/28 2026-12-16
- fix(ruleset): send the app a required status check must come from #24 https://github.com/amit-varde/good-utils/pull/24 2026-12-16
- fix(release): run the tests gate without the release's RELEASE_CONF #22 https://github.com/amit-varde/good-utils/pull/22 2026-12-16
- fix: the formula test must not autoremove other formulae #21 https://github.com/amit-varde/good-utils/pull/21 2026-12-16
- Fix gu lock: it reported "locked" but blocked nothing #18 https://github.com/amit-varde/good-utils/pull/18 2026-12-16

### Other
- Require the cli package and homebrew formula checks on main #23 https://github.com/amit-varde/good-utils/pull/23 2026-12-16
- Stop pipes into grep -q failing at random #16 https://github.com/amit-varde/good-utils/pull/16 2026-12-16
- Stop the scanners passing what they should report #14 https://github.com/amit-varde/good-utils/pull/14 2026-12-16
- Stop two tests failing at random #13 https://github.com/amit-varde/good-utils/pull/13 2026-12-16
- ci: cancel a running run only when new commits arrive #12 https://github.com/amit-varde/good-utils/pull/12 2026-12-15
- Record the required_ci ruleset that guards main #11 https://github.com/amit-varde/good-utils/pull/11 2026-12-15
- Import the release backend libraries and create_release.sh #9 https://github.com/amit-varde/good-utils/pull/9 2026-12-15
- Make the bin tools run from an install #7 https://github.com/amit-varde/good-utils/pull/7 2026-12-16
- gu fork: replace the env-specific wiring with a per-repo .gu/fork.yaml #6 https://github.com/amit-varde/good-utils/pull/6 2026-12-15
- Docs: README and CHANGELOG for the /gu:xxx plugin #5 https://github.com/amit-varde/good-utils/pull/5 2026-12-15
- CI: scan pull request text, install the plugin on a clean machine #4 https://github.com/amit-varde/good-utils/pull/4 2026-12-15
- Import the generic gu skills, CLI tools and shared libraries from env #1 https://github.com/amit-varde/good-utils/pull/1 2026-12-15

