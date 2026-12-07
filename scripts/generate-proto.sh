#!/usr/bin/env bash
# Erzeugt die Swift-Typen aus Proto/ nach Packages/PiKit/Sources/PiProto/Generated.
# Braucht protoc und protoc-gen-swift: brew install protobuf swift-protobuf
set -euo pipefail
cd "$(dirname "$0")/.."
out=Packages/PiKit/Sources/PiProto/Generated
command -v protoc >/dev/null || { echo "protoc fehlt: brew install protobuf" >&2; exit 1; }
command -v protoc-gen-swift >/dev/null || { echo "protoc-gen-swift fehlt: brew install swift-protobuf" >&2; exit 1; }
rm -f "$out"/*.pb.swift
protoc \
  --proto_path=Proto \
  --swift_out="$out" \
  --swift_opt=Visibility=Public \
  --swift_opt=FileNaming=PathToUnderscores \
  Proto/pirc/v1alpha1/*.proto
echo "erzeugt:"; ls "$out"
