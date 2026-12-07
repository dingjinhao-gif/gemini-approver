#!/bin/bash
# 重新编译（源码改动后或二进制丢失时）
cd "$(dirname "$0")"
swiftc -O gemini_v3.swift -o gemini_v3 && echo "build ok"
