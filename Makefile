BINARY_DIR := bin
PKG := github.com/mlmw92/yingzhao
GO := go

## 版本号统一来自仓库根目录 VERSION 文件；每次编译前按改动大小手动 bump 主/次/修订。
VERSION := $(shell cat VERSION 2>/dev/null || echo v1.0.0)
BUILD_TIME := $(shell date -u +%Y-%m-%dT%H:%M:%SZ)
LDFLAGS := -X $(PKG)/internal/version.Version=$(VERSION) -X $(PKG)/internal/version.BuildTime=$(BUILD_TIME)

.PHONY: all build build-agent clean test

all: build

## 构建 Agent 二进制到 bin/。
build: build-agent

build-agent:
	$(GO) build -ldflags "$(LDFLAGS)" -o $(BINARY_DIR)/agent ./cmd/agent

test:
	$(GO) test ./...

clean:
	rm -rf $(BINARY_DIR)
