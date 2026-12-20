# Publishing the Sileo source

[The landing page](https://synistr.github.io/FrankenHub/) and the flat APT source use the same URL. The [Pages workflow](../.github/workflows/sileo.yml) picks the most recently published GitHub release containing Debian packages, including prereleases. Drafts and releases without packages are skipped.

1. For a new version, increment [the Debian package version](../packaging/control). Sileo uses this version to identify upgrades.
2. Run [the build](../build.sh) and attach the two resulting packages to a draft GitHub release. Keep one package per architecture, with matching versions and distinct filenames.
3. Publish the release with a version tag starting with `v`, such as `v0.1.0-alpha2`. The Pages environment allows deployments from main and `v*` tags. The workflow checks both downloads against GitHub's SHA-256 digests and verifies the finished index before deploying it. An incomplete pair fails the build and leaves the previous deployment in place.

The workflow also rebuilds on edits to the site, the logo or the workflow. If you replace assets after publishing, run **Actions → Publish Sileo source → Run workflow** on main. To withdraw a release, unpublish it and check the deployment. Sileo does not automatically downgrade devices. If withdrawing the only release, unpublish the Pages site too.

To check the source locally on Linux, use the GitHub CLI, Python 3 and dpkg-deb from the project root.

```sh
python3 repo/build.py
python3 repo/check.py build/sileo
python3 repo/check.py https://synistr.github.io/FrankenHub/
```

The generated site contains only the landing page, mascot, native package description, APT metadata and release packages. It uses HTTPS and package checksums. There is no separate OpenPGP signature on the repository metadata.
