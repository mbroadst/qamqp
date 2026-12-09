# Release Verification

Required baseline: Qt 5.15.2, GCC 10.2.1, C++11. Qt 6.5.3 is a separate CI
build/test/package target using Qt 6's language requirements. RabbitMQ 3.13 is
the live broker baseline. Do not equate local admission with broker confirmation.

## Required Full-Validation Targets

The configured release matrix retains Qt 5.15.2 on Ubuntu 22.04 and adds
**Debian 13.8 Trixie + Qt 6.12 LTS, pinned to Qt 6.12.1, Linux amd64**.
The historical Debian 11 / GCC 10.2.1 results remain separate evidence, not a
description of the Ubuntu runner. Qt 6.5.3 parser/flow and package checks remain.
A configured job is not certification: accept the target only after its full
run succeeds on the release commit and tag. Other CPU architectures, GUI
stacks and deployment images are not certified by the amd64 container.

The [SDK Dockerfile](../tests/files/ci/Dockerfile.qt612) pins the Debian
platform image digest, package snapshot (2026-12-08) and Qt Base 6.12.1 source
SHA-256. It builds a release/shared, headless Qt SDK with Core, Network, Test,
qmake and linked OpenSSL support. The build verifies `/etc/os-release`,
`/etc/debian_version` (13.8) and the installed Qt version; a missing artifact,
checksum mismatch or different distro is a failure, not a fallback target.
The pinned RabbitMQ 3.13 image is also selected by its amd64 manifest digest.

Provisioning requires access to Docker Hub, the Debian snapshot archive and
the public Qt source mirror. No commercial SDK credentials are required.
Qt is built with its open-source license acceptance; its licenses and any
redistribution obligations still apply if distributing this SDK image.
Only generic source archives and validation logs are uploaded, not the SDK
image, ephemeral TLS private keys or local planning material.

Build the SDK on a Linux Docker host:

```bash
docker build --platform linux/amd64 -f tests/files/ci/Dockerfile.qt612 \
  -t qamqp-release-qt612 tests/files/ci
docker image inspect qamqp-release-qt612
```

The workflow shows the full invocation: start a disposable TLS-enabled broker,
provide a `rabbitmqctl` wrapper targeting that broker, and run
`bash tests/files/ci/run-release-tests.sh /path/to/empty-output` on the selected
target. The script tests the Git-free archive of **HEAD**, not uncommitted
changes. Its required environment is:

- `QAMQP_EXPECT_QT`: exact Qt patch (`5.15.2` or `6.12.1`).
- `QAMQP_BROKER_CONTAINER`, `QAMQP_BROKER_IMAGE`: disposable broker name and
  digest-pinned image reference.
- `QAMQP_EXECUTION_IMAGE`: built SDK image content ID, or native runner identity.
- `QAMQP_TEST_CA_CERT`: freshly generated trusted CA fixture path.
- For Trixie: `QAMQP_EXPECT_DEBIAN=13.8`, `QAMQP_RUN_SANITIZERS=1`.

The test environment needs the Docker CLI/socket for the existing broker
restart test. Mount source read-only and use an empty output path outside it.
Run only against a disposable broker; the tests stop/start its RabbitMQ app.

Evidence includes source commit; execution and broker image identities; distro
and point release; CPU architecture; compiler/C++ mode; CMake/qmake; Qt
shared/static and debug configuration; TLS backend and OpenSSL build/runtime;
Qt source checksum and configure summary; and the full `dpkg-query` package,
version and architecture inventory after provisioning. XML/text results,
function-discovery lists, build/package/sanitizer logs, soak results, the tested
source archive and SHA-256 checksums are uploaded even when a test fails.
Missing test functions, skipped tests and unexpected expected-failure results
fail full validation. Do not substitute logs from an earlier commit.

Maintainers must require both `Full release validation` matrix checks
(Qt 5.15.2 / ubuntu-22.04 and Qt 6.12.1 / debian-13.8-amd64) in branch
protection or the release ruleset, along with the retained parser/flow,
package and sanitizer checks. Repository policy is a maintainer setting;
adding workflow jobs alone does not configure branch protection.

## Reproducible Package Gate

```bash
bash tests/files/ci/check-release.sh /tmp/qamqp-package-check
```

Use an empty output path outside the source tree. The gate copies the source
without Git metadata, builds and installs shared/static CMake libraries, executes
clean external consumers, checks SONAME 1 and packaged license/provenance files,
and builds/regenerates/installs qmake twice without generated-source duplication.
The release CI runs this gate against an extracted source archive, not just a
developer checkout. Version 1.0.0 is declared independently of Git tags.

## Runtime Gates

- Run every parser/flow case on Qt 5 and Qt 6.
- Run all four broker suites on the disposable TLS-enabled broker. The client
  suite restarts that broker; do not point it at a shared service.
- Run parser/flow with AddressSanitizer and UndefinedBehaviorSanitizer, including
  leak detection. A sanitizer report is a failure, not a suppressible test result
  unless a narrowly documented third-party issue is independently established.
- Run at least 100 multi-channel connect/redeclare/rebind/reconsume/delivery
  cycles. Record elapsed time, cycle count, traffic and final buffer/object
  counters. Queued payload, write and control accounting must return to baseline;
  retained channel objects and channel numbers must not grow per cycle.

These are reproducible regression/soak gates, not a claim that allocator RSS must
be perfectly flat or that every deployed broker/platform is certified.

## Licensing and Source Distribution

The root `LICENSE` is retained unchanged. `COPYING.LESSER` supplies the referenced
LGPL 2.1 text; `LICENSING.md` records the inherited discrepancy and provenance.
`LICENSES/MIT-historical.txt` preserves the old notice without electing MIT for
the current project. All are installed by CMake/qmake and included in archives.
Existing copyright and warranty notices remain intact. New fork attribution is
limited to files actually changed by this fork, with a dated modification notice.

## Publication

1. Merge all prerequisite changes and the release-preparation PR through review.
2. Record the exact merged commit and passing core, package, sanitizer and soak CI.
3. Generate and test the final source archive from that commit; record SHA-256.
4. Create an annotated `v1.0.0` tag on that exact commit, without force-moving it.
5. Wait for the tag-triggered CI gates to pass.
6. Publish the release with source archive, checksums and validation evidence.

The maintainer account must author publication actions. An unavailable signing
key is not a reason to fabricate a signed tag; an annotated tag is the minimum.
Do not silently rewrite an already published release or claim license ambiguity
has been resolved by including multiple license texts.