# 卷舒（Juanshu）—— 目标约定见 Felix2yu/.github/docs/makefile.md
# XcodeGen 工程（project.yml 为事实来源）+ 三个本地 Swift 包；无 Dockerfile，docker 按 NO_DOCKER 豁免。
CONFIGURATION ?= Release
APP_NAME := 卷舒.app
DERIVED := .build/derived
APP := $(DERIVED)/Build/Products/$(CONFIGURATION)/$(APP_NAME)
PACKAGES := ArchiveCore ArchiveEngine PreviewKit
FORMAT_PATHS := App/Juanshu App/SpotlightImporter App/QuickLookExtension App/FinderExtension \
	Packages/ArchiveCore/Sources Packages/ArchiveCore/Tests \
	Packages/ArchiveEngine/Sources Packages/ArchiveEngine/Tests \
	Packages/PreviewKit/Sources Packages/PreviewKit/Tests

.PHONY: help build dev test lint lint-strict fmt clean

help:
	@echo "make build       生成工程并用 scripts/build.sh 构建 $(CONFIGURATION)（ad-hoc 签名）"
	@echo "make dev         构建后打开 $(APP)"
	@echo "make test        运行 ArchiveCore / ArchiveEngine / PreviewKit 三个包的测试"
	@echo "make lint        编译期类型检查（同 build）"
	@echo "make lint-strict 追加 xcrun swift-format lint --strict（存量告警未清零）"
	@echo "make fmt         xcrun swift-format format -i 写回"
	@echo "make clean       删除 .build 与 DerivedData"

build:
	CONFIGURATION=$(CONFIGURATION) ./scripts/build.sh

dev: build
	open "$(APP)"

test:
	@for package in $(PACKAGES); do \
		echo "=== $$package ==="; \
		swift test --package-path "Packages/$$package" --scratch-path ".build/swiftpm/$$package" || exit 1; \
	done

lint: build

lint-strict: lint
	xcrun swift-format lint -r --strict $(FORMAT_PATHS)

fmt:
	xcrun swift-format format -i -r $(FORMAT_PATHS)

clean:
	rm -rf .build DerivedData
