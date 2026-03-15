#!/bin/bash
set -e

echo "Building MacTemp..."
swiftc \
    -framework Cocoa \
    -framework IOKit \
    -framework ServiceManagement \
    -O \
    Sources/main.swift \
    -o MacTemp

echo "Build succeeded → ./MacTemp"
echo "Run it with: ./MacTemp &"
