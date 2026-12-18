# GameBeyond Engine
#
# Build order and host requirements: docs/building.md. Releasing:
# docs/releasing.md.
#
# The engine's unix side targets x86_64 under Rosetta 2.

.DEFAULT_GOAL := help
PROJECT_ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))

# the clean targets run rm -rf, so they first check this really is the engine repo
define require_engine_repo
@test -f "$(PROJECT_ROOT)/VERSION" && test -f "$(PROJECT_ROOT)/scripts/self-test.sh" \
	&& test -f "$(PROJECT_ROOT)/checksums/manifest.json" \
	|| { echo "refusing to clean: $(PROJECT_ROOT) is not a GameBeyond Engine checkout (VERSION, scripts/self-test.sh or checksums/manifest.json missing)" >&2; exit 1; }
endef
.PHONY: help check-host verify-source deps deps-list deps-fetch \
        configure-wine config-summary vulkan-probe build-wine \
        verify-artifact smoke-test create-prefix build-moltenvk build-dxvk build-dxmt build-llvm15 \
        build-vkd3d-pe vkd3d-pe-list vkd3d-pe-check \
        build-vkd3d-wine-overlay vkd3d-wine-overlay-list vkd3d-wine-overlay-check \
        gpu-bench gpu-bench-build gpu-bench-reap gpu-bench-report \
        renderer-list renderer-gate renderer-gate-reap d3d9-samplers test \
        package package-verify package-list \
        clean-build clean-artifacts distclean

help: ## show this help
	@echo "GameBeyond Engine"
	@echo ""
	@echo "targets:"
	@grep -hE '^[a-z0-9-]+:.*?## ' $(MAKEFILE_LIST) \
		 | sed -e 's/:.*## /|/' \
		 | awk -F'|' '{ printf "  %-16s %s\n", $$1, $$2 }'
	@echo ""
	@echo "docs:"
	@echo "  docs/building.md        build from source, rebuild from a release's source bundle"
	@echo "  docs/releasing.md       cut a release"
	@echo "  docs/app-integration.md artifact layout, environment, renderer selection"
	@echo "  docs/source-audit.md    provenance of the CrossOver 26.3.0 source drop"
	@echo "  docs/wine-configure.md  audited configure result (generated)"

check-host: ## report host readiness (read-only, installs nothing)
	@./scripts/check-host.sh

verify-source: ## verify the pinned source archive and extracted tree
	@./scripts/verify-source.sh

deps: ## build the project-local x86_64 dependencies (idempotent)
	@./scripts/setup-deps.sh

deps-list: ## show each dependency and whether it is built
	@./scripts/setup-deps.sh --list

deps-fetch: ## download and SHA-256 verify the pinned archives, build nothing
	@./scripts/setup-deps.sh --fetch-only

configure-wine: ## run Wine's configure for the x86_64 + i386/x86_64-PE target
	@./scripts/configure-wine.sh

config-summary: ## re-audit config.log into docs/wine-configure.md
	@./scripts/summarize-config.sh --write

vulkan-probe: ## prove the Vulkan loader finds the MoltenVK ICD and enumerates
	@./scripts/vulkan-probe.sh

build-wine: ## build Wine and package artifacts/<engine>
	@./scripts/build-wine.sh

verify-artifact: ## enforce the artifact contract against artifacts/<engine>
	@./scripts/verify-artifact.sh

smoke-test: ## runtime validation against artifacts/<engine> (creates a scratch prefix, opens a window)
	@./scripts/smoke-test.sh

create-prefix: ## create a legacy 32-bit Windows XP prefix (DEST=/path)
	@test -n "$(DEST)" || (echo "usage: make create-prefix DEST=/path" >&2; exit 2)
	@./scripts/create-prefix.sh --profile winxp32 "$(DEST)"

build-moltenvk: ## build and stage the source-drop MoltenVK using Command Line Tools
	@./scripts/setup-deps.sh --force moltenvk

build-dxvk: ## build audited DXVK 1.10.3 for i386 and x86_64 PE
	@./scripts/build-dxvk.sh

build-dxmt: ## build upstream DXMT v0.81 (D3D10/11 on Metal) for both PE archs
	@./scripts/build-dxmt.sh

build-llvm15: ## build the x86_64 LLVM 15 that DXMT's airconv links (slow)
	@./scripts/setup-deps.sh llvm15-darwin

build-vkd3d-pe: ## build the drop's standalone vkd3d 1.18 as x86_64 PE DLLs (not Wine's bundled copy)
	@./scripts/build-vkd3d-pe.sh

vkd3d-pe-check: ## check the standalone vkd3d toolchain and inputs, build nothing
	@./scripts/build-vkd3d-pe.sh --preflight

vkd3d-pe-list: ## show the standalone vkd3d inputs and whether it is built
	@./scripts/build-vkd3d-pe.sh --list

build-vkd3d-wine-overlay: ## build a disposable x86_64 Wine overlay using standalone vkd3d
	@./scripts/build-vkd3d-wine-overlay.sh

vkd3d-wine-overlay-check: ## validate alternate Wine/vkd3d inputs without building
	@./scripts/build-vkd3d-wine-overlay.sh --preflight

vkd3d-wine-overlay-list: ## show alternate Wine/vkd3d inputs and latest overlay
	@./scripts/build-vkd3d-wine-overlay.sh --list

gpu-bench-build: ## compile the graphics probes without opening windows
	@./scripts/gpu-bench.sh --build-only

gpu-bench: ## run the full renderer matrix (opens self-closing probe windows)
	@./scripts/gpu-bench.sh --frames 3200 --warmup 200 --draws 16 --pixel-iters 16 --offscreen

gpu-bench-reap: ## remove disposable engine clones and prefixes a killed run left behind
	@./scripts/gpu-bench.sh --reap

gpu-bench-report: ## aggregate a gpu-bench run into the comparison table (RUN=<run-id>)
	@test -n "$(RUN)" || (echo "usage: make gpu-bench-report RUN=<run-id under .build/results>" >&2; exit 2)
	@python3 ./scripts/lib/aggregate-bench.py "$(PROJECT_ROOT)/.build/results/$(RUN)"

renderer-list: ## show which renderers the packaged artifact declares, and why
	@./scripts/renderer-gate.sh --list

renderer-gate: ## prove every declared renderer actually loads (creates prefixes, no window)
	@./scripts/renderer-gate.sh $(ARGS)

renderer-gate-reap: ## remove scratch prefixes a killed renderer-gate run left behind
	@./scripts/renderer-gate.sh --reap

d3d9-samplers: ## draw tests/pe/d3d9samplers.c on wined3d and DXVK D3D9 (scratch prefix, no window)
	@./scripts/d3d9-sampler-probe.sh $(ARGS)

test: ## self-test: syntax, cwd independence, architectures, contamination
	@./scripts/self-test.sh

package: ## build the versioned distributable + LGPL corresponding-source bundle
	@./scripts/package.sh

package-verify: ## check the corresponding-source bundle is complete, write nothing
	@./scripts/package.sh --verify-only

package-list: ## show what make package would produce
	@./scripts/package.sh --list

clean-build: ## remove build trees and staged prefix, keep downloads and toolchains
	$(require_engine_repo)
	rm -rf -- "$(PROJECT_ROOT)/.build"

clean-artifacts: ## remove packaged engine artifacts
	$(require_engine_repo)
	rm -rf -- "$(PROJECT_ROOT)/artifacts"

distclean: clean-build clean-artifacts ## also remove the vendored toolchains and downloaded archives
	$(require_engine_repo)
	rm -rf -- "$(PROJECT_ROOT)/toolchains" "$(PROJECT_ROOT)/.cache/deps"
