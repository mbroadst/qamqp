#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# Copyright (C) 2026 Fabian Suhr (YearsLaterFixed)
set -Eeuo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
work=$(realpath -m "${1:?Specify an empty scratch output directory outside the source tree}")
case "$work/" in
  "$root/"*) echo 'Output directory must be outside the source tree' >&2; exit 1 ;;
esac
mkdir -p "$work"
test -z "$(ls -A "$work")"
evidence="$work/evidence"
mkdir "$evidence"
trap 'echo "Release validation failed at line $LINENO; see $evidence" >&2' ERR

: "${QAMQP_EXPECT_QT:?Set the exact expected Qt patch version}"
: "${QAMQP_BROKER_CONTAINER:?Set the disposable test broker container name}"
: "${QAMQP_BROKER_IMAGE:?Set the pinned broker image reference}"
: "${QAMQP_EXECUTION_IMAGE:?Set the execution image identity}"

{
  echo "Source commit: $(git -c safe.directory="$root" -C "$root" rev-parse HEAD)"
  echo "Execution image: $QAMQP_EXECUTION_IMAGE"
  echo "Broker image: $QAMQP_BROKER_IMAGE"
  echo "Qt source SHA-256: ${QAMQP_QT_SOURCE_SHA256:-provided-by-install-qt-action}"
  cat /etc/os-release
  cat /etc/debian_version
  uname -m
  dpkg --print-architecture
  c++ --version
  cmake --version
  qmake -v
  openssl version -a
  docker inspect --format 'Broker image ID: {{.Image}}' "$QAMQP_BROKER_CONTAINER"
  docker exec --user rabbitmq "$QAMQP_BROKER_CONTAINER" rabbitmq-diagnostics -q server_version
} > "$evidence/environment.txt" 2>&1
dpkg-query -W -f='${binary:Package}\t${Version}\t${Architecture}\n' \
  > "$evidence/installed-packages.txt"
docker image inspect "$QAMQP_BROKER_IMAGE" > "$evidence/broker-image.json"
if [ -f /opt/qt/ci-config.summary ]; then
  cp /opt/qt/ci-config.summary "$evidence/qt-config.summary"
fi

test "$(qmake -query QT_VERSION)" = "$QAMQP_EXPECT_QT"
if [ -n "${QAMQP_EXPECT_DEBIAN:-}" ]; then
  # shellcheck source=/dev/null
  . /etc/os-release
  test "$ID" = debian
  test "$VERSION_CODENAME" = trixie
  test "$(cat /etc/debian_version)" = "$QAMQP_EXPECT_DEBIAN"
  test "$(dpkg --print-architecture)" = amd64
fi

version=$(git -c safe.directory="$root" -C "$root" show HEAD:qamqp.pri \
  | sed -n 's/^QAMQP_VERSION = //p')
test -n "$version"
git -c safe.directory="$root" -C "$root" archive --format=tar --prefix="qamqp-$version/" \
  HEAD -- . ':!logs' | gzip -n > "$evidence/qamqp-$version.tar.gz"
mkdir "$work/extracted"
tar -xzf "$evidence/qamqp-$version.tar.gz" -C "$work/extracted"
source_dir="$work/extracted/qamqp-$version"

cat > "$work/qt-environment.cpp" <<'CPP'
#include <QCoreApplication>
#include <QLibraryInfo>
#include <QSslSocket>
#include <iostream>
int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    std::cout << "Runtime Qt: " << qVersion() << "\nC++ mode: " << __cplusplus
              << "\nQt debug build: " << QLibraryInfo::isDebugBuild()
#ifdef QT_SHARED
              << "\nQt linkage: shared"
#else
              << "\nQt linkage: static"
#endif
#if QT_VERSION >= QT_VERSION_CHECK(6, 1, 0)
              << "\nTLS backend: " << QSslSocket::activeBackend().toStdString()
#endif
              << "\nTLS build: " << QSslSocket::sslLibraryBuildVersionString().toStdString()
              << "\nTLS runtime: " << QSslSocket::sslLibraryVersionString().toStdString()
              << std::endl;
    return !QSslSocket::supportsSsl() || argc != 2 || QString::fromLatin1(qVersion()) != argv[1];
}
CPP
cat > "$work/qt-environment.pro" <<'QMAKE'
QT = core network
CONFIG += console
CONFIG -= app_bundle
equals(QT_MAJOR_VERSION, 5): CONFIG += c++11
TEMPLATE = app
TARGET = qt-environment
SOURCES = qt-environment.cpp
QMAKE
(
  cd "$work"
  qmake qt-environment.pro
  make -j2
  ./qt-environment "$QAMQP_EXPECT_QT"
) > "$evidence/qt-runtime.txt" 2>&1

validate_results() {
  python3 - "$1" "$2" <<'PY'
import sys
import xml.etree.ElementTree as ET

with open(sys.argv[1], encoding="utf-8") as functions:
    expected = {line.strip().removesuffix("()") for line in functions if line.strip()}
if not expected:
    sys.exit("No discoverable test functions")
results = ET.parse(sys.argv[2]).getroot()
observed = {
    test.attrib["name"] for test in results.findall("TestFunction")
    if test.find("Incident[@type='pass']") is not None
}
if expected - observed:
    sys.exit("Missing test results: " + ", ".join(sorted(expected - observed)))
for incident in results.iter("Incident"):
    if incident.get("type") != "pass":
        sys.exit("Unexpected QtTest incident: " + ET.tostring(incident, encoding="unicode"))
for message in results.iter("Message"):
    if message.get("type") in {"skip", "fail", "fatal", "xfail", "xpass"}:
        sys.exit("Unexpected QtTest message: " + ET.tostring(message, encoding="unicode"))
if not list(results.iter("Incident")):
    sys.exit("No test incidents recorded")
PY
}

mkdir "$work/src"
(cd "$work/src" && qmake "$source_dir/src/src.pro" && make -j2) \
  > "$evidence/library-build.txt" 2>&1
qt_library_path=${LD_LIBRARY_PATH:-}
export LD_LIBRARY_PATH="$work/src${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

for suite in qamqpparser qamqpflow qamqpclient qamqpchannel qamqpqueue qamqpexchange; do
  build="$work/tests/auto/$suite"
  mkdir -p "$build"
  (cd "$build" && qmake "$source_dir/tests/auto/$suite/$suite.pro" && make -j2) \
    > "$evidence/$suite-build.txt" 2>&1
  "$build/tst_$suite" -functions > "$evidence/$suite-functions.txt"
  case "$suite" in
    qamqpclient)
      required='autoReconnect autoReconnectTimeout sslConnect sslRejectsUntrustedCertificate sslRejectsWrongPeerName multiChannelReconnectSoak' ;;
    qamqpflow)
      required='silentPeerExpiresNegotiatedHeartbeat heartbeatTimeoutReconnectsOnce sustainedPublishPressure writeQueueDiscardOnDisconnect' ;;
    qamqpqueue) required='receiveOverflowRecovery publishAdmissionIsNotBrokerConfirmation' ;;
    *) required='' ;;
  esac
  for function in $required; do
    grep -Fx "$function()" "$evidence/$suite-functions.txt"
  done
  (
    cd "$build"
    timeout 25m "./tst_$suite" -o "$evidence/$suite.xml",xml -o "$evidence/$suite.txt",txt
  )
  validate_results "$evidence/$suite-functions.txt" "$evidence/$suite.xml"
  cat "$evidence/$suite.txt"
done

printf 'multiChannelReconnectSoak()\n' > "$evidence/soak-functions.txt"
(
  cd "$work/tests/auto/qamqpclient"
  QAMQP_SOAK_CYCLES=100 timeout 10m ./tst_qamqpclient multiChannelReconnectSoak \
    -o "$evidence/reconnect-soak.xml",xml -o "$evidence/reconnect-soak.txt",txt
)
validate_results "$evidence/soak-functions.txt" "$evidence/reconnect-soak.xml"
cat "$evidence/reconnect-soak.txt"

export LD_LIBRARY_PATH="$qt_library_path"
bash "$source_dir/tests/files/ci/check-release.sh" \
  "$work/packages" 2>&1 | tee "$evidence/package-validation.txt"

if [ "${QAMQP_RUN_SANITIZERS:-0}" = 1 ]; then
  bash "$source_dir/tests/files/ci/run-sanitizers.sh" "$work/sanitizers" \
    2>&1 | tee "$evidence/sanitizers.txt"
  if grep -E '^(SKIP|XFAIL|XPASS)|[1-9][0-9]* skipped' "$evidence/sanitizers.txt"; then
    echo 'Unexpected skipped or expected-failure sanitizer test' >&2
    exit 1
  fi
fi
echo 'Full release validation: PASS'
