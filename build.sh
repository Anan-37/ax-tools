#!/bin/bash
set -e
cd "$(dirname "$0")"
swiftc -O ax.swift -o ax
echo "built: $(pwd)/ax"
